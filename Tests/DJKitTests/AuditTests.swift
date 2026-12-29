import MixCore
import Foundation
import Testing
@testable import DJKit

/// Проверка алгоритма на настоящих песнях без декодирования звука: берём готовые разборы. REALROOT=/библиотека
struct Lib {
    var tracks: [Track], mixes: [MixTrack], lyrics: [Lyrics?]
    static func load() -> Lib? {
        guard let r = ProcessInfo.processInfo.environment["REALROOT"] else { return nil }
        let root = URL(filePath: r), store = Store(root: root)
        var out = Lib(tracks: [], mixes: [], lyrics: [])
        for t in store.load("files", as: [Track].self) ?? [] {
            guard let a = store.analysis(t) else { continue }
            let l = (try? Data(contentsOf: root.appending(path: "info/\(t.id).lyrics.json"))).flatMap { try? JSONDecoder().decode(Lyrics.self, from: $0) }
            let text = l?.lines.isEmpty == true ? nil : l
            out.tracks.append(t); out.lyrics.append(text)
            let ear = store.ear(t)
            var p = Prepared(track: t, file: root, analysis: a.tuned(ear, text), lyrics: text, ear: ear)
            if ProcessInfo.processInfo.environment["NOSTEM"] == nil { p.map = store.voiceMap(t); p.stem = p.map != nil }
            out.mixes.append(p.mix)
        }
        return out
    }
}

/// Сколько тактов оба голоса реально слышны вместе.
func clashBars(_ p: TransitionPlan, _ a: MixTrack, _ b: MixTrack, melody: Bool = false) -> Double {
    func lane(_ to: Bool, _ q: Param, _ t: Double) -> Double { Double(p.lanes.first { $0.toDeck == to && $0.param == q }?.value(at: t) ?? 1) }
    var pa = p.exit, sum = 0.0
    let dt = 0.05
    var t = 0.0
    while t < p.length {
        let ta = Double(p.lanes.first { !$0.toDeck && $0.param == DJ_TEMPO }?.value(at: t) ?? 1)
        pa += dt * ta
        if t >= p.entryDelay {
            let pb = p.entry + (t - p.entryDelay) * p.tempo
            let ha = lane(false, DJ_FADER, t) * lane(false, DJ_MID, t) * (melody ? 1 : lane(false, DJ_VOICE, t)), hb = lane(true, DJ_FADER, t) * lane(true, DJ_MID, t) * (melody ? lane(true, DJ_BEAT, t) : 1)
            if melody || (a.vocals.contains(where: { $0.contains(pa) }) && b.vocals.contains(where: { $0.contains(pb) })), min(ha, hb) > (melody ? 0.12 : 0.25) { sum += dt }
        }
        t += dt
    }
    return sum / (p.beat * 4)
}

