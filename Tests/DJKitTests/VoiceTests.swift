import Foundation
import MixCore
import Testing
@testable import DJKit

/// Песня без звука: припевы на тактах 16–32 и 48–64 из 80, поют с 8-го такта фразами по 4 такта с паузой в один удар.
private func song(_ bpm: Double, camelot: Int = 8, stem: Bool = true, sung: Float = 0.3, notes: [Int] = [0, 4, 7], words: Bool = false) -> MixTrack {
    let beat = 60 / bpm, bar = beat * 4, bars = 80, length = Double(bars) * bar
    var low = [UInt8](repeating: 20, count: Int(length * TrackAnalysis.waveRate))
    for k in 0..<(bars * 4) { let at = Int(Double(k) * beat * TrackAnalysis.waveRate); for i in at..<min(low.count, at + 8) { low[i] = 230 } }
    let parts: [(Int, Int, TrackAnalysis.Section.Kind, Float)] = [(0, 8, .intro, 0.3), (8, 16, .calm, 0.7), (16, 32, .chorus, 1), (32, 48, .calm, 0.7), (48, 64, .chorus, 1), (64, bars, .outro, 0.5)]
    let a = TrackAnalysis(duration: length, grids: [.init(start: 0, end: length, bpm: bpm, firstDownbeat: 0, confidence: 1)], camelot: camelot, major: false, loudness: -8,
                          sections: parts.map { .init(start: Double($0.0) * bar, end: Double($0.1) * bar, kind: $0.2, energy: $0.3) },
                          barStarts: (0..<bars).map { Double($0) * bar }, barEnergy: (0..<bars).map { (16..<32).contains($0) || (48..<64).contains($0) ? 1 : 0.7 }, waveLow: low, waveMid: low, waveHigh: low)
    var level = [UInt8](repeating: 0, count: Int(length * VoiceMap.rate))
    for b in stride(from: 8, to: 64, by: 4) { for i in Int(Double(b) * bar * VoiceMap.rate)..<Int((Double(b + 4) * bar - beat) * VoiceMap.rate) { level[i] = 250 } }
    // Отдельные слова: каждое длиной в удар, между ними короткая пауза.
    if words { for k in 0..<(bars * 4) { let i = Int(Double(k) * beat * VoiceMap.rate); for j in i..<min(level.count, i + 3) { level[j] = 0 } } }
    var n = [Float](repeating: 0, count: 12); for x in notes { n[x] = 1 / Float(notes.count) }
    return MixTrack(analysis: a, map: VoiceMap(level: level, loud: -17, sung: sung, notes: n), stem: stem)
}
private func value(_ p: TransitionPlan, _ to: Bool, _ q: Param, _ t: Double) -> Float { p.lanes.first { $0.toDeck == to && $0.param == q }?.value(at: t) ?? 1 }

@Test(arguments: [(124.0, 126.0), (124, 137), (92, 100), (140, 70)]) func newVoiceOverOldBeat(_ bpm: (Double, Double)) throws {
    // Сама программа берёт один из приёмов с голосом, а этот делает по правилам.
    let auto = try #require(Planner.plans(from: song(bpm.0), deck: 0, position: 40, rate: 1, to: song(bpm.1)).first { $0.moment == .afterChorus })
    #expect(auto.style.needsVoice, "\(auto.style)")
    let p = try #require(Planner.plans(from: song(bpm.0), deck: 0, position: 40, rate: 1, to: song(bpm.1), style: .voice).first { $0.moment == .afterChorus })
    #expect(p.style == .voice && p.beatMatched)
    let t = p.drop - 2, open = p.drop - (p.arrive - p.enters) / p.tempo
    // Старый певец молчит, его бит играет. Музыка нового слышна ещё до голоса, но баса в ней нет.
    #expect(value(p, false, DJ_VOICE, open + 1) == 0 && value(p, false, DJ_FADER, open + 1) == 1 && value(p, false, DJ_LOW, open + 1) == 1 && value(p, true, DJ_LOW, open + 1) == 0)
    #expect(value(p, true, DJ_VOICE, open - 0.2) == 0 && value(p, true, DJ_VOICE, t) >= 0.7)
    // Новый голос нарастает: первое слово слышно, но полную силу он набирает секунды за три.
    #expect((0.2...0.5).contains(value(p, true, DJ_VOICE, open + 0.1) / value(p, true, DJ_VOICE, t)) && value(p, true, DJ_VOICE, open + 3) >= value(p, true, DJ_VOICE, t) * 0.95)
    // Подкрадывается не меньше трёх секунд.
    #expect(open - p.entryDelay > 4 && value(p, true, DJ_BEAT, open - 3) > 0.1)
    #expect(value(p, true, DJ_BEAT, p.drop) == 1 && value(p, false, DJ_LOW, p.drop) == 0 && value(p, false, DJ_FADER, p.length) == 0 && value(p, true, DJ_VOICE, p.length) == 1)
    #expect(p.drop - open >= 6 && p.drop - open < 11)
    #expect((p.drums?.kick ?? 0) == 0)
}

@Test func noVoiceTrickWithoutStem() {
    // Голос ещё не отделился: работают обычные приёмы.
    for p in Planner.plans(from: song(124), deck: 0, position: 40, rate: 1, to: song(126, stem: false)) { #expect(p.style != .voice) }
    #expect(!Planner.plans(from: song(124), deck: 0, position: 40, rate: 1, to: song(126, stem: false), style: .voice).isEmpty)
}

@Test func farTemposKeepTheVoice() throws {
    let p = try #require(Planner.plans(from: song(96), deck: 0, position: 40, rate: 1, to: song(128), style: .voice).first)
    // Слишком далеко, вместе не ложатся: один мягко перетекает в другой, без рывка и без барабанов.
    #expect(p.style == .smooth && !p.beatMatched && p.drums == nil && p.tempo == 1, "\(p.style) \(p.beatMatched) \(p.tempo) \(p.reasons)")
    #expect(p.length > 5.9 && value(p, true, DJ_FADER, 1) < 0.5 && value(p, false, DJ_BEAT, 1) == 1)
    // 110 и 128 отличаются на 16%: каждый идёт навстречу на половину, а старый доезжает до общего темпа ещё до сведения, не спеша.
    let q = try #require(Planner.plans(from: song(110), deck: 0, position: 40, rate: 1, to: song(128), style: .voice).first)
    #expect(q.style == .voice && q.beatMatched && abs(q.tempo - 0.93) < 0.01 && abs(q.pace - 1.075) < 0.01 && q.lead > 13, "\(q.style) \(q.tempo) \(q.pace) \(q.lead)")
}

@Test(arguments: [82.0, 100, 118, 128, 140, 174]) func mixesAreNeverShort(_ bpm: Double) {
    for to in [90.0, 124, 128, 150] { for stem in [true, false] { for style in MixStyle.allCases where style != .brake {
        for p in Planner.plans(from: song(bpm, stem: stem), deck: 0, position: 40, rate: 1, to: song(to, stem: stem), style: style) where p.reasons != ["Быстрая смена"] {
            // Лишние ручки ядро молча выбросит, а точки не по порядку сломают громкость.
            #expect(p.lanes.count < Int(DJ_MAX_LANES) && p.lanes.reduce(1) { $0 + $1.points.count } <= Int(DJ_MAX_POINTS) && p.lanes.allSatisfy { zip($0.points, $0.points.dropFirst()).allSatisfy { $0.0 <= $1.0 } }, "\(p.style) \(bpm)→\(to)")
            #expect(heard(p).both > Planner.shortest - 0.2, "\(p.style) \(bpm)→\(to): \(heard(p).both)")
        }
    } } }
}

/// Чужие строчки не звучат: старый после своей новую не начинает, а у нового не слышно ту, что стоит перед нужной.
@Test(arguments: [(124.0, 126.0), (124, 137), (92, 100), (140, 70), (100, 174)]) func noStrayLines(_ bpm: (Double, Double)) throws {
    let a = song(bpm.0), b = song(bpm.1), bar = b.analysis.main.bar
    func sound(_ p: TransitionPlan, _ to: Bool, _ t: Double) -> Float { value(p, to, DJ_FADER, t) * value(p, to, DJ_MID, t) * value(p, to, DJ_VOICE, t) }
    for style in [nil] + MixStyle.own.map({ Optional($0) }) { for line in [nil, 16.0, 20, 36, 48] {
        for p in Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: b, style: style, door: line.map { b.analysis.door(line: $0 * bar) }) where p.reasons != ["Быстрая смена"] && p.hits.isEmpty {
            let name = "\(p.style) \(bpm) строчка \(line ?? -1)", done = p.leave + (a.closing(at: p.leave, within: 4) ?? 0), mine = line.map { $0 * bar } ?? p.enters
            var old = p.exit, new = p.entry, extra = 0.0, early = 0.0; let step = 0.02
            for t in stride(from: 0, to: p.length, by: step) {
                if old > done + 0.1, sound(p, false, t) > 0.25, a.words.contains(where: { $0.lowerBound > done + 0.05 && $0.contains(old) }) { extra += step }
                if t >= p.entryDelay {
                    if new < mine - 0.15, sound(p, true, t) > 0.25, b.words.contains(where: { $0.contains(new) && $0.upperBound < mine - 0.3 }) { early += step }
                    new += step * p.tempo
                }
                old += step * Double(p.lanes.first { !$0.toDeck && $0.param == DJ_TEMPO }?.value(at: t) ?? 1)
            }
            #expect(extra < 0.2 && early < 0.2, "\(name): старый лишних \(extra) с, новый раньше времени \(early) с")
        }
    } }
}

