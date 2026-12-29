import CoreAudio
import Foundation
import MixCore
import Testing
@testable import DJKit

/// Звук ядра и отсчёт, с которого началось сведение.
private func listen(_ core: OpaquePointer, _ seconds: Double) -> (sound: [Float], mix: Int) {
    var out = [Float](), l = [Float](repeating: 0, count: 64), r = l, at = -1
    out.reserveCapacity(Int(seconds * mixRate) + 64)
    while out.count < Int(seconds * mixRate) {
        dj_render(core, &l, &r, 64); out += l
        var m = dj_mix_state(); dj_mix_get(core, &m)
        if at < 0, m.phase == 2 { at = out.count - Int((m.elapsed * mixRate).rounded()) }
    }
    return (out, at)
}

/// В наушниках должно быть ровно то, что потом сыграет зал: каждым приёмом, с теми же ручками. И зал от этого не меняется ни на отсчёт.
@Test(arguments: MixStyle.allCases)
func phonesPlayWhatTheHallWill(style: MixStyle) throws {
    func track(_ p: PCM) -> MixTrack { MixTrack(analysis: Analyzer.analyze(p)) }
    func songs() -> (PCM, PCM) { (makeTrack(bpm: 124, offset: 0.2), makeTrack(bpm: 121, offset: 0.35, root: 247)) }
    let one = songs(), a = track(one.0), b = track(one.1)
    var plan = try #require(Planner.plans(from: a, deck: 0, position: 30, rate: 1, to: b, style: style).first)
    // У приёма с голосом голос отделён: старый певец тает, бит новой приходит позже. Копия для наушников обязана взять и голос.
    let sung = style == .voice
    if sung { plan.lanes += [.init(toDeck: false, param: DJ_BEAT, points: [(0, 1), (3, 0)]), .init(toDeck: true, param: DJ_BEAT, points: [(0, 0), (plan.length, 1)])] }
    func hall(_ s: (PCM, PCM)) -> Mixer {
        let m = Mixer(), sizes = [s.0.frames, s.1.frames]
        m.load(s.0, deck: 0, trim: a.analysis.trim); m.load(s.1, deck: 1, trim: b.analysis.trim)
        for (i, x) in [a, b].enumerated() { m.setEchoTime(i, x.analysis.main.beat * 0.75) }
        if sung { for i in 0..<2 {
            let n = sizes[i], v = VoiceTrack(frames: n)
            for k in 0..<n { let x = Int16(4000 * sin(Double(k) * (i == 0 ? 0.05 : 0.08))); v.samples![k] = x; v.samples![n + k] = x }
            m.voice(i, v)
        } }
        m.set(0, DJ_LOW, 0.6); m.seek(0, seconds: 30); m.play(0, true); m.arm(plan)
        return m
    }
    let seconds = plan.exit - 30 + plan.length + 6, lone = hall(songs()), alone = withExtendedLifetime(lone) { listen(lone.core, seconds) }
    let m = hall(one)
    withExtendedLifetime(m) { _ = listen(m.core, 0.1) }
    let take = Phones.Take(plan: plan, start: plan.exit - 8, tempo: 1, knobs: m.deck(0), trims: [a.analysis.trim, b.analysis.trim], echoes: [a, b].map { $0.analysis.main.beat * 0.75 })
    let core = Phones.rehearse(take, m.hold()); m.let()
    defer { dj_destroy(core) }
    let ahead = listen(core, 8 + plan.length + 6), rest = withExtendedLifetime(m) { listen(m.core, seconds - 0.1) }
    #expect(Array(alone.sound.dropFirst(4416).prefix(rest.sound.count)) == Array(rest.sound.prefix(alone.sound.count - 4416)), "зал заиграл иначе")
    #expect(alone.mix > 0 && ahead.mix > 0)
    #expect(abs(Double(ahead.mix) / mixRate - 8) < 0.6, "сведение в наушниках началось на \(Double(ahead.mix) / mixRate)")
    // Громкость по кусочкам в 50 мс от начала сведения и до пяти секунд после.
    let step = Int(mixRate / 20), n = Int((plan.length + 5) * 20)
    var worst: Float = 0, sum: Float = 0, count: Float = 0
    for k in 0..<n {
        let i = alone.mix + k * step, j = ahead.mix + k * step
        guard i + step <= alone.sound.count, j + step <= ahead.sound.count else { break }
        let x = rms(alone.sound[i..<i + step]), y = rms(ahead.sound[j..<j + step])
        guard max(x, y) > 0.01 else { continue }
        let d = abs(20 * log10(max(x, 1e-4) / max(y, 1e-4))); worst = max(worst, d); sum += d; count += 1
    }
    print("наушники", style.rawValue, String(format: "в среднем %.2f дБ, хуже всего %.2f дБ, кусков %.0f, начало на %.2f с", sum / count, worst, count, Double(ahead.mix) / mixRate))
    #expect(count > Float(n) * 0.7)
    #expect(sum / count < 0.5, "в наушниках не то, что в зале")
}

