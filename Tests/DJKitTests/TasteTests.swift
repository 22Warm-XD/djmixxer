import Foundation
import Testing
@testable import DJKit

private func t(_ artist: String, _ title: String, version: String? = nil, id: String? = nil, explicit: Bool = false, genre: String? = nil, year: Int? = nil, likes: Int? = nil, artists: [String]? = nil) -> Track {
    Track(source: .yandex(id: id ?? artist + title, albumID: nil), title: title, version: version, artist: artist, duration: 200, explicit: explicit, genre: genre, year: year, likes: likes, artistIDs: artists)
}

@Test func coversAreSeen() {
    for x in [t("SBI Audio Karaoke", "Believe"), t("The New Pop Order", "Be My Lover"), t("90s Forever", "Be My Lover"), t("Кто-то", "Песня", version: "Karaoke Version"), t("Кто-то", "Песня (Slowed)"), t("Кто-то", "Песня", version: "кавер"),
              t("The Hit Crew", "Vogue"), t("Кто-то", "Песня (Live)")] { #expect(x.fake, "\(x.artist) \(x.fullTitle)") }
    // Настоящие песни с похожими словами.
    for x in [t("Haddaway", "What Is Love"), t("Alive", "Live Your Life"), t("Billy Joel", "Piano Man"), t("Gala", "Freed From Desire", version: "Original Mix"), t("Coldplay", "Viva la Vida"), t("Discover", "Cover Me")] { #expect(!x.fake, "\(x.artist) \(x.fullTitle)") }
}

@Test func sameSongInOtherHands() {
    #expect(Track.sameSong(t("La Bouche", "Be My Lover"), t("Gliese", "Wanna Be My Lover")))
    #expect(Track.sameSong(t("Haddaway", "What Is Love"), t("Кавер", "What Is Love (Remix)")))
    #expect(Track.sameSong(t("ENZRO", "Ты не бойся ночи"), t("Дима Билан", "Ты не бойся ночи")))
    #expect(!Track.sameSong(t("Сплин", "Зима"), t("Другой", "Зима")) && Track.sameSong(t("Баста", "Дом"), t("Basta", "Дом")))
    #expect(!Track.sameSong(t("А", "Love Me"), t("Б", "Love Me Like You Do")))
    #expect(!Track.sameSong(t("А", "(Intro)"), t("Б", "(Outro)")))
}

@Test func knownSongsBeatUnknown() {
    let hit = Renown.known(likes: 21000, fans: 1_190_000), fresh = Renown.known(likes: 14, fans: 42), cover = Renown.known(likes: 5000, fans: -1)
    #expect(hit > 0.9 && fresh < Renown.stranger && cover == 0)
    // Хит на старом сборнике: альбом никто не сохранял, но артиста знают.
    #expect(Renown.known(likes: nil, fans: 200_000) > 0.6)
    let now = t("Нюша", "Выше", genre: "ruspop", year: 2010)
    let list = Advisor.candidates([(.similar, [t("Никто", "Тень", likes: 2, artists: ["1"]), t("Винтаж", "Ева", likes: 9000, artists: ["2"]), t("Pat", "Try Me Out", likes: 90000, artists: ["3"]), t("Караоке", "Ева", version: "караоке", likes: 90000)])],
                                  after: now, skip: [], skipSongs: [], cleanOnly: true, fans: ["1": 40, "2": 300_000, "3": -1])
    #expect(list.map(\.track.title) == ["Ева"] && list[0].known > 0.8)
}

@Test func adviceDoesNotRepeatItself() {
    let now = t("Нюша", "Выше"), a = t("А", "Первая", id: "1"), b = t("Б", "Вторая", id: "2"), start = Date(timeIntervalSince1970: 1_000_000)
    var h = Habits()
    func first(_ at: Date) -> String? { Advisor.candidates([(.kin, [a, b])], after: now, skip: [], skipSongs: [], cleanOnly: false, tired: { h.tired($0, at: at) }).first?.track.title }
    #expect(first(start) == "Первая")
    h.pass([a], at: start); #expect(first(start + 60) == "Вторая")
    // Утром список прошлой ночи уже не мешает.
    #expect(first(start + 7 * 3600) == "Первая")
    h.play(a, at: start); #expect(first(start + 8 * 3600) == "Вторая" && h.tired(a, at: start + 3600) == 1 && h.tired(a, at: start + 31 * 3600) == 0)
    // Кавер на то, что уже звучало, второй раз не советуем.
    let old = Advisor.candidates([(.kin, [t("Gliese", "Wanna Be My Lover"), b])], after: now, skip: [], skipSongs: [], cleanOnly: false, recent: [t("La Bouche", "Be My Lover")])
    #expect(old.map(\.track.title) == ["Вторая"])
}

@Test func adviceShowsWhatFits() {
    func a(_ who: String, _ title: String, _ score: Double, fits: Bool, checked: Bool = true, word: String? = nil) -> Advice {
        var x = Advice(track: t(who, title), score: score, reason: "", checked: checked); x.fits = fits; x.word = word; return x
    }
    let good = (0..<4).map { a("А\($0)", "песня \($0)", 1, fits: true) }
    let rough = a("Р", "резкая", 9, fits: false), linked = a("С", "связка", 1, fits: false, word: "никогда"), later = a("Н", "непроверенная", 1, fits: false, checked: false)
    #expect(Set(Advisor.tidy(good + [rough, linked, later]).map(\.track.title)) == Set(good.map(\.track.title) + ["связка", "непроверенная"]))
    // Ничего лучше нет: показываем то, что есть.
    #expect(Advisor.tidy([good[0], rough]).count == 2)
    #expect(Advisor.tidy((0..<5).map { a("Один", "п\($0)", 1, fits: true) }).count == 2)
}

@Test func chartsAgree() {
    func e(_ n: Int, _ a: String, _ s: String) -> ChartEntry { ChartEntry(place: n, artist: a, title: s, duration: 0) }
    let album = (0..<20).map { e($0 + 1, "MACAN", "альбомная \($0)") }
    let one = album + [e(21, "Дима Билан", "Номер один"), e(22, "Hit Singers", "Vogue")], two = [e(1, "Dima Bilan", "Номер один"), e(2, "Zivert", "GAZ")]
    let all = ChartEntry.merge([one, two], festive: 3)
    // Есть в обоих списках, значит, выше. Имя на другом языке не мешает.
    #expect(all[0].title == "Номер один" && all[0].votes == 2 && all[0].place == 1)
    #expect(all.count { $0.artist == "MACAN" } == 3 && !all.contains { $0.artist == "Hit Singers" } && all.map(\.place) == Array(1...all.count))
    // Одна песня дважды в одном списке это не два голоса.
    #expect(ChartEntry.merge([[e(1, "А", "Б"), e(2, "А", "Б")]], festive: 3).map(\.votes) == [1])
    #expect(ChartEntry.merge([(0..<30).map { e($0 + 1, "Певец \($0)", "Christmas \($0)") }], festive: 6).count == 6)
    let csv = Yandex.shazam(Data("\u{FEFF}\n\"Saturday\"\nRank,Artist,Title\n1,\"NEXTIME & Даник\",\"КИС Ю\"\n2,\"А \"\"Б\"\"\",\"В, Г\"\nмусор\n".utf8))
    #expect(csv.map(\.title) == ["КИС Ю", "В, Г"] && csv[1].artist == "А \"Б\"")
    #expect(Yandex.apple(Data("{\"feed\":{\"results\":[{\"artistName\":\"А\",\"name\":\"Б\"},{}]}}".utf8)).count == 1 && Yandex.apple(Data("мусор".utf8)).isEmpty)
    #expect(ChartEntry(place: 1, artist: "Dima Bilan", title: "Ya tvoy nomer odin", duration: 0).best(of: [t("Дима Билан", "Я твой номер один", version: "Remix"), t("Дима Билан", "Я твой номер один")])?.version == nil)
}

@Test func twinWordsAreFound() {
    func l(_ s: String, _ d: Double = 60) -> [SungLine] { Lyrics(lrc: s).sungLines(d) }
    let a = l("[00:10.00]белый снег никогда\n[00:20.00]и вот меня\n[00:30.00]тёмный лес"), b = l("[00:05.00]Никогда не поздно\n[00:15.00]Меня зовут")
    let found = Twin.find(a, b, until: 40)
    #expect(found.count == 1 && found[0].word == "никогда" && found[0].line == 10 && found[0].next == 20 && found[0].sing == 5 && !found[0].head)
    // «Меня» есть везде, грубые слова не повторяем, а до поздней строчки новой песне ещё далеко.
    #expect(Twin.find(a, b, until: 3).isEmpty && Twin.find(l("[00:10.00]вот сука"), l("[00:10.00]сука вот"), until: 40).isEmpty)
    #expect(Twin.find(l("[00:10.00]белый снег"), l("[00:10.00]белый снег идёт"), until: 40).first?.word == "белый снег")
    #expect(Twin.find([], b, until: 40).isEmpty)
}

/// Быстрое сравнение названий должно решать ровно так же, как правило на регулярном выражении.
@Test func titlesCompareLikeBefore() {
    func rule(_ s: String) -> [String] {
        s.lowercased().replacing(/[\(\[].*?[\)\]]/, with: "").replacing("ё", with: "е").split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    for s in ["", "(", ")", "Ёлка (Remix) [Live] 2", "a(b)c", "Песня (без конца", "[x) y (z]", "((a) b)", "Don’t Stop — 24/7", "  ", "()", "Рок-н-ролл (feat. Ё) ё"] { #expect(Track.bare(s) == rule(s), "\(s)") }
    #expect(Track.sameSong(t("А", "Be My Lover"), t("Б", "Wanna Be My Lover (Radio Edit)")) && !Track.sameSong(t("А", "Be My Lover"), t("Б", "Lover")))
}