@Test func strangeNotesFindAnotherWay() throws {
    // Голос поёт ноты, которых нет в тональности старой песни. Раньше у неё убирали мелодию, и под голосом оставалась пустота.
    for p in Planner.plans(from: song(124), deck: 0, position: 40, rate: 1, to: song(124, notes: [1, 6, 8]), style: .voice) { #expect(p.style != .voice || p.lanes.contains { $0.toDeck && $0.param == DJ_KEY }) }
    let sweet = try #require(Planner.plans(from: song(124), deck: 0, position: 40, rate: 1, to: song(124), style: .voice).first)
    #expect(sweet.style == .voice && value(sweet, false, DJ_MID, sweet.drop - 1) > 0.5)
    #expect(Planner.sourVoice(song(124), song(124, sung: 0.05, notes: [1, 6, 8])) == 0) // рэпу ноты не важны
}

@Test func pickedLineIsWhereTheSongEnters() {
    let a = song(124), b = song(126), bar = b.analysis.main.bar
    for line in [8.0, 12, 20, 36, 40] {
        let door = b.analysis.door(line: line * bar + 0.02)
        for p in Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: b, door: door) {
            #expect(abs(p.enters - door.sing) < bar * 0.45, "\(p.style): \(p.enters) вместо \(door.sing)")
        }
    }
    let spot = b.analysis.door(near: 30 * bar)
    for p in Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: b, door: spot) { #expect(abs(p.arrive - spot.bar) < 0.2) }
}

@Test func voiceAndBeatPlayApart() {
    // Песня это бас 100 Гц и «голос» 1000 Гц. Каждая ручка должна убирать только своё.
    let n = Int(mixRate * 4)
    func render(_ set: [(Param, Float)], tempo: Float = 1) -> (beat: Double, voice: Double) {
        let pcm = PCM(frames: n), v = VoiceTrack(frames: n), m = Mixer()
        for i in 0..<n {
            let t = Double(i) / mixRate, x = Float(sin(2 * .pi * 100 * t)) * 0.3, y = Float(sin(2 * .pi * 1000 * t)) * 0.3
            for c in 0..<2 { pcm.samples![c * n + i] = x + y; v.samples![c * n + i] = Int16(y * 32767) }
        }
        m.load(pcm, deck: 0, trim: 1); m.voice(0, v); m.play(0, true)
        for (p, x) in set { m.set(0, p, x) }
        m.set(0, DJ_TEMPO, tempo)
        let out = m.renderOffline(seconds: 2)[0][Int(mixRate)...]
        func tone(_ f: Double) -> Double { var a = 0.0, b = 0.0; for (i, s) in out.enumerated() { let w = 2 * .pi * f * Double(i) / mixRate; a += Double(s) * cos(w); b += Double(s) * sin(w) }; return 2 * (a * a + b * b).squareRoot() / Double(out.count) }
        return (tone(100), tone(1000))
    }
    let all = render([]), beat = render([(DJ_VOICE, 0)]), voice = render([(DJ_BEAT, 0)])
    #expect(all.beat > 0.28 && all.voice > 0.28)
    #expect(beat.beat > 0.28 && beat.voice < 0.003)
    #expect(voice.beat < 0.003 && voice.voice > 0.28)
}

@Test func alikeSongsGoFirst() {
    func t(_ title: String, _ genre: String?, _ year: Int?) -> Track { Track(source: .file(path: "/" + title), title: title, artist: title, duration: 200, genre: genre, year: year) }
    let now = t("Песня", "rusrap", 2025), close = t("Другая", "rap", 2024), far = t("Dance", "house", 1996), unknown = t("Без паспорта", nil, nil)
    #expect(Similar.look(now, close) > 0.7 && Similar.look(now, far) < 0.2)
    #expect(Similar.look(now, unknown) > Similar.look(now, far) && Similar.look(now, unknown) < Similar.look(now, close))
    // Из своего длинного списка похожая попадает наверх, даже если лежит в самом конце.
    let list = (0..<300).map { t("Old \($0)", "house", 1996) } + [close]
    #expect(Advisor.candidates([(.playlist, list)], after: now, skip: [], skipSongs: [], cleanOnly: false).first?.track.title == "Другая")
}

/// Выбранное место главное: какой бы приём ни взяли, смена приходится ровно на его такт, а затакт слышно целиком.
@Test(arguments: [(124.0, 126.0), (124, 90), (100, 174), (128, 128)]) func pickedPlaceIsExact(_ bpm: (Double, Double)) {
    for stem in [true, false] {
        let a = song(bpm.0, stem: stem), b = song(bpm.1, stem: stem), bar = b.analysis.main.bar
        for n in [0.0, 1, 9, 30, 47, 66] { for early in [0.0, 0.3] { for style in [nil] + MixStyle.allCases.map(Optional.some) { for whole in [false, true] {
            let t = max(0, (n - early) * bar), door = b.analysis.door(line: t)
            for p in Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: b, style: style, whole: whole, door: door) + [Planner.quick(from: a, deck: 0, position: 40, rate: 1, to: b, door: door)] {
                let what = "\(p.style) \(p.reasons) такт \(n) раньше на \(early): \(p.arrive), слова \(p.enters), просили \(door)"
                #expect(abs(p.enters - (p.voiceFrom == nil ? door.bar : door.sing)) < 0.02, "\(what)")
                // К первому слову новый трек уже играет и слышен.
                let at = p.entryDelay + (door.sing - p.entry) / p.tempo
                #expect(at >= -0.001 && value(p, true, DJ_FADER, at + 0.05) > 0.9 && value(p, true, DJ_VOICE, at + 0.05) > 0.5 && value(p, true, DJ_VOICE, min(p.length, at + 1.3)) > 0.65, "\(what)")
            }
        } } } }
    }
}