/// Сколько секунд слышны оба трека (или старый уже уходит в фильтр и эхо), и с какого места слышно новый.
func heard(_ p: TransitionPlan) -> (both: Double, from: Double) {
    func loud(_ to: Bool, _ t: Double) -> Double {
        func v(_ q: Param, _ d: Double = 1) -> Double { Double(p.lanes.first { $0.toDeck == to && $0.param == q }?.value(at: t) ?? Float(d)) }
        if to, t < p.entryDelay { return 0 }
        let tone = max(v(DJ_LOW), v(DJ_MID), v(DJ_HIGH) * 0.4)
        return v(DJ_FADER) * tone
    }
    var both = 0.0, from = -1.0, t = 0.0
    while t < p.length {
        let a = loud(false, t), b = loud(true, t)
        if b > 0.1, from < 0 { from = p.entry + (t - p.entryDelay) * p.tempo }
        let leaving = p.lanes.contains { !$0.toDeck && ($0.param == DJ_FILTER || $0.param == DJ_ECHO) && $0.value(at: t) > 0.03 }
        if (a > 0.1 && b > 0.1) || (!p.beatMatched && (leaving || b > 0.1 || p.drums != nil)) { both += 0.02 }
        t += 0.02
    }
    return (both, from < 0 ? p.arrive : from)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func auditPairs() throws {
    let lib = Lib.load()!
    var rows: [String] = ["from\tto\tmoment\tstyle\tmatched\tstretchA\tstretchB\tkeyfit\tclash\tleave\tarrive\tenBefore\tenAfter\tscore\tbeats\thot\tmelody\trest\theard\topen\ttempo\tsour\twhy"]
    for i in lib.mixes.indices { for j in lib.mixes.indices where i != j {
        let a = lib.mixes[i], b = lib.mixes[j]
        for p in Planner.plans(from: a, deck: 0, position: a.analysis.duration * 0.25, rate: 1, to: b) {
            let ta = Double(p.lanes.first { !$0.toDeck && $0.param == DJ_TEMPO }?.value(at: p.drop) ?? 1)
            let hot = b.analysis.sections.contains { $0.kind.hot && abs($0.start - p.arrive) < 1.5 }
            rows.append([lib.tracks[i].title, lib.tracks[j].title, p.moment.rawValue, p.style.rawValue, p.beatMatched ? "1" : "0",
                         String(format: "%.4f", abs(ta - 1)), String(format: "%.4f", abs(p.tempo - 1)), String(format: "%.2f", Planner.harmony(a.analysis, b.analysis)),
                         String(format: "%.2f", clashBars(p, a, b)), String(format: "%.1f", p.leave), String(format: "%.1f", p.arrive),
                         String(format: "%.2f", a.energy(at: p.leave - a.analysis.main.bar * 4)), String(format: "%.2f", b.energy(at: p.arrive + 0.3)),
                         String(format: "%.2f", p.score), String(format: "%.0f", (p.length - p.entryDelay) / p.beat), hot ? "1" : "0", String(format: "%.2f", clashBars(p, a, b, melody: true)), String(format: "%.0f", b.analysis.duration - p.arrive), String(format: "%.2f", heard(p).both), String(format: "%.2f", heard(p).from), String(format: "%.3f", p.tempo), p.style == .voice && p.beatMatched ? String(format: "%.2f", Planner.sourVoice(a, b)) : "0", p.reasons.joined(separator: ", ")].joined(separator: "\t"))
        }
    } }
    try rows.joined(separator: "\n").write(toFile: ProcessInfo.processInfo.environment["REALROOT"]! + "/pairs\(ProcessInfo.processInfo.environment["TAG"] ?? "").tsv", atomically: true, encoding: .utf8)
}

/// Автопилот как в программе: сменить можно через 35 секунд, момент «после припева». Сколько секунд живёт каждая песня.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func auditDwell() throws {
    let lib = Lib.load()!
    var rng = SystemRandomNumberGenerator()
    _ = rng.next()
    var rows = ["track\tarrive\tleave\tdwell\thotHeard\tstyle"]
    for start in lib.mixes.indices {
        var recent: [MixStyle] = [], at = 20.0
        for step in 0..<8 {
            let i = (start + step * 5) % lib.mixes.count, j = (start + (step + 1) * 5) % lib.mixes.count
            let a = lib.mixes[i], b = lib.mixes[j]
            let plans = Planner.plans(from: a, deck: 0, position: min(at + 35, a.analysis.duration - 12), rate: 1, to: b, recent: recent, since: at)
            let p = plans.first { $0.moment == .afterChorus } ?? plans.last!
            let hot = a.analysis.sections.filter { $0.kind.hot }.reduce(0.0) { $0 + max(0, min(p.leave, $1.end) - max(at, $1.start)) }
            rows.append("\(lib.tracks[i].title)\t\(Int(at))\t\(Int(p.leave))\t\(Int(p.leave - at))\t\(Int(hot))\t\(p.style.rawValue)")
            recent.append(p.style); at = p.arrive
        }
    }
    try rows.joined(separator: "\n").write(toFile: ProcessInfo.processInfo.environment["REALROOT"]! + "/dwell\(ProcessInfo.processInfo.environment["TAG"] ?? "").tsv", atomically: true, encoding: .utf8)
}

