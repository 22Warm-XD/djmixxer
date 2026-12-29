import Foundation
import MixCore
import Testing
@testable import DJKit

private func t(_ artist: String, _ title: String, version: String? = nil, id: String? = nil, duration: Double = 200, explicit: Bool = false) -> Track {
    Track(source: .yandex(id: id ?? "\(artist)|\(title)|\(version ?? "")", albumID: nil), title: title, version: version, artist: artist, duration: duration, explicit: explicit)
}

/// Выдуманный Яндекс и диск: что нашлось, что скачалось, есть ли связь.
private final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var _disk: Set<String> = [], _asked = 0, _net = true
    var disk: Set<String> { get { lock.withLock { _disk } } set { lock.withLock { _disk = newValue } } }
    var asked: Int { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }
    var net: Bool { get { lock.withLock { _net } } set { lock.withLock { _net = newValue } } }
    var remixes: @Sendable (Track) -> [Track] = { _ in [] }
    var similar: @Sendable (Track) -> [Track] = { _ in [] }
    var broken: @Sendable (Track) -> Bool = { _ in false }
    var tempo: @Sendable (Track) -> Double = { _ in 124 }
    static let shapes = [124.0, 90].reduce(into: [Double: TrackAnalysis]()) { $0[$1] = Analyzer.analyze(makeTrack(bpm: $1, offset: 0.2)) }

    func station(_ seed: UInt64 = 1, finds: RadioStation.Finds = .init()) -> RadioStation {
        RadioStation(.init(
            remixes: { [self] s in asked += 1; guard net else { throw URLError(.notConnectedToInternet) }; return remixes(s) },
            similar: { [self] s in asked += 1; guard net else { throw URLError(.notConnectedToInternet) }; return similar(s) },
            ready: { [self] in disk.contains($0.id) },
            known: { [self] in disk.contains($0.id) ? World.shapes[tempo($0)] : nil },
            prepare: { [self] t in
                if !disk.contains(t.id) {
                    guard net else { throw URLError(.notConnectedToInternet) }
                    guard !broken(t) else { throw DJError("Яндекс отдал только отрывок") }
                    disk.insert(t.id)
                }
                return (World.shapes[tempo(t)]!, t.title.contains("грубая"))
            }), finds: finds, dice: .init(seed))
    }
}

/// Прогнать радио на `n` песен вперёд, как это делает программа.
private func run(_ s: RadioStation, _ mine: [Track], _ n: Int, kinds: Set<Radio.Kind> = Set(Radio.Kind.allCases), online: Bool = true, from: [Track] = [], clean: Bool = false) async -> [Radio.Pick] {
    var past = from, out: [Radio.Pick] = [], skip: Set<String> = []
    for _ in 0..<n {
        let a = await s.next(.init(mine: mine, past: .init(recent: past, skip: skip, clean: clean), kinds: kinds, online: online))
        skip.formUnion(a.failed)
        guard let p = a.pick else { break }
        out.append(p); past.append(p.track)
    }
    return out
}
private func versions(_ s: Track) -> [Track] { [t(s.artist + ", DJ Лис", s.title, version: "DJ Лис Remix"), t(s.artist, "\(s.title) (Club Mix)")] }
private let mine = (0..<40).map { t("Артист\($0 % 17)", "Песенка номер\($0)") }