/// Любое место, даже самое странное, ничего не роняет: до начала, у самого конца, на смене сетки.
@Test func strangeDoorsDoNotCrash() {
    var b = song(126), g = b.analysis.grids[0]
    let half = g.end / 2, end = g.end
    g.end = half
    b.analysis.grids = [g, .init(start: half, end: end, bpm: 95, firstDownbeat: half + 0.3, confidence: 1)]
    for a in [song(124), song(80, stem: false)] {
        for t in [-3, 0, 0.01, half - 0.5, half, half + 0.4, end - 26, end - 25, end - 3, end, end + 40] {
            for door in [b.analysis.door(line: t), b.analysis.door(near: t)] {
                for position in [0.0, 40, a.analysis.duration - 3] {
                    let all = Planner.plans(from: a, deck: 0, position: position, rate: 1, to: b, door: door)
                    #expect(!all.isEmpty && all.allSatisfy { $0.entry >= 0 && $0.length > 0 && $0.length.isFinite && $0.arrive.isFinite })
                }
            }
        }
    }
}

/// Пока голос и бит на полной громкости, звук тот же до последнего бита, отделён голос или нет.
@Test func loadedVoiceChangesNothing() {
    func render(_ split: Bool) -> [Float] {
        let n = Int(mixRate * 3), pcm = PCM(frames: n), v = VoiceTrack(frames: n), m = Mixer()
        var r = Noise(seed: 7)
        for i in 0..<(n * 2) { pcm.samples![i] = r.next() * 0.4; v.samples![i] = Int16(r.next() * 9000) }
        m.load(pcm, deck: 0, trim: 0.8)
        if split { m.voice(0, v) }
        m.play(0, true); m.set(0, DJ_TEMPO, 1.03)
        return m.renderOffline(seconds: 2)[0]
    }
    #expect(render(true) == render(false))
}
private struct Noise {
    var x: UInt64
    init(seed: UInt64) { x = seed }
    mutating func next() -> Float { x = x &* 6364136223846793005 &+ 1442695040888963407; return Float(Int32(truncatingIfNeeded: x >> 32)) / Float(Int32.max) }
}

/// Обратный приём: музыка уже новая, а старый певец допевает. Пустоты под ним нет, и слово он заканчивает.
@Test(arguments: [(124.0, 126.0), (124, 137), (92, 100), (140, 70), (100, 174)]) func oldVoiceOverNewBeat(_ bpm: (Double, Double)) {
    let a = song(bpm.0), b = song(bpm.1)
    for p in Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: b, style: .over) where p.style == .over {
        let t = p.drop - 2 * p.beat
        #expect(value(p, true, DJ_FADER, t) == 1 && value(p, true, DJ_LOW, t) == 1 && value(p, true, DJ_VOICE, t) == 0)
        #expect(value(p, false, DJ_BEAT, t) == 0 && value(p, false, DJ_FADER, t) == 1 && (0.1...0.75).contains(value(p, false, DJ_VOICE, t)))
        // Два баса вместе не звучат ни в один миг, и бас ни на миг не пропадает.
        for s in stride(from: 0.0, to: p.length, by: 0.05) {
            let old = value(p, false, DJ_LOW, s) * value(p, false, DJ_BEAT, s) * value(p, false, DJ_FADER, s), new = value(p, true, DJ_LOW, s) * value(p, true, DJ_FADER, s) * (s < p.entryDelay ? 0 : 1)
            #expect(min(old, new) < 0.6 && max(old, new) > 0.4, "\(s): \(old) \(new)")
        }
        #expect(a.unfinished(at: p.leave).word == 0 && value(p, false, DJ_FADER, p.length) == 0)
        #expect(p.entry >= 0 && heard(p).both > 6)
    }
}

/// Слово по кругу: повторы одинаковые, слово целое, под ним бит нового, а после них старого не слышно.
@Test(arguments: [(124.0, 126.0), (124, 90), (100, 150), (128, 74)]) func wordLoopIsWhole(_ bpm: (Double, Double)) throws {
    let a = song(bpm.0, words: true), b = song(bpm.1)
    let loops = Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: b, style: .loop).filter { $0.style == .loop }
    #expect(!loops.isEmpty, "приём не получился, проверять нечего")
    for p in loops {
        #expect(p.hits.count >= 3 && p.hits.count <= 8 && zip(p.hits, p.hits.dropFirst()).allSatisfy { $0.at <= $1.at + 0.001 })
        #expect(zip(p.hits, p.hits.dropFirst()).allSatisfy { $0.time < $1.time } && p.hits.last!.time < p.drop)
        // Музыка старого уходит до первого повтора, иначе она прыгает вместе со словом. Музыка нового её подхватывает.
        #expect(value(p, false, DJ_BEAT, p.hits[0].time) < 0.02 && value(p, true, DJ_FADER, p.hits[0].time) >= 0.4 && value(p, true, DJ_FADER, p.hits[1].time) >= 0.5, "старая \(value(p, false, DJ_BEAT, p.hits[0].time)), новая \(value(p, true, DJ_FADER, p.hits[0].time)) и \(value(p, true, DJ_FADER, p.hits[1].time))")
        #expect(value(p, false, DJ_FADER, p.length) == 0 && p.lanes.count <= Int(DJ_MAX_LANES) && p.lanes.reduce(0) { $0 + $1.points.count } <= Int(DJ_MAX_POINTS) && p.lanes.allSatisfy { zip($0.points, $0.points.dropFirst()).allSatisfy { $0.0 <= $1.0 } })
    }
}

/// Там, где вырезан мат, в голосе тишина: такой кусок по кругу не пускаем.
@Test(arguments: [(124.0, 126.0), (124, 90), (100, 150), (128, 74)]) func wordLoopSkipsCutPlaces(_ bpm: (Double, Double)) {
    var a = song(bpm.0, words: true); let b = song(bpm.1), whole = a.words
    func loops() -> [TransitionPlan] { [40.0, 70].flatMap { at in Planner.plans(from: a, deck: 0, position: at, rate: 1, to: b, style: .loop) }.filter { $0.style == .loop } }
    #expect(!loops().isEmpty && !whole.isEmpty, "без вырезов приём должен получаться, иначе проверять нечего")
    // Вырезан конец каждой строчки: повторять нечего.
    a.cuts = whole.map { ($0.upperBound - 0.6)...($0.upperBound - 0.2) }
    #expect(loops().isEmpty, "повторяет вырезанное: \(loops().count)")
    // Вырезано начало строчек, конец цел: приём остаётся.
    a.cuts = whole.map { $0.lowerBound...min($0.lowerBound + 0.4, $0.upperBound) }.filter { c in !whole.contains { $0.upperBound - 5 < c.upperBound && $0.upperBound > c.upperBound } }
    #expect(!loops().isEmpty)
}

