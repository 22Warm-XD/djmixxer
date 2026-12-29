import Foundation
import MixCore
import Testing
@testable import DJKit

private func ear(_ g: TrackAnalysis.Grid, _ duration: Double, shift: Double, bars: Int, vote: Double) -> Ear {
    let beats = stride(from: g.firstDownbeat + shift * g.beat, to: duration, by: g.beat).map { $0 }
    let b = stride(from: g.firstDownbeat + (shift + Double(bars)) * g.beat, to: duration, by: g.bar).map { $0 }
    return Ear(bpm: g.bpm, beats: beats, bars: b, phrases: [0, 8, 16, 24], parts: [0, 16], camelot: 5, major: false, voice: [.init(6, 30)], drums: [], bass: [], vote: vote)
}

/// Второе мнение поправляет тональность всегда, а биты только когда есть доказательство.
@Test func secondOpinion() {
    let a = Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2, bars: 40)), g = a.main
    #expect(a.tuned(nil).grids == a.grids)
    let same = a.tuned(ear(g, a.duration, shift: 0, bars: 0, vote: 1))
    #expect(same.camelot == 5 && !same.major && same.grids == a.grids && same.sections == a.sections)
    // Полудара: верим только попаданию в бочку.
    #expect(a.tuned(ear(g, a.duration, shift: 0.5, bars: 0, vote: 0.8)).grids == a.grids)
    let half = a.tuned(ear(g, a.duration, shift: 0.5, bars: 0, vote: 2))
    #expect(abs(half.main.firstDownbeat - g.firstDownbeat - g.beat / 2) < 0.01)
    #expect(half.barStarts.count == half.barEnergy.count && half.sections.allSatisfy { $0.end >= $0.start } && half.sections.last?.end == a.duration)
    // Сильная доля: решают строчки текста.
    let e = ear(g, a.duration, shift: 0, bars: 2, vote: 1)
    func words(_ beats: Double) -> Lyrics { Lyrics(lrc: (1..<34).map { i in let t = g.barTime(i) + beats * g.beat; return String(format: "[%02d:%05.2f]слова %d", Int(t) / 60, t.truncatingRemainder(dividingBy: 60), i) }.joined(separator: "\n")) }
    #expect(a.tuned(e).grids == a.grids)
    #expect(a.tuned(e, words(0)).grids == a.grids)
    #expect(abs(a.tuned(e, words(2)).main.firstDownbeat - g.firstDownbeat - 2 * g.beat) < 0.01 || abs(a.tuned(e, words(2)).main.firstDownbeat - g.firstDownbeat + 2 * g.beat) < 0.01)
    // Голос без текста: по фразам, без пустых кусков.
    #expect(e.sung.count == 4 && e.sung[0].lowerBound == 6 && e.sung.allSatisfy { $0.upperBound > $0.lowerBound })
}

@Test func wheelMatchesCamelot() {
    #expect(Ear.wheel(0, major: true) == 8 && Ear.wheel(9, major: false) == 8 && Ear.wheel(7, major: false) == 6 && Ear.wheel(8, major: false) == 1 && Ear.wheel(11, major: false) == 10)
}

@Test func chartFindsTheRightSong() {
    func t(_ a: String, _ n: String, _ d: Double) -> Track { Track(source: .file(path: "/\(a)\(n)\(d)"), title: n, artist: a, duration: d) }
    let e = ChartEntry(place: 1, artist: "cassö", title: "Prada (feat. RAYE & D-Block Europe)", duration: 132)
    #expect(e.best(of: [t("Prada Boys", "Prada", 132), t("Casso, RAYE", "Prada", 132)])?.artist == "Casso, RAYE")
    let h = ChartEntry(place: 1, artist: "Haddaway", title: "What Is Love", duration: 270)
    #expect(h.best(of: [t("Кавер-группа", "What Is Love", 270), t("Haddaway", "What Is Love (Remix)", 200), t("Haddaway", "What Is Love", 268)])?.duration == 268)
    #expect(h.best(of: [t("Haddaway", "Life", 270)]) == nil)
    // Похожее имя это другой артист, а обычная версия лучше ремикса.
    let c = ChartEntry(place: 1, artist: "Cher", title: "Believe", duration: 240)
    #expect(c.best(of: [t("Cheryl Lo Manto", "Believe", 240)]) == nil)
    let m = ChartEntry(place: 1, artist: "Robert Miles", title: "Children", duration: 240)
    #expect(m.best(of: [t("Tinlicker, Robert Miles", "Children (Arnxt039)", 240), t("Robert Miles", "Children", 270)])?.duration == 270)
    #expect(Yandex.entries(Data("{\"data\":[{\"title\":\"A\",\"title_short\":\"B\",\"duration\":10,\"artist\":{\"name\":\"C\"}},{\"title\":\"X\"}]}".utf8)).count == 1)
    #expect(Yandex.entries(Data("мусор".utf8)).isEmpty)
}

