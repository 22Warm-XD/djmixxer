import Foundation
import MixCore
import Testing
@testable import DJKit

/// Чем переход оставляет вторую песню: после него все ручки должны стоять как обычно. LEFT=папка песен.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LEFT"] != nil)) func auditLeft() async throws {
    var widest = 0, longest = 0, mixed = 0
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["LEFT"]!)), list = store.load("files", as: [Track].self) ?? []
    var all: [(id: String, name: String, m: MixTrack)] = []
    for t in list {
        guard var p = try? await store.prepare(t, account: nil).0 else { print("нет", t.title); continue }
        p.stem = true; all.append((t.id, t.title, p.mix))
        if let l = p.lyrics, l.synced { doors[t.id] = [nil] + stride(from: 0, to: l.lines.count, by: 3).map { p.analysis.door(line: l.lines[$0].time) } }
    }
    let usual: [UInt32: Float] = [DJ_FADER.rawValue: 1, DJ_LOW.rawValue: 1, DJ_MID.rawValue: 1, DJ_HIGH.rawValue: 1, DJ_FILTER.rawValue: 0, DJ_ECHO.rawValue: 0, DJ_VOICE.rawValue: 1, DJ_BEAT.rawValue: 1, DJ_VINYL.rawValue: 1]
    var seen = 0, bad: [String: Int] = [:], shown = 0
    for a in all { for b in all where a.id != b.id {
        for style in [nil] + MixStyle.allCases.map({ Optional($0) }) { for part in [0.15, 0.4, 0.65] { for door in doors[b.id] ?? [nil] {
            let at: Double = a.m.analysis.duration * part
            var some: [TransitionPlan] = Planner.plans(from: a.m, deck: 0, position: at, rate: 1, to: b.m, style: style, door: door)
            some.append(Planner.quick(from: a.m, deck: 0, position: at, rate: 1, to: b.m, door: door))
            for p in some {
                seen += 1; let stop: Double = p.coreTransition().fromStop
                widest = max(widest, p.lanes.count + (p.lanes.contains { $0.toDeck && $0.param == DJ_TEMPO } ? 0 : 1)); longest = max(longest, p.lanes.reduce(1) { $0 + $1.points.count })
                if p.lanes.contains(where: { l in zip(l.points, l.points.dropFirst()).contains { $0.0 > $1.0 } }) { mixed += 1 }
                for l in p.lanes where l.toDeck {
                    guard let want = usual[l.param.rawValue], let end = l.points.last else { continue }
                    var v = l.points[0].1
                    for (x, y) in zip(l.points, l.points.dropFirst()) where stop > x.0 {
                        let k: Float = stop >= y.0 ? 1 : Float((stop - x.0) / (y.0 - x.0))
                        v = x.1 + (y.1 - x.1) * k
                    }
                    guard abs(v - want) > 0.02 else { continue }
                    bad["\(p.style) ручка \(l.param.rawValue)", default: 0] += 1
                    if shown < 12 { shown += 1; print("ОСТАЛОСЬ \(p.style) ручка \(l.param.rawValue) = \(v) вместо \(want), конец перехода \(Float(stop)), дошла бы в \(Float(end.0)) |", a.name, "→", b.name) }
                }
                if p.lanes.count > 15 || p.lanes.reduce(0, { $0 + $1.points.count }) > 127 { bad["\(p.style) не влезло", default: 0] += 1 }
            }
        } } }
    } }
    print("ИТОГ переходов", seen, "оставили не так:", bad.sorted { $0.value > $1.value }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))
    print("ИТОГ самое большее ручек \(widest) из \(DJ_MAX_LANES), точек \(longest) из \(DJ_MAX_POINTS), точек не по порядку у \(mixed)")
}
nonisolated(unsafe) private var doors: [String: [Door?]] = [:]