/// Нажал на строчку играющей песни: её допевают целиком, а следующую уже не начинают.
@Test(arguments: [(124.0, 126.0), (124, 90), (100, 174), (128, 128)]) func pickedLineIsTheLastOne(_ bpm: (Double, Double)) throws {
    for stem in [true, false] {
        let b = song(bpm.1, stem: stem), base = song(bpm.0, stem: stem), bar = base.analysis.main.bar, beat = base.analysis.main.beat
        for n in [12.0, 20, 28, 44, 60] {
            let l = Leave(line: n * bar, next: (n + 4) * bar), end = (n + 4) * bar - beat
            for style in [nil] + MixStyle.allCases.map(Optional.some) {
                let all = Planner.plans(from: base, deck: 0, position: 10, rate: 1, to: b, style: style, leave: l)
                let p = try #require(all.first), what = "\(p.style) \(bpm) \(stem) такт \(n): уходит \(p.leave), строчка кончается \(end)"
                #expect(all.count == 1 && p.leave > end - (stem ? beat * 2.7 : 0.4) && p.leave < end + bar + 0.1, "\(what)")
                // С отделённым голосом певец тянет строчку до самого конца, даже если музыка сменилась чуть раньше.
                #expect(!stem || voiceGone(p).at > end - 0.35, "\(what), голос до \(voiceGone(p).at)")
            }
        }
        // Эту строчку уже спели: программа честно говорит, что не успеть.
        #expect(Planner.plans(from: base, deck: 0, position: 24 * bar, rate: 1, to: b, leave: Leave(line: 12 * bar, next: 16 * bar)).isEmpty)
    }
}

/// Сам звук: каждый повтор слова одинаков до отсчёта, а между повторами щелчков нет.
@Test func wordRepeatsSoundTheSame() {
    let n = Int(12 * mixRate)
    // Шум без повторов: по нему видно, что играет именно то место.
    var seed: UInt64 = 7, low: Float = 0
    let noise = (0..<n).map { _ -> Float in seed = seed &* 6364136223846793005 &+ 1442695040888963407; low += 0.05 * (Float(Int32(truncatingIfNeeded: seed >> 32)) / Float(Int32.max) - low); return low }
    let src = PCM(frames: n), hush = PCM(frames: n)
    for i in 0..<n { src.samples![i] = noise[i]; src.samples![n + i] = noise[i] }
    let m = Mixer()
    m.load(src, deck: 0, trim: 1); m.load(hush, deck: 1, trim: 1)
    var p = TransitionPlan(from: 0, style: .loop, moment: .soon, exit: 1, entry: 0, entryDelay: 1, length: 5, tempo: 1, tempoGlide: 0, echoTime: 0.4, beat: 0.5, beatMatched: false,
                           lanes: [.init(toDeck: false, param: DJ_FADER, points: [(4.9, 1), (5, 0)])], score: 0, reasons: [])
    p.drop = 4
    p.hits = [(1.5, 3), (2, 3), (2.5, 3), (3, 3)]
    m.play(0, true); m.arm(p)
    let out = m.renderOffline(seconds: 7)[0], k = { (t: Double) in Int(t * mixRate) }
    // Время в плане считается от выхода, песня играет с нуля.
    let first = Array(out[k(2.52)..<k(2.98)])
    #expect(first.contains { abs($0) > 0.02 })
    for t in [3.02, 3.52, 4.02] {
        // Удар может прийтись между двумя отсчётами, поэтому сравниваем с точностью до одного.
        let far = (-1...1).map { d in zip(first, out[(k(t) + d)..<(k(t + 0.46) + d)]).map { abs($0 - $1) }.max()! }.min()!
        #expect(far < 0.001, "повтор на \(t) другой: \(far)")
    }
    func step(_ a: Double, _ b: Double) -> Float { zip(out[k(a)..<k(b)], out[k(a + 1 / mixRate)..<k(b + 1 / mixRate)]).map { abs($0 - $1) }.max()! }
    #expect(step(2.4, 4.5) < step(0.1, 2.3) * 1.1, "щелчок")
}

/// Общее слово: старая повторяет его кругами, а новая вступает со строчки, которая с него начинается.
@Test(arguments: [(124.0, 126.0), (124, 90), (100, 150), (128, 74)]) func sharedWordLeadsIntoTheNewSong(_ bpm: (Double, Double)) throws {
    var a = song(bpm.0, words: true), b = song(bpm.1)
    func lines(_ m: MixTrack, last: String?, first: String?) -> [SungLine] {
        let bar = m.analysis.main.bar
        return stride(from: 8.0, to: 64, by: 4).map { SungLine(time: $0 * bar, next: ($0 + 4) * bar, words: [first ?? "ветер", "а", last ?? "снег"], hook: false) }
    }
    #expect(a.twins(with: b).isEmpty)
    a.sheet = lines(a, last: "никогда", first: nil); b.sheet = lines(b, last: nil, first: "никогда")
    let p = try #require(Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: b, style: .loop).first { $0.word != nil }, "связка не нашлась")
    #expect(p.word == "никогда" && p.reasons.contains { $0.contains("никогда") } && p.hits.count >= 3)
    // Новая становится главной ровно на своей строчке.
    #expect(b.sheet.contains { abs($0.time - p.arrive) < b.analysis.main.bar * 1.1 }, "вступает \(p.arrive)")
    #expect(value(p, false, DJ_FADER, p.length) == 0 && p.lanes.count <= Int(DJ_MAX_LANES) && p.lanes.reduce(0) { $0 + $1.points.count } <= Int(DJ_MAX_POINTS) && p.hits.count <= 32)
}

/// Песня только началась, а красивого перехода для пары нет: её всё равно нельзя менять сразу. Автопилот ждёт её конца.
@Test func freshSongIsNeverCutShort() {
    for (x, y) in [(74.0, 126.0), (77, 130), (77, 154), (128, 90), (100, 141), (124, 126)] { for whole in [false, true] { for stem in [false, true] {
        let a = song(x, stem: stem), b = song(y, stem: stem)
        for at in [8.0, 40, 90] {
            let plans = Planner.plans(from: a, deck: 0, position: at, rate: 1, to: b, whole: whole, since: 0)
            let end = plans.first { $0.moment == .ending }
            #expect(end != nil && end!.leave > a.analysis.duration - 60, "\(x) → \(y), целиком \(whole), с \(at)")
            #expect(plans.allSatisfy { $0.reasons.first != "Быстрая смена" })
        }
    } } }
    // А вот под самый конец ждать нечего.
    let a = song(120, stem: false)
    #expect(!Planner.plans(from: a, deck: 0, position: a.analysis.duration - 4, rate: 1, to: song(90, stem: false)).isEmpty)
}

