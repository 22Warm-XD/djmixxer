import Foundation
import Testing
@testable import DJKit

private func h(_ t: String, _ a: Double, _ b: Double) -> Censor.Heard { .init(text: t, start: a, end: b) }

/// Слова, которые словарь раньше пропускал: другие приставки, мягкий знак вместо твёрдого, растянутые, с ударением, закрытые значками.
@Test func rudeWordsMore() {
    for w in "дахуй долбаеб долбаёб мудень отьебать разьебал сьебаться сук сучек сри сосии насрёт йобаный заибал пездец пздц мля млять сцука сукин гавно давалка порнуха остоебало недоёбок перехуярил сукаааа бляяяя хуууй пиииздец ах#еть х@й п#здец бл$ть за-е-бал пи-здец ху-й с-сука cyка ниггеры".split(separator: " ") { #expect(Censor.rude(String(w)), "пропустит \(w)") }
    #expect(Censor.rude("ху\u{301}й") && Censor.rude("е\u{301}бать"))
    #expect(Censor.words("иди на х@й, п#здец!") == ["иди", "на", "х@й", "п#здец"])
}

/// Обычные слова, которые похожи на грубые. Звёздочки вместо целого слова у Яндекса обычно про наркотики, это не мат.
@Test func cleanWordsStay() {
    for w in "нигериец нигунам херитейдж сучить сучил блеет приём соседи россия ссора страхует психую штрихует вообще зоопарк йога район майор небеса колеблется учёба свадеб судеб хлебе погребе ошибать прогибал загибать мандат командир мудрец мудро сосулька чай-то скосись-ка кто-либо кое-где э-ге-гей ля-ля бла-бла скажи-ка по-русски *** R&B макбуко_о fuck".split(separator: " ") { #expect(!Censor.rude(String(w)), "зря вырежет \(w)") }
    #expect(Censor.words("***").isEmpty)
    #expect(!Censor.rudeLine("Отвары душистых ****"))
}

/// Где искать: песня без текста на русском проверяется на слух, английская без метки нет.
@Test func whereToLook() {
    func t(_ title: String, genre: String? = nil, explicit: Bool = false) -> Track { Track(source: .yandex(id: "1", albumID: nil), title: title, artist: "X", duration: 200, explicit: explicit, genre: genre) }
    #expect(Censor.worth(t("Зима"), nil) && Censor.worth(t("BMW", genre: "rusrap"), nil) && Censor.worth(t("Song", explicit: true), nil))
    #expect(!Censor.worth(t("Song", genre: "pop"), nil))
    #expect(!Censor.worth(t("Зима"), Lyrics(lrc: "[00:01.00]Зима пришла")))
    #expect(Censor.worth(t("Зима"), Lyrics(lrc: "[00:01.00]Зима, бля, пришла")))
}

/// Ничего не расслышали: место считается по слогам и только по времени, когда голос звучит.
@Test func placeSkipsSilence() {
    let own = ["раз", "два", "сука", "три"]
    let even = Censor.place(own, [:], from: 0, to: 2, pace: 0.4)[0]
    let sung = Censor.place(own, [:], from: 0, to: 2, pace: 0.4, sung: [1...2])[0]
    #expect(even.start < 0.8 && even.end > 1.5 && even.end < 2)
    #expect(sung.start > 1.0 && sung.end > 1.8)
    // Рядом слышно слова: вырез узкий и стоит между ними.
    let near = Censor.place(own, [1: h("два", 1, 1.3), 3: h("три", 1.9, 2.1)], from: 0, to: 3, pace: 0.2)[0]
    #expect(near.start < 1.3 && near.start > 1 && near.end > 1.9 && near.end < 2.2 && near.sure)
}

/// Текст без времени: мат вырезается, только если с двух сторон есть услышанные слова и между ними хватает места.
@Test func untimedText() {
    var a = Censor.Listened()
    a.whole = [h("привет", 10, 10.4), h("меня", 10.4, 10.7), h("любила", 11.2, 11.6), h("вчера", 11.6, 12)]
    let ok = Censor.loose(["Привет, меня сука", "любила вчера"], a, 0.2)
    #expect(ok.count == 1 && ok[0].start < 10.75 && ok[0].end > 11.15)
    a.whole[2] = h("любила", 40, 40.4); a.whole[3] = h("вчера", 40.4, 41)
    #expect(Censor.loose(["Привет, меня сука", "любила вчера"], a, 0.2).isEmpty)
}

/// Услышанное с диска подходит, пока в тексте нет новых строк с матом.
@Test func heardOnce() throws {
    let l = Lyrics(lrc: "[00:01.00]Зима\n[00:05.00]сука зима\n[00:09.00]всё")
    var a = Censor.Listened()
    #expect(!Censor.enough(a, l) && Censor.enough(a, nil))
    a.lines[500] = [h("сука", 5.1, 5.4)]
    let b = try JSONDecoder().decode(Censor.Listened.self, from: JSONEncoder().encode(a))
    #expect(Censor.enough(b, l))
    let s = Censor.decide(b, l, nil, 60)
    #expect(s.count == 1 && abs(s[0].start - 5.04) < 0.01 && abs(s[0].end - 5.46) < 0.01)
    // Пока не слушали, место всё равно есть: по тексту.
    #expect(Censor.draft(l, nil, 60).count == 1)
}

/// Распознавание растянуло «не» на восемь секунд: вырез всё равно остаётся в своей строчке.
@Test func smearedWordDoesNotMoveTheCut() {
    let l = Lyrics(lrc: "[00:24.00]Прощай, мне поебать\n[00:28.00]Прощай\n[00:37.00]Прости, я не знаю")
    var a = Censor.Listened()
    a.whole = [h("не", 27.1, 35.7), h("знаю", 35.7, 36.1)]
    let s = Censor.decide(a, l, nil, 60)
    #expect(s.count == 1 && s[0].start > 23.5 && s[0].end < 28.6, "\(s)")
    #expect(h("сука", 10, 14).tidy.start > 12.8 && h("сука", 10, 10.5).tidy.start == 10)
}

/// Распознавание ставит слова внахлёст, задом наперёд и мимо строчки. Раньше на этом поиск места ронял всю программу.
@Test func crossedWordsDoNotCrash() {
    for t in [1e19, -5, .infinity, .nan] { _ = Censor.key(LyricLine(time: t, text: "сука")) }
    let some = ["я", "не", "сука", "блять", "пошёл", "нахуй", "домой", "меня", "ебать", "ночь"]
    func heard(_ n: Int) -> [Censor.Heard] { (0..<n).map { _ in let a = Double.random(in: -1...14); return .init(text: some.randomElement()!, start: a, end: a + .random(in: -0.6...3)) } }
    for round in 0..<4000 {
        let texts = (0..<4).map { _ in (0..<Int.random(in: 1...7)).map { _ in some.randomElement()! }.joined(separator: " ") }
        var time = 0.0
        let lrc = texts.map { t in time += .random(in: 0...3); return String(format: "[00:%05.2f]", time) + t }.joined(separator: "\n")
        let lyrics = round % 5 == 0 ? Lyrics(lrc: texts.joined(separator: "\n")) : Lyrics(lrc: lrc)
        var h = Censor.Listened()
        h.whole = heard(.random(in: 0...14)); h.pieces = heard(.random(in: 0...14)); h.after = heard(.random(in: 0...4))
        for l in lyrics.lines { h.lines[Censor.key(l)] = heard(.random(in: 0...5)) }
        let map = round % 3 == 0 ? nil : VoiceMap(level: (0..<260).map { _ in Bool.random() ? 255 : 0 }.flatMap { [$0, $0, $0] }.prefix(260).map { UInt8($0) }, loud: -17, sung: 0.3, notes: [])
        for s in Censor.decide(h, lyrics, map, 13) { #expect(s.start >= 0 && s.end <= 13.0001 && s.end > s.start) }
    }
}
