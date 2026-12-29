import AVFoundation
import Accelerate
import MixCore

/// Голос песни отдельно от музыки. Нужен для лучшего перехода: бит старого трека, а поёт уже новый.
public final class VoiceTrack: @unchecked Sendable {
    public private(set) var samples: UnsafeMutablePointer<Int16>?
    public let frames: Int
    init(frames: Int) { self.frames = frames; samples = dj_alloc_voice(Int64(frames)) }
    deinit { if let samples { dj_release_voice(samples) } }
    func take() -> UnsafeMutablePointer<Int16>? { defer { samples = nil }; return samples }
}

/// Где в песне на самом деле слышен голос. Точнее текста и работает, даже когда текста нет.
public struct VoiceMap: Codable, Sendable {
    public static let version = 1
    public static let rate = 20.0
    public var version = VoiceMap.version
    /// Громкость голоса 20 раз в секунду: 255 = самые громкие слова, каждый шаг вниз это 0,25 дБ.
    public var level: [UInt8]
    /// Средняя громкость голоса там, где он звучит, в децибелах. По ней голос выравнивается с чужим битом.
    public var loud: Float
    /// 0 = читают рэп, 1 = тянут ноты.
    public var sung: Float
    /// Какие ноты поют, 12 долей от до до си.
    public var notes: [Float]

    /// Куски, где поют или читают. Короткий вдох куском не считается.
    public var lines: [ClosedRange<Double>] { spans(loud: 18, quiet: 24, breath: 0.3, least: 0.2) }
    /// Отдельные слова: между ними есть хотя бы крошечная пауза. По ним видно, где певца можно отпустить, не оборвав.
    public var words: [ClosedRange<Double>] { spans(loud: 17, quiet: 22, breath: 0.08, least: 0.12) }

    private func spans(loud: Int, quiet: Int, breath: Double, least: Double) -> [ClosedRange<Double>] {
        let loud = 255 - 4 * loud, quiet = 255 - 4 * quiet
        var out: [ClosedRange<Double>] = [], from: Int?
        for i in 0...level.count {
            let v = i < level.count ? Int(level[i]) : 0
            if from == nil, v >= loud { from = i }
            if let f = from, v < quiet {
                let a = Double(f) / Self.rate, b = Double(i) / Self.rate
                if let l = out.last, a - l.upperBound < breath { out[out.count - 1] = l.lowerBound...b } else { out.append(a...b) }
                from = nil
            }
        }
        return out.filter { $0.upperBound - $0.lowerBound > least }
    }
}

public enum Voice {
    private static let unit = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                                        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    /// Умеет ли этот мак отделять голос.
    public static let available: Bool = { var d = unit; return AudioComponentFindNext(nil, &d) != nil }()

    /// Отделяет голос от всей песни. Работает кусками, `workers` сразу. Два куска сразу быстрее всего на секунду,
    /// а процессора едят вдвое больше, и список песен дёргается.
    public static func split(_ pcm: PCM, workers: Int = 1) async -> VoiceTrack? {
        guard available, pcm.samples != nil else { return nil }
        let out = VoiceTrack(frames: pcm.frames), parts = max(1, workers), step = (pcm.frames + parts - 1) / parts
        // Голоса обеих дек считаются быстро, но следующая песня первая. Голос «про запас» считается на том, что осталось.
        let base = Task.basePriority ?? .utility, urgent = base >= .userInitiated, rank: DispatchQoS.QoSClass = base >= .medium ? .userInitiated : .utility
        let fine = await withTaskGroup(of: Bool.self) { g in
            for p in 0..<parts { g.addTask { await aside(rank, urgent) { stop in isolate(pcm, from: p * step, to: min(pcm.frames, (p + 1) * step), into: out, urgent: urgent, stop) } } }
            return await g.reduce(true) { $0 && $1 }
        }
        return fine && !Task.isCancelled ? out : nil
    }