/// Автосведение длится от 5 до 20 секунд: чем больше музыки без слов в конце старой и в начале новой, тем дольше.
@Test func mixIsAsLongAsTheRoom() throws {
    func track(_ bpm: Double, from: Double, to: Double) -> MixTrack {
        var a = song(bpm, stem: false).analysis
        let bar = 240 / bpm, even = [UInt8](repeating: 170, count: a.waveLow.count)
        (a.waveLow, a.waveMid, a.waveHigh) = (even, even, even)
        // Строчки по семь четвертей с короткими вдохами, а до первой и после последней только музыка.
        return MixTrack(analysis: a, vocals: stride(from: from, to: to, by: 2).map { ($0 * bar)...(($0 + 1.8) * bar) })
    }
    var last = 0.0
    for (tail, intro) in [(0.0, 1.0), (4, 2), (8, 4), (16, 8)] {
        let a = track(124, from: 8, to: 80 - tail), b = track(126, from: intro, to: 70)
        let p = try #require(Planner.plans(from: a, deck: 0, position: 60, rate: 1, to: b, whole: true, since: 0).first { $0.moment == .ending })
        let long = p.length - p.entryDelay
        #expect(long >= last - 0.5, "места \(tail) + \(intro) тактов: \(long) с, а было \(last)")
        last = max(last, long)
        if tail == 0 { #expect(long < 11, "\(long)") }
    }
    #expect(last > 14, "\(last)")
    for x in [74.0, 100, 124, 150] { for y in [77.0, 110, 126, 160] { for stem in [true, false] { for at in [10.0, 60, 100] {
        for p in Planner.plans(from: song(x, stem: stem), deck: 0, position: at, rate: 1, to: song(y, stem: stem), since: 0) {
            #expect((4.95...20.05).contains(p.length - p.entryDelay), "\(p.style) \(x)→\(y): \(p.length - p.entryDelay)")
        }
    } } } }
}

/// Голоса не включаются и не выключаются щелчком: старый к последнему слову почти растаял, новый набирает силу постепенно.
@Test(arguments: [(124.0, 126.0), (124, 137), (92, 100), (140, 70), (100, 174)]) func voicesMeltAndBloom(_ bpm: (Double, Double)) {
    let a = song(bpm.0), b = song(bpm.1)
    var seen = 0
    for at in [20.0, 40, 70] { for style in [nil, MixStyle.voice, .over, .smooth] {
        for p in Planner.plans(from: a, deck: 0, position: at, rate: 1, to: b, style: style, since: 0) where [.voice, .over, .smooth].contains(p.style) && p.reasons != ["Быстрая смена"] {
            func sound(_ to: Bool, _ t: Double) -> Float { value(p, to, DJ_FADER, t) * value(p, to, DJ_MID, t) * value(p, to, DJ_VOICE, t) }
            // За десятую долю секунды слышный голос не меняется больше чем на треть от своей полной силы.
            for to in [false, true] {
                let top = stride(from: 0, to: p.length, by: 0.05).map { sound(to, $0) }.max()!
                for t in stride(from: 0.1, to: p.length - 0.1, by: 0.05) {
                    #expect(abs(sound(to, t) - sound(to, t - 0.1)) < 0.42 * max(top, 1), "\(p.style) \(p.moment) \(to ? "новый" : "старый") на \(t): \(sound(to, t - 0.1)) → \(sound(to, t))")
                }
            }
            seen += 1
        }
    } }
    #expect(seen > 10)
}

/// «Голос на бит» это бит старой песни и один голос новой. Музыка новой ждёт глубоко внизу, пока не подойдёт смена.
@Test(arguments: [(124.0, 126.0), (124, 137), (92, 100), (140, 70)]) func newBeatWaitsUnderTheVoice(_ bpm: (Double, Double)) {
    let a = song(bpm.0), b = song(bpm.1)
    var seen = 0
    for at in [20.0, 40, 70] {
        for p in Planner.plans(from: a, deck: 0, position: at, rate: 1, to: b, style: .voice, since: 0) where p.style == .voice {
            guard let line = p.voiceFrom else { continue }
            let open = p.entryDelay + (line - p.entry) / p.tempo
            func music(_ to: Bool, _ t: Double) -> Float { value(p, to, DJ_FADER, t) * value(p, to, DJ_MID, t) * value(p, to, DJ_BEAT, t) }
            for t in stride(from: open + 0.6, to: p.drop - 3.6, by: 0.1) {
                #expect(music(true, t) < 0.4 * music(false, t), "\(p.moment) на \(t): новая музыка \(music(true, t)), старый бит \(music(false, t))")
                #expect(music(false, t) > 0.7, "\(p.moment) на \(t): старый бит пропал, \(music(false, t))")
                seen += 1
            }
            // К смене музыка новой уже вся на месте.
            #expect(value(p, true, DJ_BEAT, p.drop + 0.1) > 0.95)
        }
    }
    #expect(seen > 50)
}

/// Если первые слова теряются, середина старой музыки уступает им место только на входе.
/// Проверяем тихий и громкий вокал, паузу в карте и отсутствие карты.
@Test func quietOpeningLeavesBassAndLaterVocalsAlone() throws {
    let a = song(120), open = 4.0
    let original = TransitionPlan.Lane(toDeck: true, param: DJ_VOICE, points: Planner.bloom(open - 0.03, 1.5, until: 11))
    let backing = TransitionPlan.Lane(toDeck: false, param: DJ_BEAT, points: [(0, 1)])
    for db: Float? in [-25, -6, nil] {
        let map = db.map { VoiceMap(level: [UInt8](repeating: 250, count: 800), loud: $0, sung: 0.5, notes: []) }
        let b = MixTrack(analysis: a.analysis, map: map, stem: true)
        for sing in [16.0, 43.0] {
            var voice = original
            var mid = TransitionPlan.Lane(toDeck: false, param: DJ_MID, points: Planner.ease(3, 4.5, 1, 0.88))
            Planner.makeRoomForVoice(a, b, start: 0, sing: sing, pace: 1, tempo: 1, open: open, beat: 0.5,
                                     voice: &voice, mid: &mid, backing: backing)
            #expect(voice.value(at: open - 0.1) == 0)
            #expect(voice.value(at: open + 3) == original.value(at: open + 3))
            #expect(voice.points.allSatisfy { $0.1 <= 1.5 })
            #expect(abs(mid.value(at: open + 3) - 0.88) < 0.001)
            if db == -25 && sing == 16 {
                #expect(voice.value(at: open + 1) > original.value(at: open + 1))
                #expect((0.71...0.85).contains(mid.value(at: open + 1)))
            } else {
                #expect(voice.value(at: open + 1) == original.value(at: open + 1))
                #expect(abs(mid.value(at: open + 1) - 0.88) < 0.001)
            }
        }
    }
}

@Test func delayedBassStopsAtFirstKickOrTail() {
    var b = song(120)
    let rate = Int(TrackAnalysis.waveRate)
    b.analysis.waveLow.replaceSubrange(10 * rate ..< 11 * rate, with: repeatElement(0, count: rate))
    #expect(Planner.bassDelay(b, at: 10, tail: 2) == 1)
    #expect(Planner.bassDelay(b, at: 10, tail: 0.8) <= 0.61)
    #expect(Planner.bassDelay(b, at: 10, tail: 0.4) == 0)
    #expect(Planner.bassDelay(b, at: 11, tail: 2) == 0)
    #expect(Planner.bassDelay(b, at: 10.8, tail: 2) == 0)
}

@Test func quickPickupKeepsTheWordSeparateFromTheDownbeat() {
    for sing in [0.33, 6.33] {
        let door = Door(bar: sing + 1.44, sing: sing, line: true)
        for soft in [false, true] {
            let p = Planner.quick(from: song(100), deck: 0, position: 40, rate: 1, to: song(124), door: door, soft: soft)
            #expect(p.enters == sing && abs(p.arrive - door.bar) < 0.001)
            let word = (sing - p.entry) / p.tempo + p.entryDelay
            #expect(word >= 0 && word < p.drop)
            #expect(value(p, true, DJ_FADER, word) * value(p, true, DJ_VOICE, word) > 0.9)
        }
    }
}

private func vocalTransition() -> TransitionPlan {
    var p = TransitionPlan(from: 0, style: .voice, moment: .soon, exit: 20, entry: 20, entryDelay: 0,
                           length: 10, tempo: 1, tempoGlide: 0, echoTime: 0, beat: 0.5, beatMatched: true,
                           lanes: [.init(toDeck: false, param: DJ_VOICE, points: [(0, 1), (1, 0)]),
                                   .init(toDeck: false, param: DJ_MID, points: [(0, 1), (1, 0.9), (10, 0.9)]),
                                   .init(toDeck: true, param: DJ_VOICE, points: [(0, 0), (1, 1), (10, 1)])],
                           score: 0, reasons: [])
    p.drop = 8
    p.voiceFrom = 21
    return p
}

@Test func oldReplyNeedsNewSinging() {
    var a = song(120), b = song(120)
    a.words = [24.0...24.4, 24.5...25.0]
    b.vocals = [23.0...26.0]
    let p = vocalTransition(), q = Planner.balanceVocals(p, a, b, rate: 1)
    #expect(value(q, false, DJ_MID, 4.5) < 0.5)
    for t in [2.0, 6, 8] { #expect(value(q, false, DJ_MID, t) == value(p, false, DJ_MID, t)) }
    #expect(value(q, false, DJ_LOW, 4.5) == 1 && value(q, false, DJ_VOICE, 4.5) == 0)
    b.vocals = []
    #expect(value(Planner.balanceVocals(p, a, b, rate: 1), false, DJ_MID, 4.5) == 0.9)
}

@Test func vocalSurgeSettlesBeforeEnd() {
    let a = song(120), p = vocalTransition()
    var level = [UInt8](repeating: 0, count: Int(40 * VoiceMap.rate))
    for k in Int(24 * VoiceMap.rate)..<Int(26 * VoiceMap.rate) { level[k] = 255 }
    let b = MixTrack(analysis: a.analysis, map: VoiceMap(level: level, loud: -7, sung: 1, notes: []), stem: true)
    let q = Planner.balanceVocals(p, a, b, rate: 1)
    #expect(value(q, true, DJ_VOICE, 2) == 1)
    #expect((0.65..<0.95).contains(value(q, true, DJ_VOICE, 4.2)))
    #expect(value(q, true, DJ_VOICE, q.length) == 1 && q.drop == p.drop)
    #expect(q.lanes.reduce(1) { $0 + $1.points.count } <= Int(DJ_MAX_POINTS))
    var full = p
    full.lanes.append(.init(toDeck: false, param: DJ_HIGH, points: (0..<110).map { (Double($0) / 12, 1) }))
    #expect(value(Planner.balanceVocals(full, a, b, rate: 1), true, DJ_VOICE, 4.2) == 1)
}

/// Ровно в начале выбранного припева вместо первого певца должен запеть второй.
/// Метки текста могут не совпадать с голосом, а голос — с первой долей такта.
@Test(arguments: [false, true]) func replaceLineAlignsBothVoices(_ pickup: Bool) throws {
    var a = song(119), b = song(120)
    let left = 16 * a.analysis.main.bar, right = 20 * b.analysis.main.bar
    let first = left + (pickup ? 0.12 : 0), second = right - (pickup ? 0.16 : 0)
    // У предыдущей строчки ещё тянется гласная. Уводить смену к концу припева нельзя.
    a.words = [(first - 0.8)...(first - 0.04), first...(first + 0.6)]
    b.words = [(second - 0.9)...(second - 0.1), second...(second + 0.5)]
    let leave = Leave(line: left, next: left + 4 * a.analysis.main.bar, replace: true)
    let plans = Planner.plans(from: a, deck: 1, position: 10, rate: 1, to: b, style: .voice,
                              door: b.analysis.door(line: right), leave: leave)
    let p = try #require(plans.first)
    #expect(plans.count == 1 && p.replacesLine && p.style == .voice && p.from == 1)
    let open = p.entryDelay + (second - p.entry) / p.tempo
    let pace = p.pace > 0 ? p.pace : 1
    #expect(abs(p.leave - first) <= a.analysis.main.beat / 2 + 0.001 && abs(p.enters - second) < 0.001)
    #expect(abs(p.exit + open * pace - p.leave) < 0.001)
    #expect(value(p, false, DJ_VOICE, (min(first, left) - p.exit) / pace) == 0)
    #expect(abs((p.leave - left) / a.analysis.main.beat - (second - right) / b.analysis.main.beat -
                ((p.leave - left) / a.analysis.main.beat - (second - right) / b.analysis.main.beat).rounded()) < 0.001)
    #expect(abs(119 * pace - 120 * p.tempo) < 0.01)
    #expect(p.entry >= 0 && p.entryDelay >= 0 && open >= p.entryDelay)
    #expect(value(p, false, DJ_VOICE, open) < 0.01)
    #expect(value(p, true, DJ_VOICE, open + 0.05) * value(p, true, DJ_FADER, open + 0.05) > 0.3)
    if open - p.entryDelay > 0.15 { #expect(value(p, true, DJ_VOICE, open - 0.15) == 0) }
    #expect(value(p, false, DJ_MID, open + 0.1) >= 0.77)
    #expect(value(p, false, DJ_HIGH, open + 0.1) >= 0.92)
    // К четвёртому такту запускается постепенная передача музыки.
    for i in 0..<14 {
        let t = open + Double(i) * p.beat
        #expect(value(p, false, DJ_VOICE, t) < 0.01 && value(p, true, DJ_BEAT, t) < 0.01)
        #expect(value(p, false, DJ_BEAT, t) * value(p, false, DJ_FADER, t) > 0.7)
    }
    #expect(p.drop > open + 15 * p.beat && p.drop <= p.length)
    for k in -2...2 {
        let t = p.drop + Double(k) * p.beat
        let x = value(p, false, DJ_BEAT, t), y = value(p, true, DJ_BEAT, t)
        #expect(abs(x*x + y*y - 1) < 0.05)
        if abs(k) < 2 { #expect(x > 0.2 && y > 0.2) }
    }
    #expect(value(p, false, DJ_LOW, p.drop) == 0 && value(p, true, DJ_LOW, p.drop) == 1)
    #expect(value(p, true, DJ_LOW, open + 2 * p.beat) == 1)
    // На момент передачи минуса обе деки должны оказаться на ударе.
    let tempo = try #require(p.lanes.first { $0.toDeck && $0.param == DJ_TEMPO })
    #expect(tempo.points.allSatisfy { abs(Double($0.1) - p.tempo) < 0.00001 })
    let step = 0.001
    var pos = p.entry
    for t in stride(from: p.entryDelay, to: p.drop, by: step) {
        pos += Double(tempo.value(at: t)) * min(step, p.drop - t)
    }
    #expect(abs(pos - p.arrive) < 0.001)
    let beatA = (p.exit + p.drop * pace - a.analysis.main.firstDownbeat) / a.analysis.main.beat
    let barB = (pos - b.analysis.main.firstDownbeat) / b.analysis.main.bar
    #expect(abs(beatA - beatA.rounded()) < 0.001 && abs(barB - barB.rounded()) < 0.001)
    #expect(value(p, false, DJ_FADER, p.length) == 0)
    for param in [DJ_VOICE, DJ_BEAT, DJ_LOW, DJ_FADER] { #expect(value(p, true, param, p.length) == 1) }
    #expect(p.lanes.count < Int(DJ_MAX_LANES) && p.lanes.reduce(1) { $0 + $1.points.count } <= Int(DJ_MAX_POINTS))
    for lane in p.lanes {
        #expect(lane.points.allSatisfy { $0.0 >= 0 && $0.0.isFinite && $0.1.isFinite })
        #expect(zip(lane.points, lane.points.dropFirst()).allSatisfy { $0.0 <= $1.0 })
    }
}

@Test func replaceLineNeverSubstitutesAnotherTransition() throws {
    let a = song(119), b = song(120), left = 16 * a.analysis.main.bar
    let door = b.analysis.door(line: 40), leave = Leave(line: left, next: left + 8, replace: true)
    func plans(_ x: MixTrack, _ y: MixTrack, _ d: Door?, _ l: Leave, at position: Double = 10,
               style: MixStyle = .voice) -> [TransitionPlan] {
        Planner.plans(from: x, deck: 0, position: position, rate: 1, to: y, style: style, door: d, leave: l)
    }
    #expect(plans(song(119, stem: false), b, door, leave).isEmpty)
    #expect(plans(a, song(120, stem: false), door, leave).isEmpty)
    #expect(plans(a, b, nil, leave).isEmpty)
    #expect(plans(a, b, b.analysis.door(near: 40), leave).isEmpty)
    #expect(plans(a, b, door, leave, at: left + 1).isEmpty)
    #expect(plans(a, b, door, leave, style: .smooth).isEmpty)
    let end = a.analysis.duration
    #expect(plans(a, b, door, Leave(line: end - 2, next: end, replace: true)).isEmpty)
    // Обычное нажатие по-прежнему даёт старому певцу допеть выбранную строчку.
    let normal = try #require(plans(a, b, door, Leave(line: left, next: left + 8)).first)
    #expect(!normal.replacesLine && normal.leave > left + 6)
}

@Test func replaceLineDoesNotSkipFirstSyllables() {
    // Прошлое слово тянется до начала новой фразы. Следующий заметный
    // пробел через полсекунды — уже внутри новой строки.
    let a = song(120)
    var level = [UInt8](repeating: 0, count: 800)
    for i in 390...407 { level[i] = 245 }
    for i in 410...424 { level[i] = 240 }
    level[402] = 225
    let b = MixTrack(analysis: a.analysis, map: VoiceMap(level: level, loud: -17, sung: 0, notes: []), stem: true)
    #expect(abs(b.lineOnset(20.04) - 20.15) < 0.001)
    #expect(b.lineOnset(0) == 0)
}

@Test func silentEntryKeepsCueAndWarns() throws {
    let a = song(120)
    var b = song(120)
    b.words = [45...46]
    let p = try #require(Planner.plans(from: a, deck: 0, position: 5, rate: 1, to: b, style: .voice,
                                       door: b.analysis.door(line: 40), leave: Leave(line: 32, next: 36, replace: true)).first)
    #expect(p.enters == 40)
    #expect(p.reasons.first?.contains("Проверь метку") == true)
}

@Test(arguments: [1, 257, 512, 13231]) func refineLeavesSilenceAndSidesAlone(_ frames: Int) {
    let pcm = PCM(frames: frames), v = VoiceTrack(frames: frames)
    for i in 0..<frames {
        pcm.samples![i] = sinf(Float(i) * 0.3) * 0.6
        pcm.samples![i + frames] = pcm.samples![i]
    }
    Voice.refine(v, from: pcm)
    #expect(UnsafeBufferPointer(start: v.samples, count: frames * 2).allSatisfy { $0 == 0 })
    for i in 0..<frames {
        pcm.samples![i + frames] = -pcm.samples![i]
        v.samples![i] = 1000
        v.samples![i + frames] = -1000
    }
    Voice.refine(v, from: pcm)
    #expect(UnsafeBufferPointer(start: v.samples, count: frames * 2).allSatisfy { abs(Int($0)) == 1000 })
}

@Test func refineFollowsOnlyCoherentVoice() {
    let n = 44100
    let x = PCM(frames: n), v = VoiceTrack(frames: n)
    for i in 0..<(n * 2) {
        let t = Float(i % n) / Float(mixRate)
        x.samples![i] = 0.35 * sinf(2 * .pi * 880 * t) + 0.3 * sinf(2 * .pi * 65 * t)
        v.samples![i] = Int16(4800 * sinf(2 * .pi * 880 * t))
    }
    Voice.refine(v, from: x)
    func amplitude(_ hz: Float) -> Float {
        var sum: Float = 0
        for i in 0..<n { sum += Float(v.samples![i]) * sinf(2 * .pi * hz * Float(i) / Float(n)) }
        return sum * 2 / Float(n)
    }
    #expect(amplitude(880) > 5000 && amplitude(880) < 10000)
    #expect(abs(amplitude(65)) < 10)
}

@Test(arguments: [79.0, 100.0, 88.5]) func selectedLineOnSecondBeat(_ bpm: Double) throws {
    let a = song(bpm), b = song(88.5)
    let line = 24 * a.analysis.main.bar, end = line + a.analysis.main.bar
    let door = b.analysis.door(line: 10 * b.analysis.main.bar + 0.07)
    let leave = Leave(line: line, next: end, replace: true)
    let p = try #require(Planner.plans(from: a, deck: 1, position: 5, rate: 1, to: b,
                                        style: .over, door: door, leave: leave).first)
    let first = (line - p.exit) / p.pace, stop = (end - p.exit) / p.pace
    #expect(p.style == .over && p.replacesLine && p.from == 1)
    #expect(value(p, false, DJ_VOICE, first) == 1 && value(p, true, DJ_VOICE, first) == 0)
    #expect(value(p, false, DJ_BEAT, first) == 0 && value(p, true, DJ_BEAT, first) == 1)
    #expect(value(p, false, DJ_LOW, first) == 1)
    #expect(value(p, false, DJ_VOICE, stop) == 0 && value(p, true, DJ_VOICE, p.drop) == 1)
    #expect(p.drop >= stop - 0.015 && p.drop < stop + p.beat)
    #expect(abs(p.entry + p.drop * p.tempo - p.enters) < 0.001)
    let phase = (p.exit + p.drop * p.pace) / a.analysis.main.beat - p.enters / b.analysis.main.beat
    #expect(abs(phase - phase.rounded()) < 0.001)
    #expect(p.lanes.reduce(1) { $0 + $1.points.count } <= Int(DJ_MAX_POINTS))
    #expect(Planner.plans(from: a, deck: 1, position: 5, rate: 1, to: b, style: .over,
                          door: b.analysis.door(line: 0.1), leave: leave).isEmpty)
    #expect(Planner.plans(from: a, deck: 1, position: 5, rate: 1, to: b, style: .over,
                          door: nil, leave: leave).isEmpty)
}

