import MixCore
import Foundation
import Testing
@testable import DJKit

/// Настоящие песни: REAL=/папка swift test --filter realTracks
/// Темп каждой четверти трека сравнивается с общим: у ровной сетки они совпадают, и доли не уезжают.
@Test(.enabled(if: ProcessInfo.processInfo.environment["REAL"] != nil)) func realTracks() throws {
    let dir = URL(filePath: ProcessInfo.processInfo.environment["REAL"]!)
    let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { Track.audioExtensions.contains($0.pathExtension) }.prefix(12)
    for f in files {
        let pcm = try PCM.decode(f)
        let t0 = Date.now
        let a = Analyzer.analyze(pcm)
        let took = Date.now.timeIntervalSince(t0)
        var mono = [Float](repeating: 0, count: pcm.frames)
        for i in 0..<pcm.frames { mono[i] = (pcm.left[i] + pcm.right[i]) / 2 }
        var local: [String] = []
        let q = pcm.frames / 4
        for k in 0..<4 {
            let part = Array(mono[(k * q)..<((k + 1) * q)])
            let g = Analyzer.tempo(Analyzer.spectrum(part).onset, mono: part)
            let at = Double(k * q + q / 2) / mixRate, own = a.grid(at: at)
            let phase = (Double(k * q) / mixRate + g.phase - own.firstDownbeat) / own.beat
            local.append(String(format: "%.2f(ув %.2f, сдвиг %+.0f мс)", g.bpm, g.confidence, (phase - phase.rounded()) * own.beat * 1000))
        }
        print(f.lastPathComponent, String(format: "разбор %.1f с", took), a.grids.map { String(format: "[%.1f–%.1f: %.2f увер %.2f]", $0.start, $0.end, $0.bpm, $0.confidence) }.joined(separator: " "))
        print("   четверти:", local.joined(separator: "  "))
        print("   части:", a.sections.map { "\($0.kind.rawValue)@\(Int($0.start)) \(String(format: "%.2f", $0.energy))" }.joined(separator: ", "))
        print("   энергия:", a.barEnergy.map { String(Int($0 * 9)) }.joined())
    }
}

/// Все пары настоящих песен: куда попадает переход и что в этот момент поют. REALROOT=/библиотека
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func realPairs() async throws {
    let store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["REALROOT"]!))
    let list = (store.load("files", as: [Track].self) ?? []).filter { store.file(for: $0) != nil }.prefix(22)
    var ready: [Prepared] = []
    for t in list { ready.append(try await store.prepare(t, account: nil).0) }
    var cuts = 0, total = 0, styles: [String: Int] = [:], bad: [String: Int] = [:]
    for a in ready {
        let m = a.mix
        for b in ready where b.track != a.track {
            for start in [30.0, 60] where start < a.analysis.duration - 50 {
                let p = Planner.plans(from: m, deck: 0, position: start, rate: 1, to: b.mix)[0]
                // Где уходящий трек отдаёт главную роль.
                var at = p.exit
                let tempo = p.lanes.first { !$0.toDeck && $0.param.rawValue == 7 }
                for i in 0..<200 { at += p.drop / 200 * Double(tempo?.value(at: p.drop * Double(i) / 200) ?? 1) }
                if p.style == .bridge { at = p.exit + (p.drums?.rampFrom ?? 0) }
                let cut = m.robbed(at: at)
                total += 1; styles[p.style.rawValue, default: 0] += 1
                if cut > 0.4 { cuts += 1; bad[a.track.title + " с \(Int(start))", default: 0] += 1 }
                let line = a.lyrics.flatMap { l in l.index(at: at).map { l.lines[$0].text } } ?? "-"
                print("пара", a.track.title, "→", b.track.title, "с", Int(start), "| передача", String(format: "%.1f", at), p.style.rawValue, String(format: "оценка %.2f хором %.2f", p.score, cut), "«\(line.prefix(40))»", p.reasons.joined(separator: ", "))
            }
        }
    }
    print("итог: пар", total, "обрывают припев", cuts, styles, bad)
}

/// Разметка настоящих песен: сколько цветного и что поют в начале каждого припева. REALROOT=/библиотека
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func realShapes() async throws {
    let store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["REALROOT"]!))
    for t in (store.load("files", as: [Track].self) ?? []).filter({ store.file(for: $0) != nil }) {
        let p = try await store.prepare(t, account: nil).0, a = p.analysis
        let hot = a.sections.filter { $0.kind.hot }.reduce(0) { $0 + $1.end - $1.start } / a.duration
        print("форма", t.title, String(format: "%.0f уд/мин %.0f с, цветного %.0f%%", a.main.bpm, a.duration, hot * 100), p.lyrics?.synced == true ? "текст" : "без текста")
        for s in a.sections {
            let line = p.lyrics.map { $0.synced ? $0.near(s.start, start: true) : "" } ?? ""
            print("   ", s.kind.rawValue, String(format: "%.0f–%.0f сила %.2f", s.start, s.end, s.energy), s.kind == .chorus ? "«\(line.prefix(44))»" : "")
        }
        #expect(hot < 0.65 && hot > 0.05, "\(t.title): \(hot)")
        #expect(zip(a.sections, a.sections.dropFirst()).allSatisfy { abs($0.end - $1.start) < 0.01 } && a.sections[0].start == 0 && abs(a.sections.last!.end - a.duration) < 0.01)
    }
}

