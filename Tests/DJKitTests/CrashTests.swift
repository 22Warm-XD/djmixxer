import Foundation
import MixCore
import Testing
@testable import DJKit

/// Ни одна кривая песня не должна ронять программу: проходим тем же путём, что и при загрузке и подборе.
private func walk(_ a: TrackAnalysis, _ l: Lyrics?, next b: MixTrack?) -> MixTrack {
    let l = l?.fitted(to: a.duration), s = a.shaped(l)
    let m = MixTrack(analysis: s, vocals: l?.vocals ?? [], hooks: l?.hooks ?? [], voiceUnknown: l.map { !$0.synced } ?? false)
    _ = l?.marked(); _ = l?.near(a.duration, start: true); _ = l?.index(at: a.duration + 5)
    #expect(s.sections.allSatisfy { $0.end >= $0.start })
    if let b {
        let t = Track(source: .file(path: "/х"), title: "Х", artist: "Х", duration: a.duration)
        for at in [0, a.duration * 0.4, a.duration - 2] { _ = Planner.plans(from: m, deck: 0, position: at, rate: 1, to: b); _ = Planner.plans(from: b, deck: 0, position: at, rate: 1.03, to: m, whole: true, since: 0) }
        _ = Advisor.judge(Advice(track: t, score: 0, reason: "", checked: false), current: b, next: m)
    }
    return m
}

@Test func lyricsLongerThanSong() {
    let a = Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2, bars: 40))
    func text(_ step: Double, _ n: Int) -> Lyrics { Lyrics(lrc: (0..<n).map { i in String(format: "[%02d:%05.2f]", Int(Double(i) * step) / 60, (Double(i) * step).truncatingRemainder(dividingBy: 60)) + (i % 12 < 4 ? "припев строка номер \(i % 4)" : "куплет \(i) слова \(i * 7)") }.joined(separator: "\n")) }
    // Текст от другой, длинной версии: времени строк не верим, но сам текст остаётся.
    let long = text(3, 60).fitted(to: a.duration)
    #expect(!long.synced && long.lines.count == 60)
    #expect(text(2, 30).fitted(to: a.duration).synced)
    // Одна строка за самым концом не портит весь текст.
    let edge = text(2, Int(a.duration / 2) + 2).fitted(to: a.duration)
    #expect(edge.synced && edge.lines.allSatisfy { $0.time < a.duration })
    let b = walk(a, nil, next: nil)
    for l in [text(3, 60), text(2, 30), text(9, 40), text(0.01, 50), text(40, 12)] { _ = walk(a, l, next: b) }
}

@Test func randomSongsDoNotCrash() {
    var g = SystemRandomNumberGenerator()
    let base = [Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2, bars: 40)), Analyzer.analyze(makeTrack(bpm: 88, offset: 0.5, bars: 24))]
    let other = walk(base[0], nil, next: nil)
    for k in 0..<400 {
        var a = base[k % 2]
        // Портим разбор: длина, границы частей, темп, громкость.
        if k % 3 == 0 { a.duration *= Double.random(in: 0.2...1.4, using: &g) }
        a.sections = a.sections.filter { _ in Int.random(in: 0..<5, using: &g) > 0 }.map { var s = $0; s.kind = [.chorus, .drop, .calm, .breakdown, .intro, .outro].randomElement(using: &g)!; return s }
        if k % 7 == 0 { a.barEnergy = a.barEnergy.map { _ in .random(in: 0...1, using: &g) } }
        if k % 11 == 0 { a.barStarts = []; a.barEnergy = [] }
        if k % 13 == 0 { a.waveLow = [] }
        let n = Int.random(in: 0..<70, using: &g)
        let lines = (0..<n).map { _ -> String in let t = Double.random(in: 0...(a.duration * 1.6), using: &g); return String(format: "[%d:%05.2f]", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) + ["♪", "", "я тебя люблю", "повтори ещё раз", "и снова мы вдвоём", "ночь \(Int(t))"].randomElement(using: &g)! }
        _ = walk(a, Lyrics(lrc: lines.joined(separator: "\n")), next: other)
    }
}