@Test func afterCutsBeforeFollowingChorus() throws {
    var a = song(100)
    let b = song(88.5)
    a.words = [72...74.35, 74.4...76.4]
    let p = try #require(Planner.plans(from: a, deck: 0, position: 10, rate: 1, to: b, style: .voice,
                                       door: b.analysis.door(line: 27.1), leave: Leave(line: 72, next: 74.6)).first)
    #expect(!p.replacesLine && p.style == .voice)
    #expect(value(p, false, DJ_VOICE, (74.4 - p.exit) / p.pace) == 0)
    #expect(value(p, false, DJ_VOICE, (73.5 - p.exit) / p.pace) > 0.9)
}

/// Если к концу остался короткий слог, двух быстрых повторов достаточно.
@Test func wordLoopAvoidsFourSingleBeatRepeats() throws {
    var a = song(120, words: true)
    a.words = [60.2...60.5, 60.8...61.1, 61.5...61.8]
    a.vocals = [60.2...61.8]
    let plans = Planner.build(a, song(120), deck: 0, exit: 62, strength: 1, style: .loop, moment: .soon, rate: 1, position: 30)
    let p = try #require(plans.first)
    try #require(p.hits.count == 5)
    #expect(abs(p.drop - 4 * a.analysis.main.beat - 12 * p.beat) < 0.001)
    #expect(abs(p.hits[4].time - p.hits[3].time - p.beat) < 0.001)
    #expect(value(p, false, DJ_VOICE, p.drop) == 0 && value(p, true, DJ_FADER, p.drop) == 1)
}