/// Настоящий список и настоящий поиск. Включается переменной NET.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NET"] != nil)) func realCharts() async throws {
    let env = ProcessInfo.processInfo.environment["CHART"]
    for c in Chart.allCases where env.map({ $0.contains(c.rawValue) }) ?? true {
        let t = Date.now, l = try await Yandex.shared.fullChart(c, as: nil) { _ in }
        print(c.title, "нашлось", l.tracks.count, "из", l.total, l.whole ? "" : "не все ответили", String(format: "за %.0f с", Date.now.timeIntervalSince(t)))
        for (x, p) in zip(l.tracks, l.places) { print("  ", p, x.artist, "—", x.title, x.version ?? "", "|", x.likes ?? -1) }
        #expect(l.tracks.count > l.total / 4)
    }
}

/// Переводит готовые ответы системы (DUMP) в формат программы (OUT) и показывает, что изменилось.
@Test(.enabled(if: ProcessInfo.processInfo.environment["DUMP"] != nil)) func importEars() throws {
    let env = ProcessInfo.processInfo.environment, lib = URL(filePath: env["LIB"]!), out = URL(filePath: env["OUT"]!), dump = URL(filePath: env["DUMP"]!)
    let part = Int(env["PART"] ?? "0")!, end = Date.now + 70
    let names = try FileManager.default.contentsOfDirectory(atPath: dump.path).filter { $0.hasSuffix(".json") }.sorted()
    for (n, name) in names.enumerated() where n % 3 == part && Date.now < end {
        let id = String(name.dropLast(5)), to = out.appending(path: "\(id).ear.json")
        if FileManager.default.fileExists(atPath: to.path) { continue }
        guard let j = (try? JSONSerialization.jsonObject(with: Data(contentsOf: dump.appending(path: name)))) as? [String: Any],
              let ad = try? Data(contentsOf: lib.appending(path: "info/\(id).json")), let a = try? JSONDecoder().decode(TrackAnalysis.self, from: ad),
              let f = ["mp3", "m4a"].map({ lib.appending(path: "tracks/\(id).\($0)") }).first(where: { FileManager.default.fileExists(atPath: $0.path) }), let pcm = try? PCM.decode(f) else { continue }
        func spans(_ k: String) -> [Ear.Span] { (j[k] as? [[Double]] ?? []).filter { $0[1] > $0[0] }.map { .init($0[0], $0[1]) } }
        var length: [String: Double] = [:]
        for k in j["keys"] as? [[Any]] ?? [] { length["\(k[2]) \(k[3] as? String == "major")", default: 0] += (k[1] as! Double) - (k[0] as! Double) }
        let key = length.max { $0.value < $1.value }?.key.split(separator: " "), note = key.flatMap { Ear.notes[String($0[0])] }, major = key.map { $0[1] == "true" }
        var e = Ear(bpm: j["bpm"] as? Double ?? 0, beats: j["beats"] as? [Double] ?? [], bars: j["bars"] as? [Double] ?? [], phrases: spans("phrases").map(\.start), parts: spans("sections").map(\.start),
                    camelot: note.map { Ear.wheel($0, major: major!) }, major: note == nil ? nil : major, voice: spans("i_vocal"), drums: spans("i_drum"), bass: spans("i_bass"))
        e.vote = Pulse(pcm).compare(e.beats, a.main)
        try JSONEncoder().encode(e).write(to: to)
        let l = (try? Data(contentsOf: lib.appending(path: "info/\(id).lyrics.json"))).flatMap { try? JSONDecoder().decode(Lyrics.self, from: $0) }
        let t = a.tuned(e, l), d = (t.main.firstDownbeat - a.main.firstDownbeat) / a.main.beat
        let sung = l?.synced == true ? l!.lines.map(\.time) : []
        func near(_ g: TrackAnalysis.Grid) -> Double { Double(sung.count { let x = ($0 - g.firstDownbeat) / g.beat; let p = x - (x / 4).rounded(.down) * 4; return p > 2.9 || p < 0.6 }) / Double(max(1, sung.count)) }
        print(String(format: "ИТОГ\t%@\t%.2f\t%.2f\t%.2f\t%.2f\t%d\t%.3f", id, e.vote, d, near(a.main), near(t.main), sung.count, e.bpm / a.main.bpm))
    }
}

