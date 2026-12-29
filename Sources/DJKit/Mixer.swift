import AVFoundation
import MixCore

public let mixRate = 44_100.0

/// Трек в памяти: левый канал, затем правый.
public final class PCM: @unchecked Sendable {
    public private(set) var samples: UnsafeMutablePointer<Float>?
    public let frames: Int

    init(frames: Int) {
        self.frames = frames
        samples = dj_alloc(Int64(frames))
    }

    deinit { if let samples { dj_release(samples) } }

    var left: UnsafeBufferPointer<Float> { .init(start: samples, count: frames) }
    var right: UnsafeBufferPointer<Float> { .init(start: samples.map { $0 + frames }, count: frames) }

    /// Отдаёт память звуковому ядру, дальше ей владеет оно.
    func take() -> UnsafeMutablePointer<Float>? {
        defer { samples = nil }
        return samples
    }

    /// Не даёт системе выгрузить играющую песню на диск, когда памяти мало: из-за этого звук может заикнуться.
    /// Очень длинные записи не держим, они заняли бы слишком много.
    public func pin() { if let samples, frames < Int(mixRate) * 900 { dj_pin(samples) } }

    public static func decode(_ url: URL) throws -> PCM {
        let file = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(standardFormatWithSampleRate: mixRate, channels: 2)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else {
            throw DJError("Не понимаю формат файла")
        }
        if file.processingFormat.channelCount == 1 { converter.channelMap = [0, 0] }
        let ratio = mixRate / file.processingFormat.sampleRate
        let capacity = Int(Double(file.length) * ratio) + 8192
        let pcm = PCM(frames: capacity)
        let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32768)!
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536)!
        var written = 0
        var failure: Error?
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                do {
                    if file.framePosition >= file.length { state.pointee = .endOfStream; return nil }
                    try file.read(into: input)
                    if input.frameLength == 0 { state.pointee = .endOfStream; return nil }
                    state.pointee = .haveData
                    return input
                } catch {
                    failure = error
                    state.pointee = .endOfStream
                    return nil
                }
            }
            if let error { throw error }
            let n = min(Int(output.frameLength), capacity - written)
            if n > 0, let data = output.floatChannelData, let dst = pcm.samples {
                (dst + written).update(from: data[0], count: n)
                (dst + capacity + written).update(from: data[1], count: n)
                written += n
            }
            if status == .endOfStream || status == .error || n == 0 { break }
        }
        if written < Int(mixRate) { throw failure ?? DJError("Файл пустой или повреждён") }
        let result = PCM(frames: written)
        result.samples!.update(from: pcm.samples!, count: written)
        (result.samples! + written).update(from: pcm.samples! + capacity, count: written)
        // В битых файлах бывают бесконечности и «не числа»: они ломают и звук, и расчёты.
        for i in 0..<(written * 2) where !(abs(result.samples![i]) <= 8) { result.samples![i] = 0 }
        return result
    }
}

public struct DJError: LocalizedError {
    let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public typealias DeckState = dj_deck_state
public typealias MixState = dj_mix_state
public typealias Param = dj_param

/// Две деки и выход на колонки.
public final class Mixer {
    let core: OpaquePointer
    public let speaker: Speaker
    /// Звук переехал на другое устройство, внутри готовая фраза для человека.
    public var onDeviceChange: (@Sendable (String) -> Void)? { didSet { speaker.onMove = onDeviceChange } }

    public init() {
        core = dj_create(mixRate)
        speaker = Speaker(core: core)
    }

    deinit {
        speaker.close()
        dj_destroy(core)
    }

    public func start() throws { try speaker.start() }
    public var isRunning: Bool { speaker.isRunning }
    /// Что сейчас с выходом звука: устройство, запас, провалы.
    public var sound: Speaker.Health { speaker.health }
    /// Наушники в разъёме мака: только для диджея (`mine`) или вся музыка идёт туда.
    public func jack(mine: Bool) { speaker.jack(mine: mine) }
    /// Через что играть залу. `nil`: как выбрано в системе.
    public func hall(_ uid: String?) { speaker.use(uid) }
    /// Куда записывать всё, что случилось со звуком за вечер.
    public func journal(_ url: URL) { speaker.journal(url) }

    public func load(_ pcm: PCM, deck: Int, trim: Float) {
        let frames = pcm.frames
        guard let samples = pcm.take() else { return }
        dj_load(core, Int32(deck), samples, Int64(frames), trim)
    }

    /// Включает или выключает вырезание мата в уже загруженном треке.
    /// `draft`: места ещё уточнятся. Отдельный голос пока не трогаем, вернуть его обратно нельзя.
    public func patch(_ deck: Int, _ patches: [Censor.Patch], blurred: Bool, draft: Bool = false) {
        for p in patches { dj_patch(core, Int32(deck), Int64(p.start), blurred ? p.blurred : p.clean, Int64(p.frames)) }
        if blurred, !draft { hush(deck, patches) }
    }

    /// Загружает отдельный голос песни. С этого момента работают ручки DJ_VOICE и DJ_BEAT.
    public func voice(_ deck: Int, _ v: VoiceTrack, hush: [Censor.Patch] = []) {
        let n = v.frames
        guard let s = v.take() else { return }
        dj_voice(core, Int32(deck), s, Int64(n))
        self.hush(deck, hush)
    }
    /// Мат в отдельном голосе тоже глушим, иначе он вылезет, когда играет один голос.
    public func hush(_ deck: Int, _ patches: [Censor.Patch]) {
        for p in patches { dj_hush(core, Int32(deck), Int64(p.start), Int64(p.frames)) }
    }

    public func play(_ deck: Int, _ on: Bool) { dj_play(core, Int32(deck), on) }
    public func seek(_ deck: Int, seconds: Double) { dj_seek(core, Int32(deck), seconds * mixRate) }
    public func loop(_ deck: Int, _ range: ClosedRange<Double>?) {
        dj_loop(core, Int32(deck), range != nil, (range?.lowerBound ?? 0) * mixRate, (range?.upperBound ?? 0) * mixRate)
    }
    public func set(_ deck: Int, _ param: Param, _ value: Float) { dj_set(core, Int32(deck), param, value) }
    public func setEchoTime(_ deck: Int, _ seconds: Double) { dj_set_echo_time(core, Int32(deck), seconds) }
    public func setMaster(_ gain: Float) { dj_set_master(core, gain) }
    public func disarm() { dj_disarm(core) }

    public func arm(_ plan: TransitionPlan) {
        var t = plan.coreTransition()
        dj_arm(core, &t)
    }

    public func deck(_ i: Int) -> DeckState {
        var s = dj_deck_state()
        dj_deck_get(core, Int32(i), &s)
        return s
    }

    public var mix: MixState {
        var s = dj_mix_state()
        dj_mix_get(core, &s)
        return s
    }

    /// Рендер без колонок: для проверок и для прослушивания перехода в файл.
    public func renderOffline(seconds: Double) -> [[Float]] {
        let n = Int(seconds * mixRate)
        var l = [Float](repeating: 0, count: n), r = l
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                var i = 0
                while i < n {
                    let c = min(512, n - i)
                    dj_render(core, lp.baseAddress! + i, rp.baseAddress! + i, Int32(c))
                    i += c
                }
            }
        }
        return [l, r]
    }
}
