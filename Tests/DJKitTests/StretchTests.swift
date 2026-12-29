import Foundation
import MixCore
import Testing
@testable import DJKit

/// Насколько целыми остаются удары, когда темп изменён. STRETCH=/библиотека
/// Для каждого сильного удара: похож ли он на себя (1 = как в оригинале) и на сколько миллисекунд он сдвинулся от своего места.
enum Hits {
    static let hop = 64
    /// Огибающая верха и середины: разность соседних отсчётов, энергия по 1,45 мс.
    static func envelope(_ l: UnsafeBufferPointer<Float>, _ a: Int, _ n: Int) -> [Float] {
        (0..<(n / hop)).map { k in
            var e: Float = 0
            for i in 0..<hop { let j = a + k * hop + i; if j > 0, j < l.count { let d = l[j] - l[j - 1]; e += d * d } }
            return (e / Float(hop)).squareRoot()
        }
    }
    static func attacks(_ e: [Float]) -> [Int] {
        let mean = e.reduce(0, +) / Float(max(1, e.count))
        var out: [Int] = []
        for k in 16..<(e.count - 40) {
            let before = e[(k - 14)..<(k - 2)].reduce(0, +) / 12, now = (e[k] + e[k + 1]) / 2
            if now > before * 2.6 + mean * 0.3, now > mean * 1.4, k - (out.last ?? -99) > 60 { out.append(k) }
        }
        return out
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STRETCH"] != nil), arguments: [0.92, 0.97, 1.03, 1.08]) func stretchKeepsHits(_ tempo: Double) async throws {
    let store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["STRETCH"]!))
    let list = (store.load("files", as: [Track].self) ?? []).filter { store.file(for: $0) != nil }
    let some = stride(from: 0, to: list.count, by: max(1, list.count / 14)).prefix(14).map { list[$0] }
    do {
        var all: [(sim: Double, off: Double)] = []
        for t in some {
            let pcm = try PCM.decode(store.file(for: t)!), a = Int(Double(pcm.frames) * 0.35), n = Int(mixRate * 24)
            guard a + n + Int(mixRate) < pcm.frames else { continue }
            let src = Hits.envelope(pcm.left, a, n), hits = Hits.attacks(src)
            let m = Mixer(); m.load(pcm, deck: 0, trim: 1); m.set(0, DJ_FADER, 1); m.set(0, DJ_TEMPO, Float(tempo)); m.seek(0, seconds: Double(a) / mixRate); m.play(0, true)
            let x = m.renderOffline(seconds: Double(n) / mixRate / tempo)[0]
            // Ограничитель держит звук 64 отсчёта: это ровно один шаг огибающей.
            let out = x.withUnsafeBufferPointer { Hits.envelope($0, 64, x.count) }
            for h in hits where h > 30 && h < src.count - 60 {
                let want = Double(h) / tempo
                var best = (-1.0, 0)
                for d in -22...22 {
                    let at = Int(want.rounded()) + d - 8
                    guard at >= 0, at + 30 < out.count else { continue }
                    var xy: Float = 0, xx: Float = 1e-9, yy: Float = 1e-9
                    for q in 0..<30 { let u = src[h - 8 + q], v = out[at + q]; xy += u * v; xx += u * u; yy += v * v }
                    let s = Double(xy / (xx * yy).squareRoot())
                    if s > best.0 { best = (s, d) }
                }
                if best.0 > 0 { all.append((best.0, (Double(Int(want.rounded()) + best.1) - want) * 64 / mixRate * 1000)) }
            }
        }
        let s = all.map(\.sim).sorted(), o = all.map(\.off), mean = o.reduce(0, +) / Double(max(1, o.count))
        let sd = (o.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(1, o.count))).squareRoot()
        print(String(format: "ТЕМП ×%.2f: ударов %d: целость %.3f, худшие 10%% %.3f, испорчено (<0.93) %.1f%%, сдвиг %.1f мс ± %.1f, дальше 9 мс %.1f%%", tempo, s.count, s.reduce(0, +) / Double(max(1, s.count)), s[s.count / 10],
                     Double(s.count { $0 < 0.93 }) / Double(max(1, s.count)) * 100, mean, sd, Double(o.count { abs($0) > 9 }) / Double(max(1, o.count)) * 100))
    }
}
