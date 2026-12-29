import Foundation
import MixCore
import Testing
@testable import DJKit

@Test func readsLyrics() {
    let l = Lyrics(lrc: "[00:10.50]Первая строчка\n[00:14.00]Припев поём вместе\n[00:18.00]\n[00:40.00]Припев поём вместе\n")
    #expect(l.synced && l.lines.count == 4)
    #expect(l.lines[1].hook && !l.lines[0].hook)
    #expect(l.index(at: 15) == 1)
    #expect(l.vocals.count == 2 && l.vocals[0].lowerBound == 10.5)
    #expect(!Lyrics.isRude("дай мне хлеба, тебя люблю, рубля не жалко, оскорблять"))
    #expect(Lyrics.isRude("what the fuck"))
}

@Test func plannerAvoidsTwoVoices() {
    let a = Analyzer.analyze(makeTrack(bpm: 120, offset: 0.2)), b = Analyzer.analyze(makeTrack(bpm: 121, offset: 0.2))
    let busy = MixTrack(analysis: a, vocals: [0...a.duration]), voiceAtStart = MixTrack(analysis: b, vocals: [0...200])
    let clean = Planner.plans(from: .init(analysis: a), deck: 0, position: 20, rate: 1, to: .init(analysis: b), style: .smooth)[0]
    let clash = Planner.plans(from: busy, deck: 0, position: 20, rate: 1, to: voiceAtStart, style: .smooth)[0]
    #expect(clash.score < clean.score - 0.8)
    // Когда поют оба, а голоса не отделены, второй до своей строчки почти не слышен.
    let auto = Planner.plans(from: busy, deck: 0, position: 20, rate: 1, to: voiceAtStart)[0]
    do {
        let mid = auto.lanes.first { $0.toDeck && $0.param == DJ_MID }!, fader = auto.lanes.first { $0.toDeck && $0.param == DJ_FADER }!
        #expect(mid.value(at: auto.drop - auto.beat * 4) * fader.value(at: auto.drop - auto.beat * 4) < 0.5)
    }
}

@Test func differentTemposDoNotBlend() {
    let a = Analyzer.analyze(makeTrack(bpm: 128, offset: 0.2)), b = Analyzer.analyze(makeTrack(bpm: 100, offset: 0.2))
    #expect(Planner.meet(a.main, rate: 1, b.main) == nil)
    let p = Planner.plans(from: .init(analysis: a), deck: 0, position: 20, rate: 1, to: .init(analysis: b))
    #expect(p.allSatisfy { $0.style == .smooth && !$0.beatMatched && $0.drums == nil })
}

/// Настоящий сервер. Без входа, поэтому только поиск и вход до ввода кода.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NET"] == "1")) func yandexAnswers() async throws {
    let r = try await Yandex.shared.search("новый год к нам мчится", as: nil)
    #expect(r.tracks.count > 5)
    print(r.tracks.prefix(4).map { "\($0.artist) — \($0.fullTitle) \($0.explicit) \($0.color ?? "-")" }, r.playlists.count)
    #expect(!(await Yandex.shared.suggest("новый г")).isEmpty)
    let album = try await Yandex.shared.open(link: "https://music.yandex.ru/album/6007901", as: nil)
    #expect((album?.count ?? 0) > 50)
    // Искали артиста: первыми идут его песни, а не однофамильцы.
    let macan = try await Yandex.shared.search("macan", as: nil)
    print("артисты", macan.artists.prefix(3).map { "\($0.name) \($0.count)" }, macan.tracks.prefix(5).map { "\($0.artist) — \($0.title)" })
    #expect(macan.artists.first?.name == "MACAN" && macan.tracks.prefix(10).allSatisfy { $0.artist.contains("MACAN") })
    #expect(try await Yandex.shared.artist(macan.artists[0].id, as: nil).count > 50)
    #expect(!(await Yandex.shared.similarArtists(macan.artists[0].id, as: nil)).isEmpty)
    let chart = try await Yandex.shared.chart(.russia, as: nil)
    print("чарт", chart.tracks.prefix(5).map { "\(chart.marks[$0.id]!.place). \($0.artist) — \($0.title)" })
    #expect(chart.tracks.count > 80 && chart.marks[chart.tracks[0].id]?.place == 1)
    let similar = try await Yandex.shared.similar("304187", as: nil)
    print("similar", similar.count)
    let words = await Yandex.shared.openLyrics(Track(source: .file(path: ""), title: "Last Christmas", artist: "Wham!", duration: 263))
    print("lyrics lines", words?.lines.count ?? 0, words?.synced ?? false)
    let code = try await Yandex.shared.startLogin()
    print("login page", code.url, "code length", code.userCode.count)
}

