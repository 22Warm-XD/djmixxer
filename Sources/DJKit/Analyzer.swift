import Accelerate
import Foundation

/// Всё, что алгоритм сведения знает о треке. Считается один раз и хранится рядом с файлом.
public struct TrackAnalysis: Codable, Sendable {
    public static let version = 5
    public var version = TrackAnalysis.version
    public var duration: Double
    /// Обычно сетка одна, но бит посреди песни может смениться.
    public var grids: [Grid]
    /// Номер на колесе Camelot 1...12 и буква: true = B (мажор).
    public var camelot: Int
    public var major: Bool
    public var loudness: Double
    public var sections: [Section]
    /// Начало и энергия каждого такта 0...1.
    public var barStarts: [Double]
    public var barEnergy: [Float]
    /// Волна: 100 точек в секунду, бас / середина / верх.
    public var waveLow: [UInt8]
    public var waveMid: [UInt8]
    public var waveHigh: [UInt8]
    /// Звук по четвертям: по нему ищем повторы, когда нет текста. У старых разборов его нет.
    public var beats: Beats?

    public static let waveRate = 100.0

    public struct Section: Codable, Sendable, Hashable {
        public enum Kind: String, Codable, Sendable { case intro, calm, chorus, drop, breakdown, outro }
        public var start: Double
        public var end: Double
        public var kind: Kind
        public var energy: Float
    }

    public struct Grid: Codable, Sendable, Hashable {
        public var start: Double
        public var end: Double
        public var bpm: Double
        /// Время первой сильной доли, секунды (может быть чуть меньше начала).
        public var firstDownbeat: Double
        /// 0...1: насколько ровно удары ложатся на сетку.
        public var confidence: Double
        public var beat: Double { 60 / bpm }
        public var bar: Double { 240 / bpm }
        public func barTime(_ i: Int) -> Double { firstDownbeat + Double(i) * bar }
        public func barIndex(_ t: Double) -> Int { Int(((t - firstDownbeat) / bar).rounded()) }
    }

    public func grid(at t: Double) -> Grid { grids.last { $0.start <= t + 0.03 } ?? grids[0] }
    /// Сетка, которая занимает больше всего времени.
    public var main: Grid { grids.max { $0.end - $0.start < $1.end - $1.start }! }
    public var bpm: Double { main.bpm }
    public var firstDownbeat: Double { grids[0].firstDownbeat }
    public var gridConfidence: Double { main.confidence }
    public var key: String { "\(camelot)\(major ? "B" : "A")" }
    /// Усиление, чтобы все треки звучали одинаково громко.
    public var trim: Float { Float(pow(10, min(max(-11 - loudness, -12), 6) / 20)) }
}

public enum Analyzer {
    static let fftSize = 2048
    static let hop = 441 // ровно 100 кадров в секунду

    public static func analyze(_ pcm: PCM) -> TrackAnalysis {
        let n = pcm.frames
        let duration = Double(n) / mixRate
        var mono = [Float](repeating: 0, count: n)
        vDSP_vadd(pcm.left.baseAddress!, 1, pcm.right.baseAddress!, 1, &mono, 1, vDSP_Length(n))
        var half: Float = 0.5
        vDSP_vsmul(mono, 1, &half, &mono, 1, vDSP_Length(n))

        let spec = spectrum(mono)
        let grids = grids(spec, mono: mono, duration: duration)
        let bars = barFeatures(spec, grids: grids)
        let sections = structure(bars, duration: duration)
        let key = musicalKey(spec.chroma)
        let wave = waveform(mono)

        return TrackAnalysis(
            duration: duration, grids: grids,
            camelot: key.0, major: key.1, loudness: loudness(pcm), sections: sections,
            barStarts: bars.starts, barEnergy: bars.energy, waveLow: wave.0, waveMid: wave.1, waveHigh: wave.2, beats: beats(spec, grids, duration: duration)
        )
    }

    // MARK: Спектр

    struct Spectrum {
        var onset: [Float]          // насколько резко вырос звук
        var lowOnset: [Float]       // то же, только бас и бочка
        var bands: [[Float]]        // 12 полос, логарифм, по кадрам
        var frameChroma: [[Float]]  // 12 нот, по полсекунды
        var chroma: [Float]
        var power: [Float]
    }