/// Все песни из библиотеки LIB, каждая с несколькими соседями.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIB"] != nil)) func wholeLibraryDoesNotCrash() throws {
    let info = URL(filePath: ProcessInfo.processInfo.environment["LIB"]!).appending(path: "info")
    var last: MixTrack?, n = 0, heard = 0
    for f in try FileManager.default.contentsOfDirectory(at: info, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) where !f.lastPathComponent.contains(".lyrics.") && !f.lastPathComponent.contains(".blur") && !f.lastPathComponent.contains(".ear.") {
        guard let d = try? Data(contentsOf: f), let a = try? JSONDecoder().decode(TrackAnalysis.self, from: d) else { continue }
        let l = (try? Data(contentsOf: f.deletingPathExtension().appendingPathExtension("lyrics.json"))).flatMap { try? JSONDecoder().decode(Lyrics.self, from: $0) }
        // Ответы системы лежат рядом с разбором, а для проверки могут быть в другой папке.
        let ears = ProcessInfo.processInfo.environment["EARS"].map { URL(filePath: $0) } ?? info
        let e = (try? Data(contentsOf: ears.appending(path: f.deletingPathExtension().lastPathComponent + ".ear.json"))).flatMap { try? JSONDecoder().decode(Ear.self, from: $0) }
        if e != nil { heard += 1 }
        last = walk(a.tuned(e, l), l, next: last); n += 1
    }
    print("проверено песен", n, "со вторым мнением", heard)
}

private func pcm(_ seconds: Double, _ f: (Int) -> Float) -> PCM {
    let p = PCM(frames: Int(seconds * mixRate))
    for i in 0..<p.frames { p.samples![i] = f(i); p.samples![p.frames + i] = f(i) * 0.9 }
    return p
}

/// Пустые, короткие и странные записи: разбор, части, подбор и вырезание не падают.
@Test(arguments: [1.0, 1.3, 2.1, 4, 7.9, 12, 21, 45]) func strangeSoundsDoNotCrash(seconds: Double) {
    let b = MixTrack(analysis: Analyzer.analyze(makeTrack(bpm: 120, offset: 0.2, bars: 32)))
    let kinds: [(Int) -> Float] = [
        { _ in 0 }, { _ in 0.7 }, { _ in Float.random(in: -1...1) }, { $0 == 5000 ? 1 : 0 },
        { Float(sin(Double($0) * 0.05)) }, { $0 % 22050 < 300 ? 0.9 : 0 }, { $0 % 7000 < 200 ? .random(in: -1...1) : 0 }, { Float(sin(Double($0) * 0.01)) * 4 },
    ]
    for f in kinds {
        let p = pcm(seconds, f), a = Analyzer.analyze(p)
        #expect(a.main.bpm.isFinite && a.main.bpm > 20 && a.loudness.isFinite && a.trim.isFinite)
        _ = walk(a, Lyrics(lrc: "[00:01.00]раз\n[00:02.00]два\n[00:09.00]три"), next: b)
        _ = walk(a, nil, next: MixTrack(analysis: a))
        _ = Censor.patches(p, [.init(start: 0, end: 0.4, sure: true), .init(start: seconds - 0.2, end: seconds + 3, sure: false), .init(start: seconds + 5, end: seconds + 6, sure: true)])
    }
}

/// Первый удар бывает чуть раньше начала записи. Раньше на этом разбор ронял всю программу.
@Test func beatBeforeTheStartDoesNotCrash() {
    let s = Analyzer.spectrum((0..<Int(mixRate * 4)).map { $0 % 22050 < 300 ? 0.9 : 0 })
    for phase in [-0.4, -0.2, -0.05, 0, 3.4, 3.99, 9] { #expect(Analyzer.downbeat(s, beat: 0.5, phase: phase, from: 0, to: 4).isFinite) }
}

/// Битые файлы: либо открываются, либо честно отказываются.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIB"] != nil)) func brokenFilesDoNotCrash() throws {
    let dir = URL(filePath: ProcessInfo.processInfo.environment["LIB"]!).appending(path: "tracks"), tmp = FileManager.default.temporaryDirectory
    var opened = 0, refused = 0
    for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter({ $0.pathExtension == "mp3" }).prefix(6) {
        let good = try Data(contentsOf: f)
        for k in 0..<6 {
            var d = good
            switch k {
            case 0: d = d.prefix(Int.random(in: 0...400))
            case 1: d = d.prefix(.random(in: 1000...200_000))
            case 2: for _ in 0..<4000 { d[.random(in: 0..<d.count)] = .random(in: 0...255) }
            case 3: d = Data((0..<300_000).map { _ in UInt8.random(in: 0...255) })
            case 4: d.replaceSubrange(200_000..<400_000, with: Data(count: 200_000))
            default: d = d.dropFirst(.random(in: 1...900_000)) + d.prefix(50_000)
            }
            let u = tmp.appending(path: "битый-\(UUID()).mp3")
            try Data(d).write(to: u); defer { try? FileManager.default.removeItem(at: u) }
            if let p = try? PCM.decode(u) { opened += 1; _ = walk(Analyzer.analyze(p), nil, next: nil) } else { refused += 1 }
        }
    }
    print("битые файлы: открылось", opened, "отказано", refused)
}

