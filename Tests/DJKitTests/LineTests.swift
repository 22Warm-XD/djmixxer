import Foundation
import MixCore
import Testing
@testable import DJKit

/// Старый певец отдал главную роль. Дальше ни одного нового слова от него быть слышно не должно. EXTRA=папка песен, BARE=1 без отделённого голоса.
@Test(.enabled(if: ProcessInfo.processInfo.environment["EXTRA"] != nil)) func auditExtraLine() async throws {
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["EXTRA"]!)), list = store.load("files", as: [Track].self) ?? []
    var all: [(id: String, name: String, m: MixTrack, doors: [Door?])] = []
    for t in list {
        guard var p = try? await store.prepare(t, account: nil).0 else { continue }
        p.stem = e["BARE"] == nil
        var doors: [Door?] = [nil]
        if let l = p.lyrics, l.synced { for i in stride(from: 0, to: l.lines.count, by: 6) { doors.append(p.analysis.door(line: l.lines[i].time)) } }
        all.append((t.id, t.title, p.mix, doors))
    }
    var seen: [String: Int] = [:], bad: [String: Int] = [:], worst: [(Double, String)] = [], pre: [String: Int] = [:], early: [(Double, String)] = []
    for a in all { for b in all where a.id != b.id { for part in [0.15, 0.4, 0.65] { for door in b.doors {
        let at: Double = a.m.analysis.duration * part
        guard let p = Planner.plans(from: a.m, deck: 0, position: at, rate: 1, to: b.m, door: door).first else { continue }
        let kind = "\(p.style)" + (p.beatMatched ? "" : "*"); seen[kind, default: 0] += 1
        // Громкость старого голоса и темп старого по ходу перехода.
        func level(_ t: Double) -> Double {
            var g = 1.0
            for q in [DJ_FADER, DJ_MID, DJ_VOICE] { if let l = p.lanes.first(where: { !$0.toDeck && $0.param == q }) { g *= Double(l.value(at: t)) } }
            return g
        }
        let pace = p.lanes.first { !$0.toDeck && $0.param == DJ_TEMPO }
        // Начатую строчку старый допевает, это не лишнее.
        let done = p.leave + (a.m.closing(at: p.leave, within: 4) ?? 0)
        var pos = p.exit, t = 0.0, sung = 0.0, first = 0.0; let step = 0.02
        while t < p.length {
            // Слово началось уже после передачи роли и слышно громче четверти: это лишняя строчка.
            if p.hits.isEmpty, pos > done + 0.1, level(t) > 0.25, a.m.words.contains(where: { $0.lowerBound > done + 0.05 && $0.contains(pos) }) { if sung == 0 { first = t }; sung += step }
            pos += step * Double(pace?.value(at: t) ?? 1); t += step
        }
        // Новый до своей строчки: целое слово, которое кончилось раньше неё и слышно громче четверти, лишнее.
        func fresh(_ t: Double) -> Double {
            var g = 1.0
            for q in [DJ_FADER, DJ_MID, DJ_VOICE] { if let l = p.lanes.first(where: { $0.toDeck && $0.param == q }) { g *= Double(l.value(at: t)) } }
            return g
        }
        var ahead = 0.0; t = p.entryDelay; pos = p.entry
        let mine = door?.sing ?? p.enters
        while pos < mine - 0.15, t < p.length + 30 {
            if fresh(t) > 0.25, b.m.words.contains(where: { $0.contains(pos) && $0.upperBound < mine - 0.3 }) { ahead += step }
            pos += step * p.tempo; t += step
        }
        if ahead > 0.15 { pre[kind, default: 0] += 1; early.append((ahead, String(format: "%.1f с чужой строчки нового, %@, %@ → %@, место %.0f, дверь %@", ahead, kind, a.name, b.name, at, door == nil ? "сама" : String(format: "%.0f", door!.sing)))) }
        if sung > 0.15 { bad[kind, default: 0] += 1; worst.append((sung, String(format: "%.1f с лишних слов, %@, %@ → %@, место %.0f, началось через %.1f с, главный сменился на %.1f, конец %.1f", sung, kind, a.name, b.name, at, first, p.drop, p.length))) }
    } } } }
    let n = seen.values.reduce(0, +), m = bad.values.reduce(0, +)
    print("ЛИШНЕЕ \(m) из \(n):", seen.sorted { $0.value > $1.value }.map { "\($0.key) \(bad[$0.key] ?? 0)/\($0.value)" }.joined(separator: ", "))
    for w in worst.sorted(by: { $0.0 > $1.0 }).prefix(3) { print("  ", w.1) }
    print("РАНЬШЕ \(pre.values.reduce(0, +)) из \(n):", pre.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    for w in early.sorted(by: { $0.0 > $1.0 }).prefix(e["ALL"] == nil ? 3 : 200) { print("  ", w.1) }
}
