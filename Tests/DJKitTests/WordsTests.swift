import Foundation
import MixCore
import Testing
@testable import DJKit

/// Слова по отделённому голосу: звучит без паузы дольше десятой доли секунды.
func realWords(_ m: VoiceMap) -> [ClosedRange<Double>] {
    var out: [ClosedRange<Double>] = [], from: Int?
    for i in 0...m.level.count {
        let v = i < m.level.count ? Int(m.level[i]) : 0
        if from == nil, v >= 255 - 4 * 17 { from = i }
        if let f = from, v < 255 - 4 * 22 {
            let a = Double(f) / VoiceMap.rate, b = Double(i) / VoiceMap.rate
            if let l = out.last, a - l.upperBound < 0.08 { out[out.count - 1] = l.lowerBound...b } else { out.append(a...b) }
            from = nil
        }
    }
    return out.filter { $0.upperBound - $0.lowerBound > 0.12 }
}

/// Место старой песни, где её голос перестаёт быть слышен, и насколько резко.
func voiceGone(_ p: TransitionPlan) -> (at: Double, fast: Bool, echo: Bool) {
    // В повторах слово звучит целиком, а своя песня кончается перед первым из них.
    if !p.hits.isEmpty { return (p.exit + p.lanes.first { !$0.toDeck && $0.param == DJ_BEAT }!.points[0].0, true, false) }
    func v(_ q: Param, _ t: Double, _ d: Float = 1) -> Double { Double(p.lanes.first { !$0.toDeck && $0.param == q }?.value(at: t) ?? d) }
    func gain(_ t: Double) -> Double { v(DJ_FADER, t) * v(DJ_VOICE, t) * v(DJ_MID, t) * v(DJ_VINYL, t) * (v(DJ_FILTER, t, 0) > 0.55 ? 0.3 : 1) }
    var at = p.exit, gone = p.exit, last = 0.0, t = 0.0, loud = 0.0
    while t < p.length { if gain(t) > 0.35 { last = t; gone = at }; at += 0.01 * v(DJ_TEMPO, t); t += 0.01 }
    t = last; while t > last - 0.4, t > 0 { loud = max(loud, gain(t)); t -= 0.01 }
    return (gone, loud > 0.75, v(DJ_ECHO, last, 0) > 0.3)
}

/// Как часто старый певец обрывается на полуслове. Правду знает отделённый голос. REALROOT=/библиотека
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func auditWords() throws {
    let lib = Lib.load()!, store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["REALROOT"]!))
    let maps = lib.tracks.map { store.voiceMap($0) }, words = maps.map { $0.map(realWords) ?? [] }
    var sum: [String: [Int]] = [:], bad: [String] = []
    for i in lib.mixes.indices { for hop in [1, 3, 5, 7, 9, 12, 16] { for place in [0.2, 0.35, 0.5] {
        let j = (i + hop) % lib.mixes.count, a = lib.mixes[i], b = lib.mixes[j]
        guard maps[i] != nil else { continue }
        for p in Planner.plans(from: a, deck: 0, position: a.analysis.duration * place, rate: 1, to: b) {
            let g = voiceGone(p), cut = words[i].contains { $0.lowerBound < g.at - 0.1 && $0.upperBound > g.at + 0.18 }
            let line = maps[i]!.lines.contains { $0.lowerBound < g.at - 0.3 && $0.upperBound > g.at + 0.6 }
            for k in [p.moment.rawValue, p.style.rawValue + (p.style == .voice && !p.beatMatched ? "*" : ""), "ВСЕ"] {
                var r = sum[k] ?? [0, 0, 0, 0]; r[0] += 1; r[1] += cut ? 1 : 0; r[2] += cut && g.fast && !g.echo ? 1 : 0; r[3] += line ? 1 : 0; sum[k] = r
            }
            if cut { bad.append("\(lib.tracks[i].title) → \(lib.tracks[j].title) \(p.moment) \(p.style) " + String(format: "голос пропал на %.1f, остаток %.1f с, оценка %.2f", g.at, (words[i].first { $0.contains(g.at) }?.upperBound ?? g.at) - g.at, p.score)) }
        }
    } } }
    for (k, r) in sum.sorted(by: { $0.value[0] > $1.value[0] }) { print("СЛОВА", k.padding(toLength: 12, withPad: " ", startingAt: 0), "переходов \(r[0]), на полуслове \(r[1] * 100 / r[0])%, из них резко \(r[2] * 100 / r[0])%, посреди строчки \(r[3] * 100 / r[0])%") }
    for l in bad.shuffled().prefix(12) { print("  плохо", l) }
}