/// Случайные нажатия в любой момент: звук не падает и не превращается в шум.
@Test func randomButtonsDoNotCrash() {
    let songs = [makeTrack(bpm: 124, offset: 0.2, bars: 16), makeTrack(bpm: 118, offset: 0.4, bars: 12), pcm(1.2) { Float(sin(Double($0) * 0.05)) * 0.5 }]
    // Голос «отделён» и слышен кусками по две секунды.
    let map = VoiceMap(level: (0..<1200).map { $0 / 40 % 2 == 0 ? 240 : 0 }, loud: -17, sung: 0.7, notes: (0..<12).map { _ in 1.0 / 12 })
    let facts = songs.map { MixTrack(analysis: Analyzer.analyze($0), map: map, stem: true) }
    // Иногда голос приходит не той длины: ядро обязано его не взять.
    func voice(_ p: PCM) -> VoiceTrack { let v = VoiceTrack(frames: Int.random(in: 0...5) == 0 ? p.frames / 2 : p.frames); for i in 0..<v.frames * 2 { v.samples![i] = Int16(p.samples![i] * 9000) }; return v }
    func copy(_ p: PCM) -> PCM { let q = PCM(frames: p.frames); q.samples!.update(from: p.samples!, count: p.frames * 2); return q }
    for _ in 0..<12 {
        let m = Mixer()
        var on = [0, 1]
        for i in 0..<2 { m.load(copy(songs[i]), deck: i, trim: 1) }
        for _ in 0..<160 {
            let d = Int.random(in: 0...1), len = Double(songs[on[d]].frames) / mixRate
            switch Int.random(in: 0..<18) {
            case 0: on[d] = .random(in: 0...2); m.load(copy(songs[on[d]]), deck: d, trim: 1)
            case 1, 2: m.play(d, .random())
            case 3: m.seek(d, seconds: .random(in: -5...(len + 5)))
            case 4: let a = Double.random(in: 0...len); m.loop(d, .random() ? nil : a...(a + .random(in: 0...4)))
            case 5: m.set(d, [DJ_FADER, DJ_LOW, DJ_MID, DJ_HIGH, DJ_ECHO].randomElement()!, .random(in: 0...1))
            case 6: m.set(d, DJ_FILTER, .random(in: -1...1))
            case 7: m.set(d, DJ_TEMPO, .random(in: 0.8...1.25))
            case 8, 9: if let p = Planner.plans(from: facts[on[d]], deck: d, position: .random(in: 0...len), rate: 1, to: facts[on[1 - d]]).randomElement() { m.arm(p) }
            case 10: m.disarm()
            case 13, 14: m.voice(d, voice(songs[on[d]]), hush: Bool.random() ? [] : Censor.patches(songs[on[d]], [.init(start: len * 0.3, end: len * 0.3 + 0.5, sure: true)]))
            case 15: m.set(d, DJ_VOICE, .random(in: 0...1.2))
            case 16: m.set(d, DJ_BEAT, .random(in: 0...1.2))
            case 17: m.set(d, DJ_KEY, .random(in: 0.8...1.25))
            case 11: m.patch(d, Censor.patches(songs[on[d]], [.init(start: len * 0.3, end: len * 0.3 + 0.5, sure: true)]), blurred: .random())
            default: m.arm(Planner.quick(from: facts[on[d]], deck: d, position: .random(in: 0...len), rate: 1, to: facts[on[1 - d]]))
            }
            let out = m.renderOffline(seconds: .random(in: 0.005...0.4))
            #expect(out[0].allSatisfy { $0.isFinite && abs($0) <= 1.01 })
        }
    }
}

/// Нажатая строчка: вступаем с такта, где она начинается, а затакт не режем.
@Test func doorFromLine() {
    var a = Analyzer.analyze(makeTrack(bpm: 120, offset: 0, bars: 40))
    a.grids = [.init(start: 0, end: a.duration, bpm: 120, firstDownbeat: 0.5, confidence: 1)] // такт 2 с
    #expect(a.door(line: 20.5) == Door(bar: 20.5, sing: 20.5, line: true))
    #expect(a.door(line: 21.2) == Door(bar: 20.5, sing: 21.2, line: true)) // поют с середины такта: начинаем чуть раньше
    #expect(a.door(line: 22.2) == Door(bar: 22.5, sing: 22.2, line: true)) // затакт
    #expect(a.door(line: 0).bar == 0.5)
    #expect(a.door(near: 21.7).bar == 22.5 && a.door(near: -3).bar >= 0)
}