@Test func remixIsNotTheSameRecording() {
    for x in [t("А", "Медуза", version: "Ayur Tsyrenov Remix"), t("А", "Медуза (Ремикс)"), t("А", "Медуза - DJ X Remix"), t("А", "Медуза", version: "Club Mix"), t("А", "Медуза", version: "DJ X Edit"), t("А", "Медуза Remix"), t("А", "Медуза", version: "Extended Remix")] { #expect(Radio.remixed(x), "\(x.fullTitle)") }
    for x in [t("А", "Медуза"), t("А", "Медуза", version: "Radio Edit"), t("А", "Медуза", version: "Original Mix"), t("А", "Медуза (feat. Б)"), t("А", "Медуза", version: "Extended Mix"), t("А", "Mixed Feelings")] { #expect(!Radio.remixed(x), "\(x.fullTitle)") }
}

@Test func onlyRemixesOfThatSong() {
    let seed = t("Матранг", "Медуза", id: "1")
    let good = [t("Матранг, DJ X", "Медуза", version: "DJ X Remix"), t("MATRANG", "Meduza (Remix)"), t("Матранг", "Медуза - Y Bootleg")]
    let bad = [seed, t("Матранг", "Медуза", version: "Radio Edit"), t("Другой", "Медуза", version: "Remix"), t("Матранг", "Вода", version: "Remix"), t("Матранг", "Медуза", version: "Slowed Remix"), t("Матранг", "Медуза", version: "Karaoke Remix"),
               t("Матранг", "Медуза", version: "Long Remix", duration: 900), t("Матранг, DJ X", "Медуза", version: "DJ X Remix", id: "сборник")]
    #expect(Radio.remixes(of: seed, in: good + bad).map(\.id) == good.map(\.id))
    // Новая версия с другими артистами, хотя слова «ремикс» нет. Та же запись с припиской гостя не считается.
    let hit = t("Руки Вверх!", "Он тебя целует", duration: 243), new = t("Руки Вверх!, ELMAN, MONA", "Он тебя целует", duration: 187)
    #expect(Radio.remixes(of: hit, in: [hit, new, t("Руки Вверх!, Гость", "Он тебя целует", duration: 243), t("Руки Вверх!", "Он тебя целует", id: "сборник", duration: 236), t("Misty", "Он тебя целует")]).map(\.id) == [new.id])
    #expect(Radio.Pick(track: new, kind: .remix, seed: hit.title).why == "новая версия твоей песни")
}

@Test func versionsOfOneSongAreOneSong() {
    let a = t("Матранг", "Медуза")
    for b in [t("Матранг", "Медуза", version: "X Remix"), t("Матранг", "Медуза (Club Mix)"), t("Матранг", "Медуза - X Remix"), t("Матранг", "Медуза Ремикс"), t("Matrang", "Медуза feat. Кто-то")] { #expect(Radio.same(a, b), "\(b.fullTitle)") }
    #expect(!Radio.same(a, t("Матранг", "Вода")) && !Radio.same(t("Сплин", "Зима"), t("Другой", "Зима")))
}

/// Час радио: ничего не повторяется, версии одной песни далеко друг от друга, а ремиксов хватает.
@Test func radioNeverRepeatsItself() async {
    let w = World(); w.remixes = versions; w.similar = { s in (0..<6).map { t("Сосед\($0) \(s.artist)", "Похожая \($0) \(s.title)") } }
    for seed in 1...4 {
        w.disk = []
        let got = await run(w.station(UInt64(seed)), mine, 60)
        #expect(got.count == 60 && Set(got.map(\.id)).count == 60)
        for i in got.indices { for k in 1...10 where i >= k { #expect(!Radio.same(got[i].track, got[i - k].track), "\(got[i].track.fullTitle) и \(got[i - k].track.fullTitle)") } }
        #expect(got[0].kind == .own && got.count { $0.kind == .remix } >= 25 && got.count { $0.kind == .similar } >= 10, "\(Dictionary(grouping: got, by: \.kind).mapValues(\.count))")
        #expect(got.first { $0.kind == .remix }?.why.contains("ремикс на «Песенка") == true)
    }
}

/// Свежая песня уже стоит на деке или в очереди: её ремикс следом не идёт.
@Test func remixDoesNotFollowItsSong() async {
    let w = World(); w.remixes = versions
    for seed in 1...20 {
        let last = mine[seed], got = await run(w.station(UInt64(seed)), Array(mine[seed...(seed + 1)]), 1, kinds: [.remix], from: [last])
        #expect(got.count == 1 && !Radio.same(got[0].track, last))
    }
}

/// Ремиксов нет ни у одной песни: идут сами песни, и радио не замолкает.
@Test func noRemixesStillPlays() async {
    let w = World()
    let got = await run(w.station(), mine, 30, kinds: [.remix])
    #expect(got.count == 30 && got.allSatisfy { $0.kind == .own })
    // Пустые ответы запомнились: про одну песню дважды не спрашиваем.
    #expect(w.asked <= mine.count)
}

/// Песен мало: идём по второму кругу, но одна и та же два раза подряд не звучит.
@Test func smallListGoesAround() async {
    let w = World(); w.remixes = versions
    for n in 2...4 {
        let got = await run(w.station(UInt64(n)), Array(mine.prefix(n)), 40)
        #expect(got.count == 40)
        for i in 1..<got.count { #expect(!Radio.same(got[i].track, got[i - 1].track), "\(n): \(got[i].track.fullTitle)") }
    }
    // Одна песня на всё радио: крутить её по кругу незачем.
    #expect(await run(w.station(), [mine[0]], 5, kinds: [.own]).count == 1)
}

/// Интернет пропал: играет то, что уже скачано, вместе с найденными раньше ремиксами. Ничего лишнего не ждём.
@Test func worksWithoutInternet() async {
    let w = World(); w.remixes = versions
    let s = w.station(), before = await run(s, mine, 24)
    #expect(before.contains { $0.kind == .remix })
    w.net = false
    let saved = w.disk, later = await run(s, mine, 12)
    #expect(later.count == 12 && later.allSatisfy { saved.contains($0.id) } && later.contains { $0.kind == .remix })
    let a = await s.next(.init(mine: mine, past: .init(recent: []), kinds: [.own], online: true))
    #expect(a.offline && a.pick != nil)
    // После перезапуска найденное берётся с диска.
    let kept = try! JSONDecoder().decode(RadioStation.Finds.self, from: JSONEncoder().encode(await s.finds))
    #expect(await run(w.station(9, finds: kept), mine, 12).contains { $0.kind == .remix })
    // Скачанного нет совсем: честный пустой ответ, а не зависание.
    w.disk = []
    let none = await w.station().next(.init(mine: mine, past: .init(recent: []), kinds: Set(Radio.Kind.allCases), online: true))
    #expect(none.pick == nil && none.offline)
}

/// Входа в аккаунт нет: Яндекс не спрашиваем совсем, играют свои файлы.
@Test func worksWithoutAccount() async {
    let w = World(), files = mine.prefix(6)
    w.disk = Set(files.map(\.id))
    let got = await run(w.station(), mine, 6, online: false)
    #expect(got.count == 6 && Set(got.map(\.id)) == w.disk && w.asked == 0)
}

/// Часть песен не открывается: пропускаем и больше к ним не возвращаемся.
@Test func brokenSongsAreSkipped() async {
    let w = World(); w.broken = { $0.id.contains("номер1") || $0.id.contains("номер3") }
    let got = await run(w.station(), mine, 18, kinds: [.own])
    #expect(got.count == 18 && got.allSatisfy { !w.broken($0.track) })
    // Подписка кончилась, не скачивается ничего: играем то, что есть, а человеку говорим почему.
    w.broken = { _ in true }
    let a = await w.station().next(.init(mine: mine, past: .init(recent: []), kinds: Set(Radio.Kind.allCases), online: true))
    #expect(a.pick.map { w.disk.contains($0.id) } == true)
    w.disk = []
    let b = await w.station().next(.init(mine: mine, past: .init(recent: []), kinds: Set(Radio.Kind.allCases), online: true))
    // Песни не виноваты: плохими их не считаем, и через пять минут попробуем снова.
    #expect(b.pick == nil && b.refused && !b.offline && b.trouble?.contains("отрывок") == true && b.failed.isEmpty)
}

/// Из нескольких песен берётся та, что ложится бит в бит на последнюю.
@Test func radioPrefersWhatMixes() async {
    let w = World(); w.tempo = { ["0", "2", "4", "6", "8"].contains(String($0.title.last!)) ? 124 : 90 }
    w.disk = [mine[0].id]
    var hits = 0
    for seed in 1...20 { let g = await run(w.station(UInt64(seed)), mine, 1, kinds: [.own], from: [mine[0]]); if w.tempo(g[0].track) == 124 { hits += 1 }; w.disk = [mine[0].id] }
    #expect(hits >= 17, "\(hits)")
}

@Test func cleanRadio() async {
    let w = World(), list = mine.prefix(5) + [t("Г", "Мат", explicit: true), t("Д", "Тихо грубая")]
    let got = await run(w.station(), Array(list), 5, kinds: [.own], clean: true)
    #expect(Set(got.map(\.id)) == Set(mine.prefix(5).map(\.id)))
}

/// Большая библиотека: песня выбирается быстро.
@Test func hugeLibraryIsFast() {
    let list = (0..<5000).map { t("Артист\($0 % 900)", "Песенка номер\($0)") }, past = Radio.Past(recent: Array(list.prefix(150)))
    var dice = Radio.Dice(3)
    let time = ContinuousClock().measure { #expect(Radio.line(list, after: past, count: 8, again: true, dice: &dice).count == 8) }
    #expect(time < .seconds(2), "\(time)")
}

@Test func pinsKeepOrderAndSurvive() throws {
    let a = Playlist(owner: "1", kind: "3", title: "Дискотека", count: 40), b = Playlist(owner: "1", kind: "likes", title: "Мне нравится", count: 0, isLikes: true), c = Playlist(owner: "2", kind: "3", title: "Чужой", count: 5)
    var p = Pins(); for x in [a, b, c, a] { p.add(x) }
    #expect(p.list == [a, b, c] && p.has(b))
    // Плейлист переименовали: это всё ещё он.
    var new = a; new.title = "Дискотека 2027"
    let known = p.has(new), changed = p.refresh([new]), again = p.refresh([new]), offline = p.refresh([]) // последнее: список не загрузился
    #expect(known && changed && !again && !offline && p.list.count == 3 && p.list[0].title == "Дискотека 2027")
    p.remove(b)
    let root = FileManager.default.temporaryDirectory.appending(path: "pins-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    Store(root: root).save(p, "pins")
    #expect(Store(root: root).load("pins", as: Pins.self) == p)
    #expect(Pins.file(Playlist(owner: "../../etc", kind: "a b/c", title: "", count: 0)) == "pin-______etc-a_b_c")
    #expect(Pins.file(a) != Pins.file(c))
}

/// Настоящий поиск, без входа: находятся ли ремиксы на известные песни. NET=1 swift test --filter findsRealRemixes
@Test(.enabled(if: ProcessInfo.processInfo.environment["NET"] == "1")) func findsRealRemixes() async throws {
    var rich = 0
    for q in ["MATRANG Медуза", "Zivert Life", "Баста Сансара", "Руки Вверх Он тебя целует", "Dua Lipa Levitating"] {
        guard let s = try await Yandex.shared.search(q, as: nil).tracks.first(where: { !Radio.remixed($0) }) else { continue }
        let r = try await Yandex.shared.remixes(of: s, as: nil)
        print("\(s.artist) — \(s.fullTitle):", r.prefix(6).map { "\($0.artist) — \($0.fullTitle)" })
        if !r.isEmpty { rich += 1 }
        let near = try await Yandex.shared.alike(s, as: nil)
        print("   похожие:", near.prefix(5).map { "\($0.artist) — \($0.title)" })
        #expect(r.allSatisfy { Radio.same($0, s) })
    }
    #expect(rich >= 4, "\(rich)")
}
