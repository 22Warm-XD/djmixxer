import Foundation
import MixCore
import Testing
@testable import DJKit

/// Один трек перехода отдельно: второй заглушён. Звук песен читаем один раз и копируем.
struct Pair {
    var a: Prepared, b: Prepared
    let x: PCM, y: PCM, va: VoiceTrack?, vb: VoiceTrack?
    func copy(_ p: PCM) -> PCM { let q = PCM(frames: p.frames); memcpy(q.samples!, p.samples!, p.frames * 2 * 4); return q }
    func copy(_ p: VoiceTrack) -> VoiceTrack { p.copy() }
    func render(_ p: TransitionPlan, only k: Int?, lead: Double, tail: Double) -> [Float] {
        var p = p; if k != nil { p.drums = nil }
        let m = Mixer()
        m.load(copy(x), deck: 0, trim: k == 1 ? 0 : a.analysis.trim); m.load(copy(y), deck: 1, trim: k == 0 ? 0 : b.analysis.trim)
        if let va { m.voice(0, copy(va)) }; if let vb { m.voice(1, copy(vb)) }
        m.seek(0, seconds: max(0, p.exit - lead)); m.play(0, true); m.arm(p)
        return m.renderOffline(seconds: min(lead, p.exit) + p.length + tail)[0]
    }
}

/// Громкость в полосе голоса и ударов по кускам в 0,1 с: примерно так её слышит ухо, глубокий бас не считаем.
func loudness(_ v: [Float]) -> [Double] {
    var l1: Float = 0, l2: Float = 0; let k = 1 - exp(-2 * .pi * 250 / Float(mixRate)), n = Int(mixRate / 10)
    return stride(from: 0, to: v.count - n, by: n).map { s in
        var e = 0.0
        for i in s..<(s + n) { l1 += k * (v[i] - l1); let h = v[i] - l1; l2 += k * (h - l2); let g = h - l2; e += Double(g * g) }
        return e / Double(n)
    }
}

/// Громкость баса (ниже 150 Гц) по кускам в 0,1 с.
func bassline(_ v: [Float]) -> [Double] {
    var l1: Float = 0, l2: Float = 0; let k = 1 - exp(-2 * .pi * 150 / Float(mixRate)), n = Int(mixRate / 10)
    return stride(from: 0, to: v.count - n, by: n).map { s in
        var e = 0.0
        for i in s..<(s + n) { l1 += k * (v[i] - l1); l2 += k * (l1 - l2); e += Double(l2 * l2) }
        return e / Double(n)
    }
}