/// Приводятся ли разные песни к одному темпу. Считаем планы для всех пар, а для восьми пар слушаем сам звук. REALROOT=/библиотека
@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func realTempo() async throws {
    let store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["REALROOT"]!))
    var ready: [Prepared] = []
    for t in (store.load("files", as: [Track].self) ?? []).filter({ store.file(for: $0) != nil }) { ready.append(try await store.prepare(t, account: nil).0) }
    var can = 0, far = 0, together = 0, drums = 0, worst = 0.0
    var pick: [(Prepared, Prepared, TransitionPlan)] = []
    for a in ready { for b in ready where a.track != b.track {
        let p = Planner.plans(from: a.mix, deck: 0, position: 40, rate: 1, to: b.mix)[0]
        let x = a.analysis.grid(at: p.leave - 1), y = b.analysis.grid(at: p.arrive + 0.1)
        guard Planner.meet(x, rate: 1, y) != nil else { far += 1; continue }
        can += 1
        guard p.beatMatched else { drums += 1; continue }
        together += 1
        let ta = x.bpm * Double(p.lanes.first { !$0.toDeck && $0.param == DJ_TEMPO }?.value(at: p.drop) ?? 1), tb = y.bpm * p.tempo
        let r = [1, 2, 0.5].map { abs(ta / (tb * $0) - 1) }.min()!
        worst = max(worst, r)
        if abs(x.bpm / y.bpm - 1) > 0.02, pick.count < 8, !pick.contains(where: { $0.0.track == a.track || $0.1.track == b.track }) { pick.append((a, b, p)) }
    } }
    print("темп: можно свести", can, "из них вместе", together, "через барабаны", drums, "слишком далеко", far, String(format: "худшая разница %.4f%%", worst * 100))
    #expect(worst < 0.0005)
    for (a, b, plan) in pick {
        /// Подъёмы громкости по всем частотам, шаг 1 мс.
        func rises(_ x: (Int) -> Float, _ from: Double, _ to: Double) -> [Float] {
            let first = Int(from * mixRate), n = Int((to - from) * 1000)
            var env = [Float](repeating: 0, count: n), lp: Float = 0, prev: Float = 0
            for m in 0..<n {
                var low: Float = 0, high: Float = 0
                for k in Int(Double(m) * mixRate / 1000)..<Int(Double(m + 1) * mixRate / 1000) { let v = x(first + k); lp += 0.03 * (v - lp); low += abs(lp); high += abs(v - prev); prev = v }
                env[m] = log(1 + low) + log(1 + high)
            }
            var out = env
            for m in 0..<n { out[m] = m >= 10 ? max(0, env[m] - env[m - 10]) : 0 }
            return out
        }
        /// Насколько второй звук сдвинут относительно первого, мс.
        func lag(_ u: [Float], _ v: [Float]) -> Int {
            var best = (0, -Float.infinity)
            for d in -150...150 { var s: Float = 0; for i in 200..<(min(u.count, v.count) - 200) { s += u[i] * v[i + d] }; if s > best.1 { best = (d, s) } }
            return best.0
        }
        func render(_ hear: Int) async throws -> [Float] {
            var p = plan
            p.lanes = p.lanes.filter { $0.param == DJ_TEMPO }; p.drums = nil
            let m = Mixer()
            m.load(try await store.prepare(a.track, account: nil).1, deck: 0, trim: hear == 0 ? 1 : 0)
            m.load(try await store.prepare(b.track, account: nil).1, deck: 1, trim: hear == 1 ? 1 : 0)
            m.seek(0, seconds: plan.exit - 0.5); m.play(0, true); m.arm(p)
            return m.renderOffline(seconds: plan.length + 0.5)[0]
        }
        // Ожидаемый звук: исходная песня, растянутая по времени ровно по плану. С ним сравниваем то, что выдал микшер.
        let from = 0.5 + plan.entryDelay + 0.1, to = 0.5 + plan.length - 0.05
        func engine(_ hear: Int) async throws -> Int {
            let out = try await render(hear), pcm = try await store.prepare(hear == 0 ? a.track : b.track, account: nil).1
            let tempo = hear == 0 ? Double(plan.lanes.first { !$0.toDeck && $0.param == DJ_TEMPO }?.value(at: plan.drop) ?? 1) : plan.tempo
            let anchor = hear == 0 ? plan.leave : plan.arrive
            let src = rises({ i in let t = anchor + (Double(i) / mixRate - 0.5 - plan.drop) * tempo; let k = Int(t * mixRate); return k >= 0 && k < pcm.frames ? pcm.samples![k] : 0 }, from, to)
            return lag(src, rises({ $0 < out.count ? out[$0] : 0 }, from, to))
        }
        let s = try await engine(0), t = try await engine(1)
        #expect(abs(s - t) <= 20, "\(a.track.title) → \(b.track.title): \(s) и \(t) мс")
        let g = a.analysis.grid(at: plan.leave - 1).bpm, h = b.analysis.grid(at: plan.arrive + 0.1).bpm
        print("звук:", a.track.title, String(format: "%.0f", g), "→", b.track.title, String(format: "%.0f", h), "| общий", String(format: "%.1f уд/мин", 60 / plan.beat), plan.style.rawValue, "| опоздание первого \(s) мс, второго \(t) мс")
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["REALROOT"] != nil)) func realBlur() async throws {
    let store = Store(root: URL(filePath: ProcessInfo.processInfo.environment["REALROOT"]!))
    let list = store.load("files", as: [Track].self) ?? []
    for w in ["себе", "хлеб", "употребляй", "рубля", "небо", "победа", "художник", "хуже", "тебя", "учеба", "корабля", "мудрый", "сукно", "погребу", "обед", "оскорблять", "ребенок"] { #expect(!Censor.rude(w), "\(w)") }
    typealias R = (spots: Int, sure: Int, before: Int, after: Int)
    var sum: R = (0, 0, 0, 0)
    @Sendable func one(_ t: Track) async throws -> R {
        let (p, pcm) = try await store.prepare(t, account: nil)
        let need = p.lyrics?.lines.reduce(0) { $0 + Censor.words($1.text).filter(Censor.rude).count } ?? 0
        guard need > 0 else { return (0, 0, 0, 0) }
        let s = await store.spots(t, p.lyrics, pcm)
        let patches = Censor.patches(pcm, s)
        // Насколько изменился звук в местах блюра
        var e0 = 0.0, e1 = 0.0
        for x in patches { for i in 0..<x.clean.count { e0 += Double(x.clean[i] * x.clean[i]); e1 += Double(x.blurred[i] * x.blurred[i]) } }
        let before = await Censor.ear(pcm).filter { Censor.rude($0.text) }
        for x in patches { for i in 0..<x.frames { pcm.samples![x.start + i] = x.blurred[i]; pcm.samples![pcm.frames + x.start + i] = x.blurred[x.frames + i] } }
        let after = await Censor.ear(pcm).filter { Censor.rude($0.text) }
        let left = after.map { h in String(format: "%.1f «", h.start) + h.text + (s.contains { $0.start < h.end && $0.end > h.start } ? "» внутри блюра" : "» мимо блюра") }
        print("блюр:", t.title, "| мат в тексте", need, "| мест", s.count, "уверенно", s.filter(\.sure).count, "| занято", String(format: "%.1f с, громкость %+.1f дБ", s.reduce(0) { $0 + $1.end - $1.start }, 10 * log10(e1 / max(e0, 1e-9))),
              "| слышно мата до", before.count, "после", after.count, left.joined(separator: "; "))
        return (s.count, s.filter(\.sure).count, before.count, after.count)
    }
    try await withThrowingTaskGroup(of: R.self) { g in
        var rest = list.filter { $0.duration < 220 }[...]
        for _ in 0..<4 { if let t = rest.popFirst() { g.addTask { try await one(t) } } }
        while let r = try await g.next() { sum = (sum.spots + r.spots, sum.sure + r.sure, sum.before + r.before, sum.after + r.after); if let t = rest.popFirst() { g.addTask { try await one(t) } } }
    }
    print("блюр итог: мест", sum.spots, "уверенно", sum.sure, "| слышно мата до", sum.before, "после", sum.after)
    #expect(sum.after * 3 < sum.before)
}

/// Сравнивает способы вырезания на песнях, где мата больше всего. Места берутся готовые.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CUT"] != nil)) func cutWays() async throws {
    let env = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: env["REALROOT"]!))
    let t = try #require((store.load("files", as: [Track].self) ?? []).first { $0.title == env["CUT"]! })
    let (p, pcm) = try await store.prepare(t, account: nil), s = await store.spots(t, p.lyrics, pcm)
    for fill in [Float(0), 0.35] {
        let made = Censor.patches(pcm, s, fill: fill)
        var a = 0.0, b = 0.0
        for x in made { for i in x.clean.indices { a += Double(x.clean[i] * x.clean[i]); b += Double(x.blurred[i] * x.blurred[i]) } }
        Censor.put(made, into: pcm, blurred: true)
        let heard = await Censor.ear(pcm).filter { Censor.rude($0.text) }
        Censor.put(made, into: pcm, blurred: false)
        print("способ", fill, t.title, "мест", s.count, String(format: "%+.1f дБ", 10 * log10(b / max(a, 1e-9))), "слышно", heard.count, heard.map { String(format: "%.1f ", $0.start) + $0.text }.joined(separator: ", "))
    }
}