/// Порядок песен: как лежат, как расставил бы поиск, и сколько стыков сводится бит в бит.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func auditOrder() throws {
    let lib = Lib.load()!
    let items = lib.tracks.indices.map { SetItem(track: lib.tracks[$0], analysis: lib.mixes[$0].analysis, known: 0.5) }
    func sum(_ l: [SetItem]) -> (good: Int, bad: Int, stretch: Double, jump: Double, artist: Int, keys: Int) {
        var out = (good: 0, bad: 0, stretch: 0.0, jump: 0.0, artist: 0, keys: 0)
        for (a, b) in zip(l, l.dropFirst()) {
            let s = SetPlanner.step(a, b)
            if s.good { out.good += 1; out.stretch += s.stretch ?? 0; if s.harmony >= 0.9 { out.keys += 1 } }
            if s.stretch == nil { out.bad += 1 }
            out.jump = max(out.jump, abs(a.profile.level - b.profile.level))
            if a.lead == b.lead { out.artist += 1 }
        }
        out.stretch /= Double(max(1, out.good))
        return out
    }
    func show(_ name: String, _ r: (good: Int, bad: Int, stretch: Double, jump: Double, artist: Int, keys: Int)) {
        print("порядок", name, "| хороших стыков \(r.good) из \(items.count - 1), рваных \(r.bad), дружных тональностей \(r.keys), тот же артист подряд \(r.artist)", String(format: "| растяжение %.1f%%, самый большой скачок энергии %.2f", r.stretch * 100, r.jump))
    }
    for i in items.sorted(by: { $0.profile.level < $1.profile.level }) { print("паспорт", i.track.title, String(format: "%.0f→%.0f бочка %.2f энергия %.2f", i.analysis.bpm, i.profile.felt, i.profile.pulse, i.profile.level)) }
    show("как лежат", sum(items))
    var g = 0.0, b = 0.0, n = 300.0
    for _ in 0..<300 { let r = sum(items.shuffled()); g += Double(r.good); b += Double(r.bad) }
    print("порядок случайный, среднее из 300", String(format: "| хороших %.1f, рваных %.1f", g / n, b / n)); n = 0
    let t = Date.now
    let best = SetPlanner.order(items)
    print("порядок посчитан за", String(format: "%.2f с", Date.now.timeIntervalSince(t)))
    show("умный", sum(best))
    for (k, i) in best.enumerated() { print("  \(k + 1).", i.track.artist.prefix(16), "—", i.track.title, String(format: "%.0f уд/мин %@ энергия %.2f", i.analysis.bpm, i.analysis.key, i.profile.level), k > 0 ? { let s = SetPlanner.step(best[k - 1], i); return s.stretch.map { String(format: "растяжение %.1f%%", $0 * 100) } ?? "РЕЗКО" }() : "") }
    var calm = 0, longest = 0
    for i in best { calm = i.profile.level < 0.5 ? calm + 1 : 0; longest = max(longest, calm) }
    print("порядок: спокойных подряд не больше", longest, String(format: "последние три по энергии %@", best.suffix(3).map { String(format: "%.2f", $0.profile.level) }.joined(separator: " ")))
    for (x, y) in [("World Hold On", "Бонсай"), ("На Титанике", "Тело - убийца"), ("tipa", "Fever"), ("Универ", "Блеск шик")] {
        let a = items.first { $0.track.title == x }!, z = items.first { $0.track.title == y }!
        print("мост", x, Int(a.analysis.bpm), "→", SetPlanner.bridge(from: a, to: z, using: items).map { "\($0.track.title) \(Int($0.analysis.bpm))" }, "→", y, Int(z.analysis.bpm))
    }
}

/// Человек нажал на строчку: песня должна вступить именно с неё, каким бы приёмом ни сводили.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func auditDoors() throws {
    let lib = Lib.load()!
    var styles: [String: Int] = [:], wrong = 0, all = 0, short = 0, slow = 0.0
    for i in lib.mixes.indices { for hop in [1, 4, 9] {
        let j = (i + hop) % lib.mixes.count, a = lib.mixes[i], b = lib.mixes[j]
        guard let l = lib.lyrics[j], l.synced else { continue }
        let lines = l.lines.filter { !$0.text.isEmpty && $0.time < b.analysis.lastDoor }
        for k in stride(from: 0, to: lines.count, by: max(1, lines.count / 6)) {
            let d = b.analysis.door(line: lines[k].time), t = Date.now
            for p in Planner.plans(from: a, deck: 0, position: a.analysis.duration * 0.25, rate: 1, to: b, door: d) {
                all += 1; styles[p.style.rawValue + (p.beatMatched ? "" : "*"), default: 0] += 1
                if abs(p.enters - d.sing) > b.analysis.grid(at: d.sing).bar * 0.65 { wrong += 1; print("не туда", lib.tracks[j].title, p.style, p.enters, d.sing, p.reasons) }
                if heard(p).both < 7 { short += 1; print("коротко", p.style, p.beatMatched, String(format: "%.1f", heard(p).both), "вход", Int(p.enters), p.reasons) }
            }
            slow = max(slow, Date.now.timeIntervalSince(t))
        }
    } }
    print("строчки: планов \(all), мимо \(wrong), короче 7 с \(short), дольше всего считали \(Int(slow * 1000)) мс,", styles.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" })
    #expect(wrong == 0)
}