/// Человек нажал на строчку уходящего трека: допета ли она, и сколько следующей успевает прозвучать. REALROOT=/библиотека
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func auditLines() throws {
    let lib = Lib.load()!, store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["REALROOT"]!))
    var all = 0, none = 0, early = 0, cut = 0, extra: [Double] = [], bad: [String] = [], late: [MixStyle: [Double]] = [:]
    for i in lib.mixes.indices { for hop in [2, 5] {
        let a = lib.mixes[i], b = lib.mixes[(i + hop) % lib.mixes.count]
        guard let map = store.voiceMap(lib.tracks[i]), let l = store.load("info/\(lib.tracks[i].id).lyrics", as: Lyrics.self), l.synced else { continue }
        let words = realWords(map), lines = l.lines.indices.dropLast().filter { !l.lines[$0].text.isEmpty && l.lines[$0].text != "♪" && l.lines[$0].time > 25 && l.lines[$0 + 1].time < a.analysis.duration - 30 }
        for k in lines.enumerated().filter({ $0.offset % 3 == 0 }).map(\.element) {
            let pick = Leave(line: l.lines[k].time, next: l.lines[k + 1].time), end = a.end(of: pick)
            all += 1
            guard let p = Planner.plans(from: a, deck: 0, position: max(0, pick.line - 30), rate: 1, to: b, leave: pick).first else { none += 1; continue }
            let g = voiceGone(p), name = "\(lib.tracks[i].title) «\(l.lines[k].text.prefix(24))» \(p.style) " + String(format: "строчка %.1f–%.1f, допета в %.1f, голос пропал в %.1f", pick.line, pick.next, end, g.at)
            late[p.style, default: []].append(g.at - end)
            // Строчку должны допеть: сколько её слов осталось за бортом.
            if words.contains(where: { $0.lowerBound > pick.line - 0.2 && $0.upperBound <= end + 0.05 && $0.upperBound > g.at + 0.25 }) { early += 1; bad.append("НЕ ДОПЕТА " + name) }
            else if words.contains(where: { $0.lowerBound < g.at - 0.1 && $0.upperBound > g.at + 0.18 }) { cut += 1; bad.append("ОБРЫВ " + name) }
            extra.append(words.filter { $0.lowerBound > end }.reduce(0) { $0 + max(0, min($1.upperBound, g.at) - $1.lowerBound) })
        }
    } }
    extra.sort()
    for (k, v) in late { let q = v.sorted(); print("СТРОЧКИ", k, q.count, "голос ушёл относительно конца строчки: раньше всех", String(format: "%.2f, у 10%% %.2f, обычно %.2f, у 90%% %.2f, позже всех %.2f", q[0], q[q.count / 10], q[q.count / 2], q[q.count * 9 / 10], q.last!)) }
    print("СТРОЧКИ нажали \(all), не успеть \(none), не допета \(early), следующая оборвана на слове \(cut), лишнего пения обычно \(String(format: "%.1f", extra[extra.count / 2])) с, у худших 10% \(String(format: "%.1f", extra[extra.count * 9 / 10])) с")
    for l in bad.shuffled().prefix(8) { print("  ", l) }
}

/// Сколько считается один переход: расчёт идёт в основном потоке, и пока он идёт, картинка стоит. REALROOT=/библиотека
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func timePlans() {
    let lib = Lib.load()!, clock = ContinuousClock()
    var t: [Double] = []
    for i in lib.mixes.indices { for hop in [1, 4, 9] {
        let a = lib.mixes[i], b = lib.mixes[(i + hop) % lib.mixes.count]
        let d = clock.measure { _ = Planner.plans(from: a, deck: 0, position: a.analysis.duration * 0.3, rate: 1, to: b) }
        t.append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
    } }
    t.sort()
    print(String(format: "ВРЕМЯ плана: обычно %.0f мс, у худших 10%% %.0f мс, худший %.0f мс", t[t.count / 2], t[t.count * 9 / 10], t.last!))
}