/// Испорченный или странный ответ системы не должен ронять программу.
@Test func strangeEarsDoNotCrash() {
    var r = SystemRandomNumberGenerator()
    let songs = [Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2, bars: 40)), Analyzer.analyze(makeTrack(bpm: 90, offset: 1.1, bars: 30))]
    func wild() -> Double { [Double.random(in: -10...400, using: &r), 1e300, -1e300, 0, .random(in: 0...80, using: &r)].randomElement(using: &r)! }
    func many() -> [Double] { (0..<Int.random(in: 0...60, using: &r)).map { _ in wild() } }
    func spans() -> [Ear.Span] { (0..<Int.random(in: 0...12, using: &r)).map { _ in .init(wild(), wild()) } }
    for _ in 0..<1500 {
        let a = songs.randomElement(using: &r)!
        var e = Ear(bpm: Bool.random(using: &r) ? a.main.bpm : wild(), beats: many(), bars: many(), phrases: many(), parts: many(), camelot: Int.random(in: -3...15, using: &r), major: .random(using: &r), voice: spans(), drums: spans(), bass: spans(), vote: wild())
        if Bool.random(using: &r) { let s = Double.random(in: 0...4, using: &r); e.beats = (0..<70).map { a.main.firstDownbeat + (Double($0) + s) * a.main.beat }; e.bars = (0..<16).map { a.main.firstDownbeat + (Double($0) * 4 + s.rounded()) * a.main.beat } }
        let t = a.tuned(e).shaped(nil), m = MixTrack(analysis: t, vocals: e.sung)
        #expect(t.barStarts.count == t.barEnergy.count && t.main.firstDownbeat.isFinite && t.sections.allSatisfy { $0.end >= $0.start })
        _ = Planner.plans(from: m, deck: 0, position: .random(in: 0...a.duration, using: &r), rate: 1, to: MixTrack(analysis: songs[0]))
        _ = Planner.plans(from: MixTrack(analysis: songs[1]), deck: 0, position: 10, rate: 1, to: m)
    }
}

/// То же для карты отделённого голоса: пустая, рваная, с чужим числом нот, со строчкой в любом месте.
@Test func strangeVoicesDoNotCrash() {
    var r = SystemRandomNumberGenerator()
    let songs = [Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2, bars: 40)), Analyzer.analyze(makeTrack(bpm: 90, offset: 1.1, bars: 30))]
    func wild(_ a: TrackAnalysis) -> MixTrack {
        let n = [0, 1, 30, Int(a.duration * 20), 9000].randomElement(using: &r)!, block = Int.random(in: 1...90, using: &r)
        var v: UInt8 = 0
        let level = (0..<n).map { i -> UInt8 in if i % block == 0 { v = .random(in: 0...255, using: &r) }; return v }
        let map = VoiceMap(level: level, loud: [-60, -17, 0, .random(in: -90...20, using: &r)].randomElement(using: &r)!, sung: .random(in: 0...1, using: &r),
                           notes: (0..<[0, 5, 12].randomElement(using: &r)!).map { _ in .random(in: 0...1, using: &r) })
        return MixTrack(analysis: a, vocals: [], starts: (0..<Int.random(in: 0...20, using: &r)).map { _ in .random(in: -5...a.duration + 40, using: &r) }, map: map, stem: .random(using: &r))
    }
    for _ in 0..<900 {
        let a = songs.randomElement(using: &r)!, b = songs.randomElement(using: &r)!, at = Double.random(in: 0...a.duration, using: &r)
        let door: Door? = Bool.random(using: &r) ? nil : b.door(line: .random(in: -5...b.duration + 20, using: &r))
        // Строчка ухода: любая, в том числе прошедшая, за концом песни и с бесконечным «следующая».
        let t = Double.random(in: -5...a.duration + 20, using: &r)
        let leave: Leave? = Bool.random(using: &r) ? nil : Leave(line: t, next: [.infinity, t + 0.3, t + 4, t - 1].randomElement(using: &r)!, melody: Bool.random(using: &r))
        for p in Planner.plans(from: wild(a), deck: 0, position: at, rate: 1, to: wild(b), style: [nil, nil, .voice, .over, .loop, .words].randomElement(using: &r)!, door: door, leave: leave) + [Planner.quick(from: wild(a), deck: 0, position: at, rate: 1, to: wild(b), door: door)] {
            #expect(p.exit.isFinite && p.entry.isFinite && p.length.isFinite && p.length > 0 && p.tempo > 0.4 && p.tempo < 2.5)
            // Лишнее ядро молча выбросит, и первым пропал бы темп: бит разъедется. Поэтому всё обязано помещаться.
            #expect(p.lanes.count < Int(DJ_MAX_LANES) && p.lanes.reduce(0) { $0 + $1.points.count } < Int(DJ_MAX_POINTS) && p.hits.count <= Int(DJ_MAX_HITS), "\(p.style) \(p.lanes.count) \(p.lanes.reduce(0) { $0 + $1.points.count }) \(p.hits.count)")
            #expect(p.hits.allSatisfy { $0.time.isFinite && $0.at.isFinite && $0.time >= 0 && $0.at >= -0.1 && $0.at < a.duration + 1 } && zip(p.hits, p.hits.dropFirst()).allSatisfy { $0.time < $1.time })
            for l in p.lanes { #expect(l.points.allSatisfy { $0.0.isFinite && $0.0 >= 0 && $0.1.isFinite } && zip(l.points, l.points.dropFirst()).allSatisfy { $0.0 <= $1.0 }, "\(p.style) \(l.points)") }
        }
    }
}