    /// Кто кому уступает: запасной голос ждёт срочного, а оба ненадолго замирают, пока человек листает список.
    private final class Turn: @unchecked Sendable {
        private let lock = NSLock()
        private var urgent = 0, calm = 0.0
        func enter() { lock.withLock { urgent += 1 } }
        func leave() { lock.withLock { urgent -= 1 } }
        func ease() { lock.withLock { calm = ProcessInfo.processInfo.systemUptime + 0.3 } }
        var busy: Bool { lock.withLock { urgent > 0 } }
        var eased: Bool { lock.withLock { ProcessInfo.processInfo.systemUptime < calm } }
    }
    private static let turn = Turn()
    /// Список листают: отделение голоса замирает на треть секунды. Само отпускает, забыть его выключить нельзя.
    public static func ease() { turn.ease() }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isOn: Bool { lock.withLock { on } }
        func set() { lock.withLock { on = true } }
    }
    /// Долгий счёт уступает окну и музыке. Обычная задача с низким приоритетом не подходит: пока её ждёт окно,
    /// система поднимает ей приоритет до приоритета окна.
    private static func aside(_ rank: DispatchQoS.QoSClass, _ urgent: Bool, _ work: @escaping @Sendable (Stop) -> Bool) async -> Bool {
        let stop = Stop()
        if urgent { turn.enter() }
        defer { if urgent { turn.leave() } }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in DispatchQueue.global(qos: rank).async { c.resume(returning: work(stop)) } }
        } onCancel: { stop.set() }
    }

    /// Встроенное в macOS отделение голоса, без колонок и быстрее самой песни.
    private static func isolate(_ pcm: PCM, from: Int, to: Int, into out: VoiceTrack, urgent: Bool, _ stop: Stop) -> Bool {
        guard to > from, let src = pcm.samples, let dst = out.samples else { return to <= from }
        let format = AVAudioFormat(standardFormatWithSampleRate: mixRate, channels: 2)!, block = 4096
        // Секунда разгона, чтобы на стыке кусков голос уже был распознан.
        let warm = max(0, from - Int(mixRate))
        var at = warm
        let engine = AVAudioEngine(), effect = AVAudioUnitEffect(audioComponentDescription: unit)
        let source = AVAudioSourceNode(format: format) { _, _, count, list in
            let b = UnsafeMutableAudioBufferListPointer(list), n = max(0, min(Int(count), pcm.frames - at))
            for c in 0..<2 {
                let p = b[c].mData!.assumingMemoryBound(to: Float.self)
                if n > 0 { p.update(from: src + c * pcm.frames + at, count: n) }
                if n < Int(count) { (p + n).update(repeating: 0, count: Int(count) - n) }
            }
            at += Int(count)
            return noErr
        }
        engine.attach(source); engine.attach(effect)
        engine.connect(source, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        guard (try? engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(block))) != nil else { return false }
        AudioUnitSetParameter(effect.audioUnit, 0, kAudioUnitScope_Global, 0, 100, 0) // только голос
        AudioUnitSetParameter(effect.audioUnit, 1, kAudioUnitScope_Global, 0, 0, 0)   // лучшее качество, им разделяется и пение
        guard (try? engine.start()) != nil, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)) else { return false }
        defer { engine.stop() }
        var pos = warm - Int((effect.auAudioUnit.latency * mixRate).rounded())
        var patience = 5.0 // сколько секунд всего можно простоять из-за листания, дальше голос важнее
        while pos < to {
            while !stop.isOn, (patience > 0 && turn.eased) || (!urgent && turn.busy) {
                Thread.sleep(forTimeInterval: 0.03)
                if urgent { patience -= 0.03 }
            }
            guard !stop.isOn, (try? engine.renderOffline(AVAudioFrameCount(block), to: buf)) == .success, let d = buf.floatChannelData else { return false }
            let a = max(pos, from), b = min(pos + Int(buf.frameLength), to)
            if b > a { for c in 0..<2 { for i in a..<b { dst[c * pcm.frames + i] = Int16(max(-1, min(1, d[c][i - pos])) * 32767) } } }
            pos += Int(buf.frameLength)
        }
        return true
    }


    /// Коррекция только рабочей копии. Встроенный разделитель иногда выедает
    /// обертоны голоса. Берём часть совпадающей по фазе середины оригинала.
    /// При отсутствии голоса или совпадения не подмешиваем музыку из другой деки.
    static func refine(_ v: VoiceTrack, from pcm: PCM) {
        guard v.frames == pcm.frames, let src = pcm.samples, let dst = v.samples,
              let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)) else { return }
        defer { vDSP_destroy_fftsetup(setup) }
        let n = 1024, hop = n / 2, frames = v.frames
        let window = (0..<n).map { sinf(.pi * (Float($0) + 0.5) / Float(n)) }
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: n * 4)
        defer { buffer.deallocate() }
        var x = DSPSplitComplex(realp: buffer, imagp: buffer + n)
        var y = DSPSplitComplex(realp: buffer + n * 2, imagp: buffer + n * 3)
        var tail = [Float](repeating: 0, count: hop)
        // Два синусных окна дают ровно единицу при перекрытии наполовину.
        // В первый проход только копим хвост. Следующее окно не читает уже записанное.
        for start in stride(from: -hop, to: frames, by: hop) {
            if Task.isCancelled { return }
            buffer.update(repeating: 0, count: n * 4)
            for i in max(0, -start)..<min(n, frames - start) {
                let j = start + i
                x.realp[i] = (src[j] + src[j + frames]) * (0.5 * window[i])
                y.realp[i] = (Float(dst[j]) + Float(dst[j + frames])) * (window[i] / 65534)
            }
            vDSP_fft_zip(setup, &x, 1, 10, FFTDirection(FFT_FORWARD))
            vDSP_fft_zip(setup, &y, 1, 10, FFTDirection(FFT_FORWARD))
            for k in 0...hop {
                let a = x.realp[k], b = x.imagp[k], c = y.realp[k], d = y.imagp[k]
                let power = a * a + b * b, guide = c * c + d * d, dot = a * c + b * d
                // Вне полосы речи, при противофазе и в провалах — ноль.
                // Не усиливаем бочку и не открываем тарелки на паузах.
                var g: Float = 0
                if k >= 5, k <= 220, dot > guide, guide > 0.0004 {
                    let ratio = dot / (power + 0.001)
                    let match = ratio * dot / (guide + 0.0004)
                    let band = min(1, Float(k - 4) / 5, Float(221 - k) / 35)
                    g = band * min(0.52, ratio * 0.82) * match
                }
                x.realp[k] = (a - c) * g
                x.imagp[k] = (b - d) * g
                if k > 0 && k < hop {
                    x.realp[n-k] = x.realp[k]
                    x.imagp[n-k] = -x.imagp[k]
                }
            }
            vDSP_fft_zip(setup, &x, 1, 10, FFTDirection(FFT_INVERSE))
            for i in 0..<hop {
                let j = start + i
                if j >= 0 && j < frames {
                    let add = (tail[i] + x.realp[i] * window[i]) * (32767 / Float(n))
                    for p in [j, j + frames] {
                        dst[p] = Int16(clamping: Int((Float(dst[p]) + add).rounded()))
                    }
                }
                tail[i] = x.realp[i + hop] * window[i + hop]
            }
        }
    }

    /// Карта голоса: где он слышен, поют или читают и какие ноты.
    public static func map(_ v: VoiceTrack, _ pcm: PCM) -> VoiceMap {
        guard let s = v.samples, let o = pcm.samples else { return VoiceMap(level: [], loud: -60, sung: 0, notes: []) }
        let hop = Int(mixRate / VoiceMap.rate), n = v.frames / hop
        guard n > 0 else { return VoiceMap(level: [], loud: -60, sung: 0, notes: []) }
        var db = [Float](repeating: -99, count: n), power = db
        for k in 0..<n {
            var e: Float = 0, w: Float = 0
            for i in stride(from: k * hop, to: (k + 1) * hop, by: 3) {
                let a = Float(s[i]) / 32767, b = Float(s[v.frames + i]) / 32767, x = o[i], y = o[pcm.frames + i]
                e += a * a + b * b; w += x * x + y * y
            }
            // Когда голоса нет, в него всё равно просачивается немного музыки: она намного тише всей песни.
            let share = 10 * log10((e + 1e-9) / (w + 1e-9))
            power[k] = e / Float(hop) * 1.5 // среднее по двум каналам, считали каждую третью точку
            db[k] = 10 * log10(power[k] + 1e-9) + min(0, share + 11) * 1.5
        }
        let top = db.sorted()[max(0, n * 95 / 100 - 1)]
        let level = db.map { UInt8(max(0, min(255, 255 + ($0 - top) * 4))) }
        let (sung, notes) = melody(v, level), on = level.indices.filter { level[$0] > 255 - 4 * 18 }
        let loud = on.isEmpty ? -60 : 10 * log10(on.reduce(0) { $0 + power[$1] } / Float(on.count) + 1e-9)
        return VoiceMap(level: level, loud: loud, sung: sung, notes: notes)
    }

    /// Высота голоса по автокорреляции. Поют там, где нота держится, в рэпе она всё время скользит.
    private static func melody(_ v: VoiceTrack, _ level: [UInt8]) -> (Float, [Float]) {
        guard let s = v.samples else { return (0, []) }
        let every = 4, rate = mixRate / Double(every), size = 1024, hop = Int(rate / 40), lo = Int(rate / 700), hi = Int(rate / 85)
        let n = v.frames / every
        var x = [Float](repeating: 0, count: n)
        for i in 0..<n { var a: Float = 0; for k in 0..<every { a += Float(s[i * every + k]) + Float(s[v.frames + i * every + k]) }; x[i] = a }
        var pitch: [Float] = []
        var corr = [Float](repeating: 0, count: hi + 2)
        for at in stride(from: 0, to: n - size - hi - 2, by: hop) {
            let l = Int(Double(at) / rate * VoiceMap.rate)
            guard l < level.count, level[l] > 255 - 4 * 16 else { pitch.append(-1); continue }
            var found: Float = -1
            x.withUnsafeBufferPointer { p in
                vDSP_conv(p.baseAddress! + at, 1, p.baseAddress! + at, 1, &corr, 1, vDSP_Length(hi + 2), vDSP_Length(size))
                var e: Float = 0
                vDSP_svesq(p.baseAddress! + at, 1, &e, vDSP_Length(size))
                guard e > 0 else { return }
                var best = lo
                for d in lo...hi where corr[d] > corr[best] { best = d }
                // Берём самый короткий период из почти одинаковых, чтобы не ошибиться на октаву.
                for d in lo..<best where corr[d] > corr[best] * 0.9 && corr[d] >= corr[d - 1] && corr[d] >= corr[d + 1] { best = d; break }
                guard corr[best] / e > 0.6 else { return }
                let a = corr[best - 1], b = corr[best], c = corr[best + 1], q = a - 2 * b + c, shift = abs(q) > 0 ? 0.5 * (a - c) / q : 0
                found = 69 + 12 * log2(Float(rate) / (Float(best) + shift) / 440)
            }
            pitch.append(found)
        }
        var notes = [Float](repeating: 0, count: 12), held = 0, voiced = 0
        for i in pitch.indices where pitch[i] > 0 {
            voiced += 1
            guard i >= 3, i + 3 < pitch.count, (-3...3).allSatisfy({ pitch[i + $0] > 0 && abs(pitch[i + $0] - pitch[i]) < 0.6 }) else { continue }
            held += 1
            notes[((Int(pitch[i].rounded()) % 12) + 12) % 12] += 1
        }
        let sum = notes.reduce(0, +)
        return (voiced > 0 ? Float(held) / Float(voiced) : 0, sum > 0 ? notes.map { $0 / sum } : notes)
    }
}
