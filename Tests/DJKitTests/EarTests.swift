import AVFoundation
import Foundation
import MixCore
import Testing
@testable import DJKit

/// Слушаем сам звук переходов: нет ли провала громкости, дыры в басе и двойного баса. EAR=/библиотека, EARPLACE=0.25 это место песни, где просим смену
@Test(.enabled(if: ProcessInfo.processInfo.environment["EAR"] != nil), arguments: 0..<4) func hearTransitions(_ part: Int) async throws {
    let store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["EAR"]!))
    let list = (store.load("files", as: [Track].self) ?? []).filter { store.file(for: $0) != nil }.prefix(22)
    var out: [String] = []
    let place = Double(ProcessInfo.processInfo.environment["EARPLACE"] ?? "") ?? 0.25
    for i in list.indices where i % 4 == part { for hop in [1, 5, 9] {
        var a = try await store.prepare(list[i], account: nil), b = try await store.prepare(list[(i + hop) % list.count], account: nil)
        let na = a.1.frames, nb = b.1.frames, va = savedVoice(store, a.0.track, frames: na), vb = savedVoice(store, b.0.track, frames: nb)
        a.0.stem = va != nil; b.0.stem = vb != nil
        let p = Planner.plans(from: a.0.mix, deck: 0, position: a.0.analysis.duration * place, rate: 1, to: b.0.mix)[0]
        let m = Mixer()
        m.load(a.1, deck: 0, trim: a.0.analysis.trim); m.load(b.1, deck: 1, trim: b.0.analysis.trim)
        if let va { m.voice(0, va) }; if let vb { m.voice(1, vb) }
        let beat = p.beat, lead = 8 * beat, tail = 16 * beat
        m.seek(0, seconds: max(0, p.exit - lead)); m.play(0, true); m.arm(p)
        let x = m.renderOffline(seconds: lead + p.length + tail)[0]
        // Громкость каждой доли: вся и отдельно бас ниже 150 Гц.
        let n = Int(beat * mixRate), count = x.count / n
        var all = [Double](), low = [Double](), f1: Float = 0, f2: Float = 0
        let k = 1 - exp(-2 * .pi * 150 / Float(mixRate))
        for q in 0..<count {
            var s = 0.0, l = 0.0
            for j in (q * n)..<((q + 1) * n) { f1 += k * (x[j] - f1); f2 += k * (f1 - f2); s += Double(x[j] * x[j]); l += Double(f2 * f2) }
            all.append(10 * log10(s / Double(n) + 1e-9)); low.append(10 * log10(l / Double(n) + 1e-9))
        }
        func mid(_ v: ArraySlice<Double>) -> Double { let s = v.sorted(); return s.isEmpty ? -60 : s[s.count / 2] }
        let zone = 8..<min(count, Int((lead + p.drop) / beat) + 8), end = Int((lead + p.drop) / beat)
        let ra = mid(all[0..<8]), rb = mid(all[min(count - 1, end + 4)..<count]), la = mid(low[0..<8]), lb = mid(low[min(count - 1, end + 4)..<count])
        func run(_ v: [Double], _ level: Double) -> Int { var best = 0, now = 0; for q in zone { now = v[q] < level ? now + 1 : 0; best = max(best, now) }; return best }
        let peak = (zone.map { all[$0] }.max() ?? 0) - max(ra, rb), boom = (zone.map { low[$0] }.max() ?? 0) - max(la, lb)
        if p.style == .voice, ProcessInfo.processInfo.environment["BALANCE"] != nil {
            // Насколько голос слышен поверх чужого бита: каждый трек отдельно, второй заглушён.
            var part: [[Float]] = []
            for k in 0..<2 {
                let q = Mixer(), x = try await store.prepare(list[i], account: nil).1, y = try await store.prepare(list[(i + hop) % list.count], account: nil).1
                q.load(x, deck: 0, trim: k == 0 ? a.0.analysis.trim : 0); q.load(y, deck: 1, trim: k == 1 ? b.0.analysis.trim : 0)
                if let v = savedVoice(store, a.0.track, frames: na) { q.voice(0, v) }; if let v = savedVoice(store, b.0.track, frames: nb) { q.voice(1, v) }
                q.seek(0, seconds: max(0, p.exit - lead)); q.play(0, true); q.arm(p)
                part.append(q.renderOffline(seconds: lead + p.length + tail)[0])
            }
            func level(_ v: [Float], _ s: Double, _ e: Double) -> Double { let z = v[Int(max(0, s) * mixRate)..<min(v.count, Int(e * mixRate))]; return 10 * log10(z.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, z.count)) + 1e-9) }
            let e = lead + p.drop, s = e - heard(p).both + 0.3
            print(String(format: "ГОЛОС %@ → %@: %@ %.1f с, голос %.1f дБ, бит под ним %.1f, до перехода %.1f, после %.1f, тянем %.2f", a.0.track.title, b.0.track.title, p.beatMatched ? "на бит" : "один", heard(p).both, level(part[1], p.beatMatched ? s : e - 3, e), level(part[0], p.beatMatched ? s : e - 3, e), level(x, 0, lead), level(x, e + 0.5, e + 8 * beat), p.tempo))
        }
        if boom > 3 {
            // Тот же переход, но первый трек заглушён: если бас такой же, это удар самого нового трека, а не два баса сразу.
            let q = zone.max { low[$0] < low[$1] }!, solo = Mixer()
            solo.load(try await store.prepare(list[i], account: nil).1, deck: 0, trim: 0); solo.load(try await store.prepare(list[(i + hop) % list.count], account: nil).1, deck: 1, trim: b.0.analysis.trim)
            solo.seek(0, seconds: max(0, p.exit - lead)); solo.play(0, true); solo.arm(p)
            let y = solo.renderOffline(seconds: lead + p.length + tail)[0]; var g1: Float = 0, g2: Float = 0, l = 0.0
            for j in 0..<((q + 1) * n) { g1 += k * (y[j] - g1); g2 += k * (g1 - g2); if j >= q * n { l += Double(g2 * g2) } }
            print("БАС", a.0.track.title, "→", b.0.track.title, String(format: "доля %d от вступления: вместе %.1f дБ, новый один %.1f дБ", q - end, low[q], 10 * log10(l / Double(n) + 1e-9)))
        }
        // Рывок: насколько четыре удара громче предыдущих четырёх. Так слышно, что трек «подрубился».
        let slide = zone.filter { $0 + 4 <= count }.map { q in (all[q..<(q + 4)].reduce(0, +) - all[(q - 4)..<q].reduce(0, +)) / 4 }
        let calm = zone.filter { $0 + 4 <= count }.map { q in all[q..<(q + 4)].reduce(0, +) / 4 }.min() ?? 0
        out.append([a.0.track.title, b.0.track.title, p.style.rawValue + (p.style == .voice && !p.beatMatched ? "*" : ""), String(run(all, min(ra, rb) - 5)), String(run(low, min(la, lb) - 9)), String(format: "%.1f", peak), String(format: "%.1f", boom), String(format: "%.1f", rb - ra), String(format: "%.1f", x.map(abs).max() ?? 0), String(format: "%.1f", slide.max() ?? 0), String(format: "%.1f", min(ra, rb) - calm)].joined(separator: "\t"))
    } }
    try out.joined(separator: "\n").write(toFile: ProcessInfo.processInfo.environment["EAR"]! + "/ear-\(place)-\(part).tsv", atomically: true, encoding: .utf8)
}