/// Как новый трек входит со строчки: насколько слышен голос, за сколько секунд до строчки его уже слышно и нет ли удара по ушам. ENTER=/библиотека [PAIR="а > б"] [STYLE=voice] [SHOW=номер строчки]
@Test(.enabled(if: ProcessInfo.processInfo.environment["ENTER"] != nil)) func auditEntries() async throws {
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["ENTER"]!)), list = store.load("files", as: [Track].self) ?? []
    var pairs: [(Track, Track)] = []
    if let n = e["PAIR"]?.components(separatedBy: " > ") { pairs = [(list.first { $0.title.hasPrefix(n[0]) }!, list.first { $0.title.hasPrefix(n[1]) }!)] }
    else { for i in list.indices { pairs.append((list[i], list[(i + 1) % list.count])); if list.count > 6 { pairs.append((list[i], list[(i + 4) % list.count])) } } }
    if let part = e["PART"].flatMap(Int.init), let of = e["OF"].flatMap(Int.init) { pairs = pairs.enumerated().filter { $0.offset % of == part }.map(\.element) }
    var rows: [(MixStyle, Double, Double, Double, Double, Double, String)] = []
    func db(_ x: Double) -> Double { 10 * log10(x + 1e-9) }
    for (t, u) in pairs {
        var a = try await store.prepare(t, account: nil), b = try await store.prepare(u, account: nil)
        let va = savedVoice(store, t, frames: a.1.frames), vb = savedVoice(store, u, frames: b.1.frames)
        a.0.stem = va != nil; b.0.stem = vb != nil
        let q = Pair(a: a.0, b: b.0, x: a.1, y: b.1, va: va, vb: vb)
        guard let l = b.0.lyrics, l.synced else { continue }
        let good = l.lines.indices.filter { !l.lines[$0].text.isEmpty && l.lines[$0].text != "♪" && l.lines[$0].time < b.0.analysis.duration * 0.6 }
        let lines = e["SHOW"].flatMap(Int.init).map { [$0] } ?? stride(from: 0, to: good.count, by: max(1, good.count / (e["PAIR"] == nil ? 4 : 10))).map { good[$0] }
        // AUTO: место выбирает программа, по очереди для разных мест старой песни.
        for k in e["AUTO"] == nil ? lines : [0, 1, 2, 3] {
            let door = e["AUTO"] == nil ? b.0.analysis.door(line: l.lines[k].time) : nil, from = e["AT"].flatMap(Double.init) ?? a.0.analysis.duration * (e["AUTO"] == nil ? 0.3 : [0.15, 0.3, 0.45, 0.6][k])
            guard let p = Planner.plans(from: a.0.mix, deck: 0, position: from, rate: 1, to: b.0.mix, style: e["STYLE"].flatMap(MixStyle.init(rawValue:)), door: door).first else { continue }
            let lead = 6.0, start = min(lead, p.exit), raw = [0, 1, nil].map { q.render(p, only: $0, lead: lead, tail: 10) }, old = loudness(raw[0]), new = loudness(raw[1]), all = loudness(raw[2])
            // Строчка звучит в этот миг, а главным новый трек становится в другой.
            let line = start + p.entryDelay + ((door?.sing ?? p.enters) - p.entry) / p.tempo, full = start + p.drop, n = min(new.count, old.count, all.count)
            func mean(_ v: [Double], _ s: Double, _ e: Double) -> Double { let i = min(n - 1, max(0, Int(s * 10))), j = min(n, max(i + 1, Int(e * 10))); return v[i..<j].reduce(0, +) / Double(j - i) }
            let after = mean(new, full + 1, full + 7), voice = db(mean(new, line, line + 2)) - db(mean(old, line, line + 2))
            // За сколько секунд до строчки новый трек уже слышен: не тише чем на 20 дБ от своей полной громкости.
            var i = min(n - 1, Int(line * 10)); while i > 5, mean(new, Double(i) / 10 - 0.5, Double(i) / 10) > after * pow(10, -2.0) { i -= 1 }
            let early = line - Double(i) / 10
            // Рывок: какая доля полной громкости прибавилась за полсекунды. Плавный вход за три секунды это около 0,2, включение с нуля 1.
            var jump = 0.0, step = -99.0, at = 0.0, when = 0.0
            for s in stride(from: start, to: min(Double(n) / 10 - 1, full + 2), by: 0.1) {
                let d = ((mean(new, s, s + 0.5) / after).squareRoot() - (mean(new, s - 0.5, s) / after).squareRoot())
                if d > jump { jump = d; at = s - line }
                let up = db(mean(all, s, s + 1)) - db(mean(all, s - 1, s)); if up > step { step = up; when = s - line }
            }
            rows.append((p.style, voice, early, jump, step, full - line, "\(t.title.prefix(14)) → \(u.title.prefix(14)) [\(k)] \(l.lines[k].text.prefix(18))"))
            // Самый долгий кусок, где баса почти нет: на 10 дБ тише, чем в обеих песнях рядом с переходом.
            var hollow = (0.0, 0.0), run = 0.0; let lows = bassline(raw[2])
            let usual = min(db(mean(lows, max(0, start - 8), start)), db(mean(lows, full + 3, full + 9)))
            for t in stride(from: max(start, start + p.entryDelay) + 1, to: full + 3, by: 0.1) {
                run = db(mean(lows, t, t + 1)) < usual - 10 ? run + 0.1 : 0
                if run > hollow.0 { hollow = (run, t - run - line) }
            }
            print(String(format: "ВХОД %@%@ голос против старого %+.1f дБ, слышен за %.1f с до строчки, рывок нового %.2f (на %+.1f с), весь звук %+.1f дБ, от строчки до смены %.1f с, вместе %.1f с | ", p.style.rawValue, p.beatMatched ? "" : "*", voice, early, jump, at, step, full - line, heard(p).both) + rows.last!.6 + String(format: " {скачок на %+.1f, смена на %+.1f} [без баса %.1f с, на %+.1f]", when, full - line, hollow.0, hollow.1))
            if e["SHOW"] != nil {
                for l in p.lanes { print("  ", l.toDeck ? "новый" : "старый", l.param.rawValue, l.points.map { String(format: "%.1f:%.2f", $0.0 + start, $0.1) }.joined(separator: " ")) }
                print("   \(p.reasons)")
                let low = raw.map(bassline)
                print(String(format: "   уход %.1f, вход %.1f, темп %.3f, счёт %.2f", p.leave, p.arrive, p.tempo, p.score))
                for s in stride(from: 0.0, to: Double(n) / 10 - 1, by: 0.5) { print(String(format: "  %5.1f %@ старый %5.1f новый %5.1f вместе %5.1f", s - line, abs(s - line) < 0.25 ? "СТРОЧКА" : abs(s - full) < 0.25 ? "СМЕНА  " : "       ", db(mean(old, s, s + 0.5)), db(mean(new, s, s + 0.5)), db(mean(all, s, s + 0.5))) + String(format: " | бас старый %5.1f новый %5.1f вместе %5.1f", db(mean(low[0], s, s + 0.5)), db(mean(low[1], s, s + 0.5)), db(mean(low[2], s, s + 0.5)))) }
            }
        }
    }
    func mid(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
    for (s, r) in Dictionary(grouping: rows, by: \.0).sorted(by: { $0.value.count > $1.value.count }) + [(MixStyle.voice, rows)].filter({ !$0.1.isEmpty }) {
        print(String(format: "ИТОГ %@ %d: голос против старого обычно %+.1f, тише −3 дБ у %d; слышен до строчки обычно за %.1f с, меньше 3 с у %d; рывок нового обычно %.2f, больше 0,5 у %d; весь звук резче 5 дБ/с у %d", r.count == rows.count ? "ВСЕ" : s.rawValue, r.count, mid(r.map(\.1)), r.count { $0.1 < -3 }, mid(r.map(\.2)), r.count { $0.2 < 3 }, mid(r.map(\.3)), r.count { $0.3 > 0.5 }, r.count { $0.4 > 5 }))
    }
}
