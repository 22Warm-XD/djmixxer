import Accelerate
import Foundation

/// Припев по звуку. Текст со временем есть не у каждой песни, а припев всё равно звучит в ней несколько раз почти одинаково.
extension Analyzer {
    /// Звук по четвертям такта: 24 полосы и 12 нот, по байту на каждую.
    static func beats(_ s: Spectrum, _ grids: [TrackAnalysis.Grid], duration: Double) -> TrackAnalysis.Beats {
        var at: [Double] = [], out = Data()
        for (n, g) in grids.enumerated() where g.beat > 0.1 {
            let end = n + 1 < grids.count ? grids[n + 1].start : duration
            var t = g.firstDownbeat
            while t + g.beat * 0.5 < end {
                let x = max(0, Int(t * 100)), y = min(s.bands.count, Int((t + g.beat) * 100))
                var v = [Float](repeating: 0, count: 36)
                if y > x {
                    for f in x..<y { for k in 0..<24 { v[k] += s.bands[f][k] } }
                    for k in 0..<24 { v[k] /= Float(y - x) * 8 }
                    // Кадр нот длинный, его середина на 0.19 с позже начала.
                    let c = min(s.frameChroma.count - 1, max(0, Int(((t + g.beat / 2 - 0.19) * 2).rounded())))
                    if c >= 0 { for k in 0..<12 { v[24 + k] = s.frameChroma[c][k] * 2 } }
                }
                at.append((t * 1000).rounded() / 1000)
                for q in v { out.append(UInt8(q.isFinite ? max(0, min(1, q)) * 255 : 0)) }
                t += g.beat
            }
        }
        return .init(at: at, sound: out)
    }

    static func beats(_ pcm: PCM, _ a: TrackAnalysis) -> TrackAnalysis.Beats {
        var mono = [Float](repeating: 0, count: pcm.frames)
        for i in 0..<pcm.frames { mono[i] = (pcm.left[i] + pcm.right[i]) / 2 }
        return beats(spectrum(mono), a.grids, duration: a.duration)
    }
}

extension TrackAnalysis {
    public struct Beats: Codable, Sendable {
        public var at: [Double]
        public var sound: Data
    }