    static func spectrum(_ x: [Float]) -> Spectrum {
        let frames = max(1, x.count / hop)
        let log2n = vDSP_Length(11)
        let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        let bins = fftSize / 2
        let edges: [Int] = (0...24).map { i in
            let f = 40 * pow(16_000.0 / 40, Double(i) / 24)
            return max(1, min(bins - 1, Int(f / mixRate * Double(fftSize))))
        }
        // Уникальные полосы: внизу границы сливаются.
        var bandRanges: [Range<Int>] = []
        for i in 0..<24 {
            let lo = max(edges[i], bandRanges.last?.upperBound ?? 1)
            let hi = max(lo + 1, edges[i + 1])
            bandRanges.append(lo..<hi)
        }

        var prev = [Float](repeating: 0, count: 24)
        var onset = [Float](repeating: 0, count: frames)
        var lowOnset = onset, power = onset
        var bands = [[Float]](repeating: [], count: frames)
        var buf = [Float](repeating: 0, count: fftSize)
        var re = [Float](repeating: 0, count: bins), im = re, mag = re

        for f in 0..<frames {
            // Окно по центру кадра.
            let start = f * hop - fftSize / 2
            for i in 0..<fftSize {
                let k = start + i
                buf[i] = k >= 0 && k < x.count ? x[k] * window[i] : 0
            }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    buf.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(bins))
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    split.imagp[0] = 0
                    vDSP_zvmags(&split, 1, &mag, 1, vDSP_Length(bins))
                }
            }
            var band = [Float](repeating: 0, count: 24)
            var flux: Float = 0, low: Float = 0, total: Float = 0
            for (b, range) in bandRanges.enumerated() {
                var s: Float = 0
                for i in range { s += mag[i] }
                total += s
                s = log10(1 + s * 0.05)
                band[b] = s
                let d = max(0, s - prev[b])
                flux += d
                if b < 5 { low += d }
            }
            prev = band
            onset[f] = f == 0 ? 0 : flux + low
            lowOnset[f] = f == 0 ? 0 : low
            bands[f] = band
            power[f] = total
        }

        // Хрома: длинное окно, чтобы различать ноты.
        let bigLog = vDSP_Length(14), big = 1 << 14
        let bigSetup = vDSP_create_fftsetup(bigLog, FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(bigSetup) }
        var bigWindow = [Float](repeating: 0, count: big)
        vDSP_hann_window(&bigWindow, vDSP_Length(big), Int32(vDSP_HANN_NORM))
        var pitch = [Int](repeating: -1, count: big / 2)
        for i in 1..<(big / 2) {
            let f = Double(i) * mixRate / Double(big)
            if f > 60 && f < 2100 { pitch[i] = ((Int((12 * log2(f / 440)).rounded()) + 9) % 12 + 12) % 12 }
        }
        var frameChroma: [[Float]] = []
        var chroma = [Float](repeating: 0, count: 12)
        var bre = [Float](repeating: 0, count: big / 2), bim = bre, bmag = bre
        var bbuf = [Float](repeating: 0, count: big)
        var pos = 0
        while pos + big <= x.count {
            x.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + pos, 1, bigWindow, 1, &bbuf, 1, vDSP_Length(big)) }
            bre.withUnsafeMutableBufferPointer { rp in
                bim.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    bbuf.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(big / 2))
                    }
                    vDSP_fft_zrip(bigSetup, &split, 1, bigLog, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &bmag, 1, vDSP_Length(big / 2))
                }
            }
            var c = [Float](repeating: 0, count: 12)
            for i in 2..<(big / 2 - 1) where pitch[i] >= 0 && bmag[i] > bmag[i - 1] && bmag[i] >= bmag[i + 1] {
                c[pitch[i]] += sqrt(bmag[i])
            }
            let sum = c.reduce(0, +)
            if sum > 0 { for i in 0..<12 { c[i] /= sum; chroma[i] += c[i] } }
            frameChroma.append(c)
            pos += Int(mixRate / 2)
        }
        return Spectrum(onset: onset, lowOnset: lowOnset, bands: bands, frameChroma: frameChroma, chroma: chroma, power: power)
    }

    // MARK: Темп и сетка

    /// Одна сетка на весь трек, а если она плохо ложится, ищем место, где сменился бит.
    static func grids(_ s: Spectrum, mono: [Float], duration: Double) -> [TrackAnalysis.Grid] {
        typealias Piece = (from: Int, to: Int, bpm: Double, phase: Double, score: Double) // кадры по 10 мс, фаза от начала трека
        let n = s.onset.count
        func piece(_ a: Int, _ b: Int, quick: Bool) -> Piece {
            let samples = quick ? [] : Array(mono[(a * hop)..<min(mono.count, b * hop)])
            let g = tempo(Array(s.onset[a..<b]), mono: samples, quick: quick)
            return (a, b, g.bpm, Double(a) / 100 + g.phase, g.score)
        }
        /// Самый плохой отрезок в 16 секунд: во сколько раз на сетке громче, чем в среднем.
        func worst(_ p: Piece) -> Double {
            let period = 6000 / p.bpm
            var low = Double.infinity
            for a in stride(from: p.from, through: p.to - 1600, by: 800) {
                var on = 0.0, count = 0.0, all = 0.0
                for f in a..<(a + 1600) {
                    let v = Double(s.onset[f]), x = Double(f) - p.phase * 100
                    all += v
                    if abs(x - (x / period).rounded() * period) <= 2 { on += v; count += 1 }
                }
                if all > 0, count > 0 { low = min(low, on / count / (all / 1600)) }
            }
            return low
        }
        func split(_ p: Piece, depth: Int) -> [Piece] {
            let least = 1600, step = 400
            guard depth < 3, p.to - p.from >= least * 2, p.score < 3.6 || worst(p) < 1.6 else { return [p] }
            var best: (gain: Double, a: Piece, b: Piece)?
            for cut in stride(from: p.from + least, through: p.to - least, by: step) {
                let a = piece(p.from, cut, quick: true), b = piece(cut, p.to, quick: true)
                let total = (a.score * Double(cut - p.from) + b.score * Double(p.to - cut)) / Double(p.to - p.from)
                if total > best?.gain ?? 0 { best = (total, a, b) }
            }
            // Короткие куски всегда ложатся чуть лучше, поэтому требуем заметной разницы.
            guard let best, best.gain > p.score * 1.25 else { return [p] }
            // Точное место: где удары перестают попадать в первую сетку и начинают во вторую.
            let cut = best.a.to
            func hit(_ g: Piece, _ f: Int) -> Double {
                let period = 6000 / g.bpm
                let d = ((Double(f) - g.phase * 100) / period).rounded() * period + g.phase * 100 - Double(f)
                return abs(d) <= 2 ? 1 : 0
            }
            var sum = 0.0, top = -Double.infinity, at = cut
            for f in max(p.from + 800, cut - 500)..<min(p.to - 800, cut + 500) {
                sum += Double(s.onset[f]) * (hit(best.a, f) - hit(best.b, f))
                if sum > top { top = sum; at = f + 1 }
            }
            return split(piece(p.from, at, quick: false), depth: depth + 1) + split(piece(at, p.to, quick: false), depth: depth + 1)
        }
        var out: [TrackAnalysis.Grid] = []
        for p in split(piece(0, n, quick: false), depth: 0) {
            let beat = 60 / p.bpm, start = Double(p.from) / 100, end = p.to == n ? duration : Double(p.to) / 100
            var first = downbeat(s, beat: beat, phase: p.phase, from: start, to: end)
            while first - beat * 4 > start - 0.05 { first -= beat * 4 }
            let c = min(1, max(0, (p.score - 1.2) / 3.2))
            // Куски с одной и той же сеткой склеиваем обратно.
            if let last = out.last, abs(last.bpm - p.bpm) < 0.02 {
                let k = (first - last.firstDownbeat) / beat
                if abs(k - k.rounded()) * beat < 0.02 { out[out.count - 1].end = end; continue }
            }
            out.append(.init(start: out.isEmpty ? 0 : start, end: end, bpm: p.bpm, firstDownbeat: first, confidence: c))
        }
        return out
    }

    static func tempo(_ raw: [Float], mono: [Float], quick: Bool = false) -> (bpm: Double, phase: Double, confidence: Double, score: Double) {
        // Убираем медленные изменения, оставляем удары.
        let n = raw.count
        var env = [Float](repeating: 0, count: n)
        var prefix = [Float](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + raw[i] }
        for i in 0..<n {
            let a = max(0, i - 40), b = min(n, i + 41)
            env[i] = max(0, raw[i] - (prefix[b] - prefix[a]) / Float(b - a))
        }
        guard n > 1000 else { return (120, 0, 0, 0) }

        // Автокорреляция: какой период повторяется.
        let maxLag = 400
        var ac = [Double](repeating: 0, count: maxLag + 1)
        env.withUnsafeBufferPointer { p in
            for lag in 20...maxLag {
                var s: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &s, vDSP_Length(n - lag))
                ac[lag] = Double(s) / Double(n - lag)
            }
        }
        func acAt(_ lag: Double) -> Double {
            let i = Int(lag)
            guard i >= 20, i < maxLag else { return 0 }
            let f = lag - Double(i)
            return ac[i] * (1 - f) + ac[i + 1] * f
        }
        var scored: [(Double, Double)] = []
        for b in stride(from: 65.0, through: 185, by: 0.25) {
            let lag = 6000 / b
            // Доля, такт и половина доли должны совпасть.
            let s = acAt(lag) + 0.6 * acAt(lag * 2) + 0.4 * acAt(lag * 4) + 0.25 * acAt(lag / 2)
            let prior = exp(-0.5 * pow(log2(b / 118) / 0.75, 2))
            scored.append((b, s * prior))
        }
        scored.sort { $0.1 > $1.1 }
        var peaks: [Double] = []
        for (b, _) in scored where peaks.allSatisfy({ abs($0 - b) / b > 0.03 }) {
            peaks.append(b)
            if peaks.count == 3 { break }
        }

        // Точная подгонка: сетка на весь трек, перебираем темп и сдвиг.
        func fit(_ bpm: Double) -> (score: Double, phase: Double) {
            let period = 6000 / bpm
            let slots = Int(period.rounded(.up))
            var hist = [Double](repeating: 0, count: slots + 2)
            let toSlot = Double(slots) / period
            for i in 0..<n where env[i] > 0 {
                let ph = (Double(i).truncatingRemainder(dividingBy: period)) * toSlot
                let k = Int(ph)
                let f = ph - Double(k)
                hist[k % slots] += Double(env[i]) * (1 - f)
                hist[(k + 1) % slots] += Double(env[i]) * f
            }
            var best = 0.0, at = 0
            for k in 0..<slots {
                let s = hist[k] + 0.5 * (hist[(k + 1) % slots] + hist[(k + slots - 1) % slots])
                if s > best { best = s; at = k }
            }
            let mean = hist[0..<slots].reduce(0, +) / Double(slots)
            // Уточнение пика параболой.
            let l = hist[(at + slots - 1) % slots], c = hist[at], r = hist[(at + 1) % slots]
            let den = l - 2 * c + r
            let off = den < 0 ? 0.5 * (l - r) / den : 0
            return (mean > 0 ? best / (2 * mean) : 0, (Double(at) + off) / toSlot / 100)
        }
        var best = (bpm: peaks.first ?? 120, score: 0.0, phase: 0.0)
        for p in peaks {
            let weight = p == peaks[0] ? 1.0 : 0.8
            for step in quick ? -8...8 : -60...60 {
                let b = p * (1 + Double(step) * (quick ? 0.002 : 0.0003))
                let f = fit(b)
                if f.score * weight > best.score { best = (b, f.score * weight, f.phase) }
            }
        }
        if quick { return (best.bpm, best.phase, 0, best.score) }
        let coarse = best.bpm
        best.score = 0
        for step in -40...40 {
            let b = coarse + Double(step) * 0.005
            let f = fit(b)
            if f.score > best.score { best = (b, f.score, f.phase) }
        }
        // Почти вся музыка пишется в целом темпе.
        let whole = best.bpm.rounded()
        if abs(whole - best.bpm) < 0.12 {
            let f = fit(whole)
            if f.score > best.score * 0.9 { best = (whole, f.score, f.phase) }
        }
        let confidence = min(1, max(0, (best.score - 1.2) / 3.2))
        return (best.bpm, refine(best.phase, bpm: best.bpm, mono: mono), confidence, best.score)
    }

    /// Спектр размывает удар на 10 мс, поэтому точное начало ищем по самой волне.
    static func refine(_ phase: Double, bpm: Double, mono: [Float]) -> Double {
        let beat = 60 / bpm * mixRate
        let bin = 44, span = 60 // по 1 мс, ±60 мс
        var profile = [Float](repeating: 0, count: span * 2 + 1)
        var pos = phase * mixRate
        while pos < Double(mono.count) {
            let c = Int(pos)
            if c - (span + 1) * bin > 0, c + (span + 2) * bin < mono.count {
                var local = [Float](repeating: 0, count: span * 2 + 1)
                mono.withUnsafeBufferPointer { p in
                    for i in 0...(span * 2) {
                        vDSP_rmsqv(p.baseAddress! + c + (i - span) * bin, 1, &local[i], vDSP_Length(bin))
                    }
                }
                let top = local.max() ?? 0
                if top > 0.01 { for i in 0...(span * 2) { profile[i] += local[i] } }
            }
            pos += beat
        }
        var bestRise: Float = 0, at = span
        for i in 6..<(span * 2 - 6) {
            let before = profile[(i - 6)..<i].reduce(0, +) / 6
            let after = profile[i..<(i + 6)].reduce(0, +) / 6
            let rise = (after - before) * (1 - 0.5 * Float(abs(i - span)) / Float(span))
            if rise > bestRise { bestRise = rise; at = i }
        }
        return phase + Double((at - span) * bin) / mixRate
    }

    static func downbeat(_ s: Spectrum, beat: Double, phase: Double, from: Double, to end: Double) -> Double {
        // Сильная доля: больше баса, смена аккорда.
        var score = [Double](repeating: 0, count: 4)
        var count = [Double](repeating: 0, count: 4)
        var i = 0
        while true {
            let t = phase + Double(i) * beat
            if t + beat > min(end, Double(s.onset.count) / 100) { break }
            let f = Int(t * 100)
            var low: Float = 0
            // Первый удар бывает чуть раньше начала записи, тогда кадры выходят за край.
            for k in f - 2...f + 4 where s.lowOnset.indices.contains(k) { low = max(low, s.lowOnset[k]) }
            var harmonic: Float = 0
            // Хрома снимается окном 0.37 с каждые полсекунды.
            let a = Int((t - 0.55) * 2), b = Int((t + 0.1) * 2)
            if a >= 0, b < s.frameChroma.count, a < b {
                for k in 0..<12 { harmonic += abs(s.frameChroma[a][k] - s.frameChroma[b][k]) }
            }
            score[i % 4] += Double(low) * 0.5 + Double(harmonic) * 2
            count[i % 4] += 1
            i += 1
        }
        for k in 0..<4 where count[k] > 0 { score[k] /= count[k] }
        let best = score.indices.max { score[$0] < score[$1] } ?? 0
        return phase + Double(best) * beat
    }

    // MARK: Части песни

    struct Bars { var features: [[Float]]; var energy: [Float]; var starts: [Double]; var parts: [Range<Int>] }

    static func barFeatures(_ s: Spectrum, grids: [TrackAnalysis.Grid]) -> Bars {
        var spans: [(Double, Double)] = [], parts: [Range<Int>] = []
        for g in grids {
            let from = spans.count
            for b in 0..<max(1, Int((g.end - g.firstDownbeat) / g.bar + 0.02)) { spans.append((g.barTime(b), g.barTime(b + 1))) }
            parts.append(from..<spans.count)
        }
        var features: [[Float]] = [], energy: [Float] = []
        for span in spans {
            let a = max(0, Int(span.0 * 100))
            let e = min(s.bands.count, Int(span.1 * 100))
            var v = [Float](repeating: 0, count: 36)
            if e > a {
                for f in a..<e { for k in 0..<24 { v[k] += s.bands[f][k] } }
                for k in 0..<24 { v[k] /= Float(e - a) }
                let ca = a / 50, ce = min(s.frameChroma.count, max(ca + 1, e / 50))
                if ce > ca { for f in ca..<ce { for k in 0..<12 { v[24 + k] += s.frameChroma[f][k] * 6 / Float(ce - ca) } } }
            }
            features.append(v)
            // Бас и верх говорят о плотности больше, чем середина с голосом.
            energy.append(v[0..<6].reduce(0, +) * 1.4 + v[6..<16].reduce(0, +) * 0.6 + v[16..<24].reduce(0, +))
        }
        let sorted = energy.sorted()
        let lo = sorted[Int(Double(sorted.count - 1) * 0.05)], hi = sorted[Int(Double(sorted.count - 1) * 0.95)]
        energy = energy.map { hi > lo ? min(1, max(0, ($0 - lo) / (hi - lo))) : 0.5 }
        return Bars(features: features, energy: energy, starts: spans.map(\.0), parts: parts)
    }

    static func structure(_ bars: Bars, duration: Double) -> [TrackAnalysis.Section] {
        let n = bars.energy.count
        guard n >= 8 else {
            return [.init(start: 0, end: duration, kind: .calm, energy: 0.5)]
        }
        // Новизна: насколько 4 такта после непохожи на 4 до.
        func mean(_ r: Range<Int>) -> [Float] {
            var v = [Float](repeating: 0, count: 36)
            for i in r { for k in 0..<36 { v[k] += bars.features[i][k] } }
            return v.map { $0 / Float(max(1, r.count)) }
        }
        var novelty = [Float](repeating: 0, count: n + 1)
        // У краёв окно неполное и врёт, поэтому первые и последние 4 такта пропускаем.
        for i in 4...(n - 4) {
            let a = mean(max(0, i - 4)..<i), b = mean(i..<min(n, i + 4))
            var d: Float = 0
            for k in 0..<36 { d += (a[k] - b[k]) * (a[k] - b[k]) }
            novelty[i] = sqrt(d)
        }
        // Фразы почти всегда по 4 или 8 тактов: находим их сдвиг.
        let average = novelty.reduce(0, +) / Float(n)
        var cuts = [0]
        for part in bars.parts {
            if part.lowerBound > 0 { cuts.append(part.lowerBound) } // сменился бит, значит, началась новая часть
            var shift = 0
            var bestShift: Float = -1
            for s in 0..<4 {
                var v: Float = 0
                var i = part.lowerBound + s
                while i < part.upperBound { v += novelty[i] * novelty[i]; i += 4 } // квадрат: важны пики, а не их склоны
                v /= Float(max(1, (part.count - s + 3) / 4))
                if v > bestShift { bestShift = v; shift = s }
            }
            for i in stride(from: part.lowerBound + shift, to: min(part.upperBound, n - 1), by: 4) where i > 0 {
                let local = novelty[max(0, i - 3)...min(n, i + 3)].max() ?? 0
                if novelty[i] > average * 1.25, novelty[i] >= local * 0.85, i - cuts.last! >= 4 { cuts.append(i) }
            }
        }
        cuts.append(n)

        var sections: [TrackAnalysis.Section] = []
        for i in 0..<(cuts.count - 1) {
            let r = cuts[i]..<cuts[i + 1]
            let e = bars.energy[r].reduce(0, +) / Float(r.count)
            sections.append(.init(
                start: i == 0 ? 0 : bars.starts[r.lowerBound],
                end: i == cuts.count - 2 ? duration : bars.starts[r.upperBound],
                kind: .calm, energy: e))
        }
        // Припев или дроп: самые плотные части.
        let energies = sections.map(\.energy).sorted()
        let top = energies.last ?? 1, median = energies[energies.count / 2]
        let threshold = max(median, top - 0.18)
        for i in sections.indices {
            if sections[i].energy >= threshold { sections[i].kind = .chorus }
            else if sections[i].energy < 0.3 { sections[i].kind = .breakdown }
        }
        if sections.count > 1 {
            if sections[0].kind != .chorus, sections[0].end < duration * 0.3 { sections[0].kind = .intro }
            let last = sections.count - 1
            if sections[last].kind != .chorus, sections[last].start > duration * 0.6 { sections[last].kind = .outro }
        }
        return sections
    }

    // MARK: Тональность, громкость, волна

    static func musicalKey(_ chroma: [Float]) -> (Int, Bool) {
        let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        func corr(_ p: [Double], _ root: Int) -> Double {
            let c = (0..<12).map { Double(chroma[($0 + root) % 12]) }
            let mc = c.reduce(0, +) / 12, mp = p.reduce(0, +) / 12
            var xy = 0.0, xx = 1e-12, yy = 1e-12
            for i in 0..<12 {
                xy += (c[i] - mc) * (p[i] - mp)
                xx += (c[i] - mc) * (c[i] - mc)
                yy += (p[i] - mp) * (p[i] - mp)
            }
            return xy / sqrt(xx * yy)
        }
        var best = (-2.0, 0, true)
        for r in 0..<12 {
            let a = corr(major, r), b = corr(minor, r)
            if a > best.0 { best = (a, r, true) }
            if b > best.0 { best = (b, r, false) }
        }
        // C-мажор = 8B, шаг по квинтам. Ля-минор = 8A.
        let relative = best.2 ? best.1 : (best.1 + 3) % 12
        return ((relative * 7 + 7) % 12 + 1, best.2)
    }

    /// Громкость по BS.1770 (как у стримингов), в LUFS.
    static func loudness(_ pcm: PCM) -> Double {
        let shelf: [Double] = [1.5308412300503478, -2.6509799951547297, 1.1690790799215869, -1.6636551132560204, 0.7125954280732254]
        let high: [Double] = [1, -2, 1, -1.9891696736297957, 0.9891990357870394]
        let block = Int(mixRate * 0.4), step = block / 4
        let n = pcm.frames
        var energy = [Double](repeating: 0, count: n / step + 1)
        let setup = vDSP_biquad_CreateSetup(shelf + high, 2)!
        defer { vDSP_biquad_DestroySetup(setup) }
        for ch in [pcm.left, pcm.right] {
            var delay = [Float](repeating: 0, count: 6)
            var out = [Float](repeating: 0, count: n)
            vDSP_biquad(setup, &delay, ch.baseAddress!, 1, &out, 1, vDSP_Length(n))
            out.withUnsafeBufferPointer { p in
                for i in 0..<(n / step) {
                    var ms: Float = 0
                    vDSP_measqv(p.baseAddress! + i * step, 1, &ms, vDSP_Length(step))
                    energy[i] += Double(ms)
                }
            }
        }
        var blocks: [Double] = []
        for i in 0..<max(0, n / step - 3) { blocks.append((energy[i] + energy[i + 1] + energy[i + 2] + energy[i + 3]) / 4) }
        func lufs(_ e: Double) -> Double { -0.691 + 10 * log10(max(e, 1e-12)) }
        let loud = blocks.filter { lufs($0) > -70 }
        guard !loud.isEmpty else { return -14 }
        let gate = lufs(loud.reduce(0, +) / Double(loud.count)) - 10
        let kept = loud.filter { lufs($0) > gate }
        return kept.isEmpty ? -14 : lufs(kept.reduce(0, +) / Double(kept.count))
    }

    static func waveform(_ x: [Float]) -> ([UInt8], [UInt8], [UInt8]) {
        let count = x.count / hop
        var low = [Float](repeating: 0, count: count), mid = low, high = low
        var a: Float = 0, a2: Float = 0, b: Float = 0
        let ka: Float = 1 - exp(-2 * .pi * 180 / Float(mixRate)), kb: Float = 1 - exp(-2 * .pi * 2500 / Float(mixRate))
        for i in 0..<count {
            var pl: Float = 0, pm: Float = 0, ph: Float = 0
            for k in (i * hop)..<((i + 1) * hop) {
                let s = x[k]
                a += (s - a) * ka
                a2 += (a - a2) * ka
                b += (s - b) * kb
                pl = max(pl, abs(a2))
                pm = max(pm, abs(b - a))
                ph = max(ph, abs(s - b))
            }
            low[i] = pl; mid[i] = pm; high[i] = ph
        }
        func pack(_ v: [Float]) -> [UInt8] {
            let s = v.sorted()
            let top = max(s.isEmpty ? 0 : s[Int(Double(s.count - 1) * 0.995)], 1e-4)
            return v.map { UInt8(min(255, max(0, $0 / top * 255))) }
        }
        return (pack(low), pack(mid), pack(high))
    }
}
