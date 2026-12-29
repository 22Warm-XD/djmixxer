import Foundation
import MixCore
import Testing
@testable import DJKit

/// Разобрать один переход по ударам: что слышно от каждого трека. LOOK=/библиотека PAIR="название > название" AT=секунда [STYLE=voice] [WAV=/куда]
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOK"] != nil)) func lookAtMix() async throws {
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["LOOK"]!)), list = store.load("files", as: [Track].self) ?? []
    let names = e["PAIR"]!.components(separatedBy: " > "), at = Double(e["AT"] ?? "60")!
    func get(_ s: String) async throws -> (Prepared, PCM, VoiceTrack?) {
        var x = try await store.prepare(list.first { $0.title.hasPrefix(s) }!, account: nil); let v = savedVoice(store, x.0.track, frames: x.1.frames)
        x.0.stem = v != nil; return (x.0, x.1, v)
    }
    let a = try await get(names[0]), b = try await get(names[1])
    let plans = Planner.plans(from: a.0.mix, deck: 0, position: at, rate: 1, to: b.0.mix, style: e["STYLE"].flatMap(MixStyle.init(rawValue:)))
    for p in plans { print("ПЛАН", p.moment, p.style, p.beatMatched, String(format: "выход %.1f вход %.1f слова %.1f главный %.1f длина %.1f темп %.3f оценка %.2f", p.exit, p.entry, p.enters, p.arrive, p.length, p.tempo, p.score), p.reasons) }
    let p = plans[0]
    for l in p.lanes { print("  ", l.toDeck ? "новый" : "старый", l.param.rawValue, l.points.map { String(format: "%.1f:%.2f", $0.0, $0.1) }.joined(separator: " ")) }
    let beat = p.beat, lead = 8 * beat, all = lead + p.length + 8 * beat
    func render(_ k: Int?) async throws -> [Float] {
        let x = try await get(names[0]), y = try await get(names[1]), m = Mixer()
        m.load(x.1, deck: 0, trim: k == 1 ? 0 : x.0.analysis.trim); m.load(y.1, deck: 1, trim: k == 0 ? 0 : y.0.analysis.trim)
        if let v = x.2 { m.voice(0, v) }; if let v = y.2 { m.voice(1, v) }
        m.seek(0, seconds: max(0, p.exit - lead)); m.play(0, true); m.arm(p)
        return m.renderOffline(seconds: all)[0]
    }
    let one = try await render(0), two = try await render(1), n = Int(beat * mixRate)
    func db(_ x: Double) -> String { String(format: "%6.1f", 10 * log10(x + 1e-9)) }
    func parts(_ v: [Float], _ q: Int) -> String {
        var f1: Float = 0, f2: Float = 0, s = 0.0, l = 0.0; let k = 1 - exp(-2 * .pi * 150 / Float(mixRate))
        for j in max(0, (q - 1) * n)..<min(v.count, (q + 1) * n) { f1 += k * (v[j] - f1); f2 += k * (f1 - f2); if j >= q * n { s += Double(v[j] * v[j]); l += Double(f2 * f2) } }
        return db(s / Double(n)) + " бас" + db(l / Double(n))
    }
    for q in 0..<(one.count / n) { print("УДАР", String(format: "%5.1f", Double(q) * beat - lead), "| старый", parts(one, q), "| новый", parts(two, q)) }
}