    /// Кусок песни, который звучит несколько раз почти одинаково, и все его повторы: скорее всего, это припев.
    /// `parts`: где, по мнению macOS, начинаются части песни.
    /// Веса подобраны на 213 песнях, где припев известен по тексту.
    func repeats(parts: [Double] = []) -> [ClosedRange<Double>] {
        guard let beats, beats.at.count > 64, beats.at.count < 2600, beats.sound.count == beats.at.count * 36 else { return [] }
        let n = beats.at.count, at = beats.at, window = 16
        let raw = beats.sound.map { Float($0) / 255 }
        // Каждая полоса и нота относительно самой песни, потом каждая четверть как направление.
        var x = raw
        for k in 0..<36 {
            var m: Float = 0, d: Float = 0
            for i in 0..<n { m += raw[i * 36 + k] }
            m /= Float(n)
            for i in 0..<n { let q = raw[i * 36 + k] - m; d += q * q }
            let w = 1 / (Float(k < 24 ? 24 : 12).squareRoot() * ((d / Float(n)).squareRoot() + 1e-4))
            for i in 0..<n { x[i * 36 + k] = (raw[i * 36 + k] - m) * w }
        }
        for i in 0..<n {
            var s: Float = 0
            for k in 0..<36 { s += x[i * 36 + k] * x[i * 36 + k] }
            s = 1 / (s.squareRoot() + 1e-3)
            for k in 0..<36 { x[i * 36 + k] *= s }
        }
        var y = x, like = [Float](repeating: 0, count: n * n)
        vDSP_mtrans(x, 1, &y, 1, 36, vDSP_Length(n))
        vDSP_mmul(x, 1, y, 1, &like, 1, vDSP_Length(n), vDSP_Length(n), 36)
        // Похожи ли четыре такта отсюда на четыре такта оттуда.
        var same = [Float](repeating: 0, count: n * n)
        for lag in window..<n {
            var sum: Float = 0
            for i in 0..<(n - lag) {
                sum += like[i * n + i + lag]
                if i >= window { sum -= like[(i - window) * n + i - window + lag] }
                if i >= window - 1 { let a = i - window + 1; same[a * n + a + lag] = sum / Float(window); same[(a + lag) * n + a] = sum / Float(window) }
            }
        }
        var all: [Float] = []
        for i in stride(from: 0, to: n - window, by: 3) { for j in stride(from: i + window, to: n - window, by: 5) { all.append(same[i * n + j]) } }
        guard all.count > 50 else { return [] }
        all.sort()
        let mid = Double(all[all.count / 2]), span = Double(all[all.count * 99 / 100]) - mid + 1e-6, cut = mid + span * 0.65
        func pair(_ i: Int, _ j: Int) -> Double { i >= 0 && j >= 0 && i + window <= n && j + window <= n && abs(i - j) >= window ? Double(same[i * n + j]) : mid }

        // Плотность звука: в припеве она обычно выше.
        let power = (0..<n).map { i -> Float in var s: Float = 0; for k in 0..<24 { s += raw[i * 36 + k] * (k < 6 ? 1.4 : k < 16 ? 0.6 : 1) }; return s }
        let order = power.sorted(), low = order[n / 20], high = order[n * 19 / 20]
        var sum = [0.0]
        for p in power { sum.append(sum.last! + Double(min(1, max(0, (p - low) / (high - low + 1e-6))))) }
        func energy(_ a: Int, _ b: Int) -> Double { (sum[min(n, b)] - sum[a]) / Double(max(1, min(n, b) - a)) }

        let bars = (0..<n).filter { i in let g = grid(at: at[i]), k = Int(((at[i] - g.firstDownbeat) / g.beat).rounded()); return (k % 4 + 4) % 4 == 0 }
        let border = (0..<n).map { i in parts.contains { abs($0 - at[i]) < main.bar * 0.7 } }
        var best = (score: -Double.infinity, starts: [Int](), length: 0)
        for length in [16, 24, 32, 48, 64] where length * 2 < n {
            for a in bars where a + length < n {
                var found: [(at: Int, like: Double)] = []
                for b in 0..<(n - length) where abs(a - b) >= length {
                    var v = 0.0, worst = 1.0, c = 0.0, o = 0
                    while o + window <= length { let q = Double(same[(a + o) * n + b + o]); v += q; worst = min(worst, q); c += 1; o += window }
                    if v / c > cut, worst > cut - 0.1 { found.append((b, v / c)) }
                }
                guard !found.isEmpty else { continue }
                found.sort { $0.like > $1.like }
                var others: [(at: Int, like: Double)] = []
                for f in found where others.allSatisfy({ abs($0.at - f.at) >= length }) { others.append(f) }
                let starts = ([a] + others.map(\.at)).sorted(), count = Double(starts.count), more = Double(others.count)
                let cover = count * Double(length) / Double(n)
                var blocks = 1
                for (p, q) in zip(starts, starts.dropFirst()) where q - p > length + 8 { blocks += 1 }
                var score = 1.48 * min(cover, 0.5) - 1.4 * max(0, cover - 0.5) + 0.14 * Double(min(blocks, 4)) - (length == 24 || length == 48 ? 0.16 : 0)
                score += 1.01 * min(1.5, others.reduce(0) { $0 + ($1.like - mid) / span } / more)
                score += starts.reduce(0) { r, s in
                    let e = energy(s, s + length)
                    return r + 0.27 * e + 0.2 * (e - (s >= 16 ? energy(s - 16, s) : 0.5)) + 0.24 * (parts.isEmpty ? 0.4 : border[s] ? 1 : 0)
                } / count
                // У припева повтор начинается и кончается резко.
                score += others.reduce(0) { r, o in r + (0.1 * (o.like - pair(a - window, o.at - window)) + 0.09 * (o.like - pair(a + length, o.at + length))) / span } / more
                if score > best.score { best = (score, starts, length) }
            }
        }
        return best.starts.compactMap { s in
            let from = max(0, at[s]), to = min(duration, s + best.length < n ? at[s + best.length] : duration)
            return to - from > main.bar * 2 ? from...to : nil
        }
    }
}