/// Раньше в последние 8% торможения ядро уже не читало звук с пластинки.
@Test(arguments: [78.0, 124, 155]) func brakeReachesTheNewDownbeat(_ bpm: Double) throws {
    let a = song(bpm)
    let p = try #require(Planner.build(a, song(126), deck: 0, exit: 60, strength: 1, style: .brake, moment: .soon, rate: 1, position: 30).first)
    #expect(abs(p.drop - 2 * a.analysis.main.beat) < 0.001)
    for param in [DJ_VINYL, DJ_FADER] {
        #expect(value(p, false, param, p.drop - 0.03) > 0)
        #expect(value(p, false, param, p.drop) == 0)
    }
}

/// Дробь остаётся под новой песней, а бочка держит полный уровень все восемь ударов разгона.
@Test func bridgeKeepsKickWithSofterRoll() throws {
    let p = try #require(Planner.build(song(155), song(121), deck: 0, exit: 60, strength: 1, style: .bridge, moment: .soon, rate: 1, position: 30).first)
    let d = try #require(p.drums)
    #expect(abs((d.rampTo - d.rampFrom) * (d.bpmFrom + d.bpmTo) / 120 - 8) < 0.001)
    #expect(d.kick == 1 && d.rise > 0 && d.rise <= 0.5)
}