/// Длинное сведение в наушниках короче: вход, прыжок, смена. После прыжка звук тот же, что без него, отсчёт до смены честный.
@Test func phonesSkipTheMiddle() throws {
    func track(_ p: PCM) -> MixTrack { MixTrack(analysis: Analyzer.analyze(p)) }
    let one = makeTrack(bpm: 124, offset: 0.2), two = makeTrack(bpm: 121, offset: 0.35, root: 247), a = track(one), b = track(two)
    var plan = try #require(Planner.plans(from: a, deck: 0, position: 30, rate: 1, to: b, style: .smooth).first)
    plan.length = 20; plan.drop = 17
    let m = Mixer(); m.load(one, deck: 0, trim: 1); m.load(two, deck: 1, trim: 1)
    let take = Phones.Take(plan: plan, start: plan.exit - 3, tempo: 1, knobs: m.deck(0), trims: [1, 1], echoes: [0.3, 0.3]), skip = try #require(take.skip)
    #expect(skip.at == 3 && skip.to == 13 && Phones.Take.wait(plan) == 7)
    let held = m.hold(), cores = (0..<3).map { _ in Phones.rehearse(take, held) }; m.let()
    defer { cores.forEach { dj_destroy($0) } }
    let t0 = Date.now
    #expect(Phones.wind(cores[1], to: skip.to) && Phones.wind(cores[2], to: skip.to))
    print(String(format: "домотать два раза: %.2f с", Date.now.timeIntervalSince(t0)))
    #expect(!Phones.wind(cores[2], to: 1000, while: { false }))
    func line(_ ready: Bool) -> (seconds: Double, sound: [Float], left: [Double], line: Phones.Line) {
        let l = Phones.Line()
        l.exit = plan.exit; l.drop = plan.drop; l.from = Int32(plan.from); l.tail = take.tail; l.limit = 100; l.cut = skip.at; l.back = skip.to
        l.gain.store(Float(1).bitPattern, ordering: .relaxed); l.open.store(true, ordering: .relaxed)
        l.core.store(UInt(bitPattern: cores[0]), ordering: .relaxed)
        if ready { l.spare.store(UInt(bitPattern: cores[1]), ordering: .relaxed) }
        var x = [Float](repeating: 0, count: 512), y = x, all = [Float](), left = [Double]()
        while !l.done.load(ordering: .relaxed), all.count < Int(60 * mixRate) { l.render(&x, &y, 512); all += x; left.append(Double(bitPattern: l.left.load(ordering: .relaxed))) }
        return (Double(all.count) / mixRate, all, left, l)
    }
    let short = line(true)
    #expect(short.line.core.load(ordering: .relaxed) == UInt(bitPattern: cores[1]) && short.line.spare.load(ordering: .relaxed) == UInt(bitPattern: cores[0]))
    let change = Double(short.left.firstIndex { $0 <= 0 } ?? 0) * 512 / mixRate
    print(String(format: "прослушка целиком %.1f с, смена на %.1f с, первый отсчёт %.1f", short.seconds, change, short.left[0]))
    #expect(abs(change - 10) < 1 && abs(short.left[0] - 10) < 0.6 && short.seconds < 17)
    // Отсчёт нигде не скачет, даже на прыжке.
    let ahead = short.left.prefix { $0 > 0 }, jump = zip(ahead, ahead.dropFirst()).map { abs($0 - $1) }.max() ?? 9
    #expect(jump < 0.3, "отсчёт скачет на \(jump) с")
    // Тишина на стыке короче пятой доли секунды.
    var quiet = 0, worst = 0
    for v in short.sound[Int(mixRate)..<Int(9 * mixRate)] { quiet = abs(v) < 0.0005 ? quiet + 1 : 0; worst = max(worst, quiet) }
    #expect(Double(worst) / mixRate < 0.2, "дыра \(Double(worst) / mixRate) с")
    // Второе не успело: сведение идёт подряд до конца.
    let c = Phones.rehearse(take, m.hold()); m.let(); defer { dj_destroy(c) }
    let l = Phones.Line(); l.exit = plan.exit; l.drop = plan.drop; l.from = Int32(plan.from); l.tail = take.tail; l.limit = 100; l.cut = skip.at; l.back = skip.to
    l.open.store(true, ordering: .relaxed); l.core.store(UInt(bitPattern: c), ordering: .relaxed)
    var x = [Float](repeating: 0, count: 512), y = x, n = 0
    while !l.done.load(ordering: .relaxed), n < Int(60 * mixRate) { l.render(&x, &y, 512); n += 512 }
    #expect(Double(n) / mixRate > 23 && l.core.load(ordering: .relaxed) == UInt(bitPattern: c))
}