/// Два грубых слова подряд склеиваются в один длинный вырез, и второй проход его не укорачивает.
@Test func longCutStays() {
    let one = Censor.merge([.init(start: 10, end: 11.4, sure: true), .init(start: 11.3, end: 12.6, sure: true)], 60)
    let two = Censor.merge(one + [.init(start: 30, end: 30.5, sure: true)], 60, limit: .infinity)
    #expect(one.count == 1 && two.count == 2 && abs(two[0].end - 12.6) < 0.001)
}

/// Совет ставит выше трек, который ляжет в бит, и не повторяет песни.
@Test func advisesWhatMixesWell() {
    func t(_ id: String, _ title: String, _ artist: String, explicit: Bool = false) -> Track { Track(source: .yandex(id: id, albumID: nil), title: title, artist: artist, duration: 200, explicit: explicit) }
    let now = t("1", "Сейчас", "А"), good = t("2", "Близкий", "Б"), far = t("3", "Далёкий", "В"), again = t("4", "Сейчас (Remix)", "А"), old = t("5", "Был", "Г"), rude = t("6", "Мат", "Д", explicit: true)
    let list = Advisor.candidates([(.similar, [again, far, good, old, rude]), (.chart, [good])], after: now, skip: ["ya-5"], skipSongs: [], cleanOnly: true)
    #expect(Set(list.map(\.id)) == ["ya-2", "ya-3"])
    let cur = MixTrack(analysis: Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2)))
    #expect(list.first { $0.track == good }?.yandex == true)
    let many = Advisor.candidates([(.similar, (0..<40).map { t("y\($0)", "я\($0)", "Я\($0)") }), (.chart, (0..<40).map { t("c\($0)", "ч\($0)", "Ч\($0)") })], after: now, skip: [], skipSongs: [], cleanOnly: false)
    let few = Advisor.short(many)
    #expect(few.count == 24 && few.count(where: \.yandex) == 14)
    let a = Advisor.judge(list.first { $0.track == good }!, current: cur, next: .init(analysis: Analyzer.analyze(makeTrack(bpm: 126, offset: 0.2))))
    let b = Advisor.judge(list.first { $0.track == far }!, current: cur, next: .init(analysis: Analyzer.analyze(makeTrack(bpm: 98, offset: 0.2))))
    #expect(a.score > b.score + 0.3, "\(a) \(b)")
}

@Test func rudeWords() {
    for w in "шалавы шлюха блять бля ебать заебали наебал долбоёб похуй нахуй хуйня хуёвый охуенно схуяли хули пиздец спиздил сука сучка сучара мудак гандон пидорас залупа шмара курва говно жопу дрочила трахнул насрать засранец ссыкло нахер херня охерел чмо отсоси сосать сиськи ублюдок бл*ть cукa бля-бля сука-блять".split(separator: " ") { #expect(Censor.rude(String(w)), "пропустит \(w)") }
    for w in "себе хлеб употребляй рубля небо победа художник хуже тебя учеба корабля сукно погребу оскорблять ребенок кошмар страхуем трахея сразу сравни сражение ссылка россыпь массы херсон херувим херес мандарин мандат команда педикюр скипидар спидометр сосиска сосна соседи сосок минет член тварь дурак хулиган нигер небеса требует лебедь волшебный серебро бляшка сучок сучковатый сучьев чмокнуть говорить шапка шалаш шалун соскучился рассвет ссора срочно скосись-ка love suka".split(separator: " ") { #expect(!Censor.rude(String(w)), "зря вырежет \(w)") }
}