/// Если на долю уже попал затакт следующей строки, повторяем конец предыдущей.
@Test func wordLoopSkipsTheNextPickup() throws {
    var a = song(120, words: true)
    a.words = [60.2...60.5, 60.8...61.1, 61.2...61.48, 61.7...61.95, 62.15...62.45]
    a.vocals = [60.2...61.48, 61.7...64]
    let p = try #require(Planner.build(a, song(120), deck: 0, exit: 62, strength: 1, style: .loop, moment: .soon, rate: 1, position: 30).first)
    #expect(abs(p.leave - 61.5) < 0.001 && p.hits.allSatisfy { $0.at < 61.5 })
    let manual = try #require(Planner.build(a, song(120), deck: 0, exit: 62, strength: 1, style: .loop, moment: .soon, rate: 1, position: 30, picked: true).first)
    #expect(abs(manual.leave - 62) < 0.001)
}

/// Если даже в длинном круге помещается только один слог, предпочитаем другое место.
@Test func wordLoopPrefersAnIntactPhrase() throws {
    func candidate(_ words: [ClosedRange<Double>]) throws -> TransitionPlan {
        var a = song(120, words: true)
        a.words = words
        a.vocals = [60.2...61.8]
        return try #require(Planner.build(a, song(120), deck: 0, exit: 62, strength: 1, style: .loop, moment: .soon, rate: 1, position: 30).first)
    }
    let short = try candidate([61.5...61.8]), full = try candidate([60.8...61.1, 61.5...61.8])
    #expect(full.score > short.score && full.hits.first!.at < short.hits.first!.at)
}

@Test func distantTemposEchoOnTheChosenLineBeforeStems() throws {
    let a = song(79, stem: false), b = song(128, stem: false)
    let door = b.analysis.door(line: 31.3), leave = Leave(line: 62.5, next: 65, replace: true)
    #expect(Planner.replacementIssue(a, b, at: 62.5, into: 31.3, rate: 1) == "Темпы далеко")
    for mode in [MixStyle.voice, .over] {
        let p = try #require(Planner.plans(from: a, deck: 1, position: 58, rate: 1, to: b,
                                         style: mode, door: door, leave: leave).first)
        #expect(p.style == .echo && p.replacesLine && !p.beatMatched)
        #expect(p.pace == 1 && p.tempo == 1 && p.from == 1)
        #expect(p.leave > 62.5 && p.leave <= 65 && p.enters == 31.3)
        #expect(abs(p.echoTime - 60.0 / 128) < 1e-6)
        #expect(abs(p.entry + p.drop - p.entryDelay - p.enters) < 1e-6)
        #expect(abs(p.drop - p.leaveOffset - 4 * p.echoTime) < 1e-6)
        #expect(value(p, false, DJ_ECHO, p.leaveOffset) == 0)
        #expect(value(p, false, DJ_FADER, p.leaveOffset) == 0)
        #expect(!p.lanes.contains { $0.param == DJ_KEY || $0.param == DJ_VOICE })
        #expect(Planner.plans(from: a, deck: 0, position: 63, rate: 1, to: b, style: mode,
                             door: door, leave: leave).isEmpty)
    }
}

@Test func localBeatAgreementIsRequiredAndDoesNotRewriteTheGrid() {
    var a = song(100)
    let b = song(105)
    a.analysis.grids[0].confidence = 0.48
    #expect(Planner.replacementIssue(a, b, at: 60, into: 32, rate: 1) == "Неясный ритм")
    a.verifiedBeats = (92...108).map { Double($0) * 0.6 - 0.06 }
    #expect(Planner.replacementIssue(a, b, at: 60, into: 32, rate: 1) == nil)
    #expect(abs(a.replacementGrid(at: 60).firstDownbeat + 0.06) < 0.001)
    #expect(a.analysis.main.confidence == 0.48 && a.analysis.main.firstDownbeat == 0)
    #expect(a.replacementGrid(at: 100).confidence == 0.48)
    a.verifiedBeats = (92...108).map { Double($0) * 0.6 + 0.3 }
    #expect(a.replacementGrid(at: 60).confidence == 0.48)
    a.verifiedBeats = (92...108).map { 55 + Double($0 - 92) * 0.47 }
    #expect(a.replacementGrid(at: 60).confidence == 0.48)
}

@Test func manualVocalTempoAndKeyLimits() {
    #expect(Planner.replacementIssue(song(128), song(75), at: 50, into: 20, rate: 1) == "Темпы далеко")
    #expect(Planner.replacementIssue(song(150), song(75), at: 50, into: 20, rate: 1) == nil)
    #expect(Planner.replacementIssue(song(100), song(88.5), at: 50, into: 20, rate: 1) == nil)
    for i in 1...12 {
        var b = song(110, camelot: i)
        for major in [false, true] {
            b.analysis.major = major
            for vocal in [false, true] {
                #expect(abs(Planner.keyShift(song(110, camelot: 11), b, voice: vocal)) <= 1)
            }
        }
    }
}

@Test func oneBassGapCanMoveTheHandoverOnlyOneBar() throws {
    var a = song(120, camelot: 1)
    var b = song(120, camelot: 11)
    a.analysis.waveLow = Array(repeating: 130, count: a.analysis.waveLow.count)
    b.analysis.waveLow = a.analysis.waveLow
    func plan(_ second: MixTrack) throws -> TransitionPlan {
        try #require(Planner.plans(from: a, deck: 0, position: 5, rate: 1, to: second,
                                   style: .voice, door: second.analysis.door(line: 40),
                                   leave: Leave(line: 48, next: 52, replace: true)).first)
    }
    let before = try plan(b)
    let rate = TrackAnalysis.waveRate
    let i = Int((before.arrive + 0.88) * Double(rate)), j = Int((before.arrive + 2.0) * Double(rate))
    b.analysis.waveLow.replaceSubrange(i..<j, with: repeatElement(0, count: j-i))
    let after = try plan(b)
    #expect(after.style == .voice)
    #expect(abs(after.arrive - before.arrive - b.analysis.main.bar) < 0.001)
    #expect(abs(after.enters - before.enters) < 0.001)
    #expect(!after.lanes.contains { $0.param == DJ_KEY })
    #expect(after.lanes.count <= Int(DJ_MAX_LANES))
    #expect(after.lanes.reduce(1) { $0 + $1.points.count } <= Int(DJ_MAX_POINTS))
}