/// Пока для наушников снимают копию, песни на деках меняют. Старая память не должна пропасть из-под рук.
@Test func heldSongsStayWhileCopied() {
    let m = Mixer()
    func song(_ v: Float) -> PCM { let p = PCM(frames: 44100); for i in 0..<88200 { p.samples![i] = v }; return p }
    m.load(song(0.25), deck: 0, trim: 1); _ = m.renderOffline(seconds: 0.1)
    let h = m.hold()
    for v in 1...5 { m.load(song(Float(v)), deck: 0, trim: 1); _ = m.renderOffline(seconds: 0.1) }
    #expect(h[0].frames == 44100 && (0..<88200).allSatisfy { h[0].song![$0] == 0.25 })
    m.let()
    m.load(song(9), deck: 0, trim: 1); _ = m.renderOffline(seconds: 0.1)
    #expect(m.deck(0).frames == 44100)
}

/// Наушники воткнули или вынули, а зал остаётся в своих колонках.
@Test func hallStaysWhenHeadphonesComeAndGo() {
    typealias Out = Speaker.Out
    let mac = Out(uid: "mac", name: "", kind: .mac), jack = Out(uid: "jack", name: "", kind: .jack), card = Out(uid: "card", name: "", kind: .usb)
    // Играем в карту, воткнули наушники, macOS перекинула звук на них.
    var r = Speaker.Route()
    r.see([mac, card], system: "card", hall: "", at: 0, first: true)
    #expect(r.target([mac, card], system: "card", hall: "") == "card")
    r.see([mac, card, jack], system: "jack", hall: "card", at: 100)
    #expect(r.ignores("jack", [mac, card, jack]) && r.target([mac, card, jack], system: "jack", hall: "card") == "card")
    // Вынули: macOS вернулась не в карту, а в мак. Зал всё равно в карте, и после перезапуска выхода тоже.
    r.see([mac, card], system: "mac", hall: "card", at: 200)
    #expect(r.ignores("mac", [mac, card]) && r.target([mac, card], system: "mac", hall: "card") == "card")
    r.see([mac, card], system: "mac", hall: "card", at: 300)
    #expect(r.target([mac, card], system: "mac", hall: "card") == "card")
    // Карту выдернули: музыка в маке. Человек сам выбрал в системе мак спустя время: слушаемся.
    #expect(r.target([mac], system: "mac", hall: "card") == "mac")
    r.see([mac, card], system: "card", hall: "card", at: 400); r.see([mac, card], system: "mac", hall: "card", at: 500)
    #expect(!r.ignores("mac", [mac, card]))

    // Карта умерла, пока в разъёме наушники: зал играет через мак, а не в наушники.
    var d = Speaker.Route()
    d.see([mac, card, jack], system: "jack", hall: "card", at: 0)
    #expect(d.target([mac, jack], system: "jack", hall: "card") == "mac")
    // Программу перезапустили посреди вечера, в системе выбраны наушники: зал возвращается в карту.
    var again = Speaker.Route(); again.back = "card"
    again.see([mac, card, jack], system: "jack", hall: "", at: 0, first: true)
    #expect(again.target([mac, card, jack], system: "jack", hall: "") == "card")
    again.back = nil
    #expect(again.target([mac, card, jack], system: "jack", hall: "") == "card")
    #expect(again.target([mac, jack], system: "jack", hall: "") == "mac")

    // «Вся музыка в разъём»: играем туда, а когда вынули, разъём снова только для наушников.
    var all = Speaker.Route(); all.see([mac, jack], system: "jack", hall: "mac", at: 0)
    all.mine = false; all.chosen = "jack"
    #expect(all.target([mac, jack], system: "jack", hall: "mac") == "jack")
    all.see([mac], system: "mac", hall: "jack", at: 50)
    #expect(all.mine && all.chosen == nil && all.target([mac], system: "mac", hall: "jack") == "mac")
}