/// Готовый ответ запоминается, но забывается, как только о песне узнали что-то новое.
@Test func preparedForgetsOldMix() {
    let a = Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2, bars: 20))
    var p = Prepared(track: Track(source: .file(path: "/x"), title: "x", artist: "y", duration: a.duration), file: URL(filePath: "/x"), analysis: a)
    #expect(p.mix.vocals.isEmpty && !p.mix.stem)
    let old = p
    p.ear = Ear(bpm: 124, beats: [], bars: [], phrases: [], parts: [], camelot: nil, major: nil, voice: [.init(3, 9)], drums: [], bass: [])
    #expect(p.mix.vocals.count == 1 && old.mix.vocals.isEmpty)
    p.map = VoiceMap(level: (0..<400).map { $0 / 40 % 2 == 0 ? 240 : 0 }, loud: -17, sung: 0.7, notes: [])
    p.stem = true
    #expect(p.mix.vocals.count == 5 && p.mix.stem)
}

/// «Не плачь»: четыре раза поют, потом девятнадцать секунд мелодии. На экране это должно быть видно, и уйти можно сразу после слов или после мелодии.
@Test func melodyIsVisible() {
    let l = Lyrics(lrc: "[00:10.00]раз\n[00:14.00]не плачь, не плачь\n[00:47.00]два\n[00:50.00]три")
    let s = l.sheet(sung: [9.7...12, 13.7...14.6, 18...19, 27...28, 46.7...49, 49.8...52], duration: 56)
    #expect(s.lines.map(\.text) == ["♪", "раз", "не плачь, не плачь", "♪", "два", "три"])
    #expect(s.lines[0].time == 0 && abs(s.lines[3].time - 28.3) < 0.01 && abs(s.length(3, 56) - 18.7) < 0.01)
    #expect(s.row(14) == 2 && s.row(28.1) == 3 && s.index(at: 40) == 3)
    // Без карты голоса тоже видно, а обычный текст не меняется.
    #expect(l.sheet(sung: nil, duration: 56).lines.count == 6)
    #expect(Lyrics(lrc: "[00:01.00]раз\n[00:05.00]два\n[00:09.00]три").sheet(sung: nil, duration: 14).lines.count == 3)

    let a = Analyzer.analyze(makeTrack(bpm: 120, offset: 0, bars: 60)), t = MixTrack(analysis: a, starts: [10, 14, 47, 50])
    let after = t.marks(after: Leave(line: 28.3, next: 47, melody: true))
    #expect(!after.isEmpty && after.allSatisfy { $0.time > 28 && $0.time < 46.7 } && after[0].time > 44)
    let b = MixTrack(analysis: Analyzer.analyze(makeTrack(bpm: 122, offset: 0.1, bars: 60)))
    let plans = Planner.plans(from: t, deck: 0, position: 5, rate: 1, to: b, leave: Leave(line: 28.3, next: 47, melody: true))
    #expect(!plans.isEmpty && plans.allSatisfy { $0.leave > 28 && $0.leave < 47 })
}