/// Программа перезапустилась посреди вечера или карту воткнули в другое гнездо: музыка всё равно идёт в неё.
@Test func hallRemembersTheCard() {
    typealias Out = Speaker.Out
    let mac = Out(uid: "mac", name: "Мак", kind: .mac), jack = Out(uid: "jack", name: "Разъём", kind: .jack)
    let card = Out(uid: "card:1", name: "PS22 Lite", kind: .usb), moved = Out(uid: "card:2", name: "PS22 Lite", kind: .usb), other = Out(uid: "x", name: "Другая", kind: .usb)
    let pick: [String: Any] = ["uid": "card:1", "name": "PS22 Lite", "jack": false, "at": 0.0]
    // В системе выбран мак, а в программе до перезапуска была карта.
    var r = Speaker.Route(); r.recall(pick, at: 90_000)
    r.see([mac, card], system: "mac", hall: "", at: 0, first: true)
    #expect(r.target([mac, card], system: "mac", hall: "") == "card:1")
    // Та же карта в другом гнезде, чужую с ней не путаем, две одинаковые не угадываем.
    #expect(r.target([mac, moved, other], system: "mac", hall: "") == "card:2")
    #expect(r.target([mac, other], system: "mac", hall: "") == "mac")
    #expect(r.now("card:1", [moved, Out(uid: "card:3", name: "PS22 Lite", kind: .usb)]) == nil)
    // Карты нет: играет мак. Выпала посреди песни и вернулась в другом гнезде: снова она.
    #expect(r.target([mac], system: "mac", hall: "") == "mac")
    var l = Speaker.Route(); l.see([mac, card], system: "card:1", hall: "", at: 0, first: true); l.lost = "card:1"
    l.see([mac, moved], system: "mac", hall: "mac", at: 50)
    #expect(l.target([mac, moved], system: "mac", hall: "mac") == "card:2")

    // Колонки в разъёме мака: после быстрого перезапуска снова туда, на другой день там уже наушники.
    let plug: [String: Any] = ["uid": "jack", "name": "Разъём", "jack": true, "at": 1000.0]
    var j = Speaker.Route(); j.recall(plug, at: 1100); j.see([mac, jack], system: "jack", hall: "", at: 0, first: true)
    #expect(j.target([mac, jack], system: "jack", hall: "") == "jack")
    var late = Speaker.Route(); late.recall(plug, at: 50_000); late.see([mac, jack], system: "jack", hall: "", at: 0, first: true)
    #expect(late.target([mac, jack], system: "jack", hall: "") == "mac")
    // Пока программа была закрыта, колонки вынули. Воткнули наушники: зал в них не уходит.
    var gone = Speaker.Route(); gone.recall(plug, at: 1100); gone.see([mac], system: "mac", hall: "", at: 0, first: true)
    gone.see([mac, jack], system: "jack", hall: "mac", at: 20)
    #expect(gone.target([mac, jack], system: "jack", hall: "mac") == "mac")
}

/// Два настоящих выхода сразу: зал и наушники, оба поддельные и видны только этому тесту. Звук выключен.
/// SPEAKER=1 swift test --filter phonesDoNotTouchTheHall
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPEAKER"] != nil)) func phonesDoNotTouchTheHall() throws {
    let mac = try #require(Speaker.outs().first { $0.kind == .mac }).uid
    func plug(_ name: String, _ uid: String) -> AudioDeviceID {
        var id = AudioDeviceID(0)
        let d: [String: Any] = [kAudioAggregateDeviceNameKey: name, kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
                                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: mac]], kAudioAggregateDeviceMainSubDeviceKey: mac]
        return AudioHardwareCreateAggregateDevice(d as CFDictionary, &id) == noErr ? id : 0
    }
    let hallID = "djmixxer.test." + UUID().uuidString, earID = "djmixxer.test." + UUID().uuidString
    let hall = plug("Колонки", hallID); var ears = plug("Наушники", earID)
    try #require(hall != 0 && ears != 0)
    defer { AudioHardwareDestroyAggregateDevice(hall); if ears != 0 { AudioHardwareDestroyAggregateDevice(ears) } }
    let m = Mixer(), phones = Phones()
    phones.volume = 0; m.setMaster(0)
    for i in 0..<2 { m.load(PCM(frames: Int(mixRate * 60)), deck: i, trim: 1) }
    m.speaker.use(hallID)
    try m.start(); m.play(0, true)
    var last = 0.0, moved = Date.now, hole = 0.0
    func watch(_ seconds: Double, until: () -> Bool = { false }) {
        let t0 = Date.now
        while Date.now.timeIntervalSince(t0) < seconds, !until() {
            let p = m.deck(0).position
            if p != last { last = p; moved = .now }
            hole = max(hole, Date.now.timeIntervalSince(moved)); usleep(2000)
        }
    }
    watch(1.5); hole = 0
    let before = m.sound.restarts
    let plan = TransitionPlan(from: 0, style: .smooth, moment: .soon, exit: 30, entry: 10, entryDelay: 0, length: 2, tempo: 1, tempoGlide: 0, echoTime: 0.3, beat: 0.5, beatMatched: true, lanes: [], score: 0, reasons: [])
    var take = Phones.Take(plan: plan, start: 29, tempo: 1, knobs: m.deck(0), trims: [1, 1], echoes: [0.3, 0.3]); take.tail = 1
    let began = Date.now
    phones.play(take, from: m, to: earID)
    watch(3) { phones.now.stage == .on }
    let wait = Date.now.timeIntervalSince(began)
    #expect(phones.now.stage == .on)
    // Доигрывает и замолкает само: секунда до сведения, две на него и одна после.
    watch(8) { phones.now.stage == .off }
    #expect(phones.now.stage == .off && phones.now.trouble == nil, "само не замолчало")
    // Начали снова и снова: каждый раз с начала, зал этого не замечает.
    for _ in 0..<6 { phones.play(take, from: m, to: earID); watch(0.25) }
    watch(1) { phones.now.stage == .on }
    #expect(phones.now.stage == .on)
    AudioHardwareDestroyAggregateDevice(ears); ears = 0
    watch(3) { phones.now.stage == .off }
    #expect(!phones.sounding, "звук ушёл в другое устройство")
    #expect(phones.now.stage == .off && phones.now.trouble != nil, "наушники вынули, а звук куда-то играет")
    watch(0.5)
    phones.play(take, from: m, to: earID); watch(1)
    #expect(!phones.sounding)
    #expect(phones.now.stage == .off && phones.now.trouble != nil)
    print(String(format: "наушники заиграли через %.2f с, самая долгая остановка зала %.3f с, выход зала открывали заново %d, провалов %d", wait, hole, m.sound.restarts - before, m.sound.gaps))
    #expect(m.sound.name == "Колонки" && m.isRunning && hole < 0.12 && m.sound.restarts == before, "зал сбился")
}
