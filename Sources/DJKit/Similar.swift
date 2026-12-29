import Foundation

/// Похожи ли две песни. Веса подобраны на 223 песнях: за образец взяты списки «похожее» самого Яндекса, проверка шла на песнях,
/// которых подбор не видел. Угадывает в 85 случаях из 100, а по одному темпу и энергии было 60.
public enum Similar {
    static let families = ["rusrap": "rap", "foreignrap": "rap", "ruspop": "pop", "rusestrada": "pop", "house": "dance", "electronics": "dance",
                           "edmgenre": "dance", "trance": "dance", "techno": "dance", "dnb": "dance", "dubstep": "dance", "rusrock": "rock",
                           "alternative": "rock", "local-indie": "indie"]

    /// Русские артисты часто пишут себя латиницей, тогда выдаёт жанр.
    static func russian(_ t: Track) -> Bool { t.genre.map { $0.hasPrefix("rus") || $0 == "local-indie" } == true || (t.title + t.artist).lowercased().contains { ("а"..."я").contains($0) || $0 == "ё" } }

    /// Чем песни отличаются по паспорту: жанр, год и язык. Работает ещё до скачивания.
    private static func passport(_ a: Track, _ b: Track) -> Double {
        // Чего не знаем, то считаем средним и никого за это не наказываем.
        let family = a.genre.flatMap { x in b.genre.map { y in (families[x] ?? x) == (families[y] ?? y) ? 0.0 : 1 } } ?? 0.6
        let years = a.year.flatMap { x in b.year.map { min(20, abs(Double(x - $0))) / 20 } } ?? 0.3
        return 1.7 * family + 1.5 * years + 1.6 * (russian(a) == russian(b) ? 0 : 1)
    }

    /// 0...1 только по паспорту.
    public static func look(_ a: Track, _ b: Track) -> Double { 1 / (1 + exp(passport(a, b) - 1.8)) }

    /// 0...1 по паспорту, темпу и энергии.
    public static func score(_ a: SetItem, _ b: SetItem) -> Double {
        let r = abs(log2(a.analysis.bpm / b.analysis.bpm)), tempo = min(r, abs(r - 1))
        return 1 / (1 + exp(passport(a.track, b.track) + 2.8 * tempo + 0.9 * abs(a.profile.level - b.profile.level) - 2.4))
    }

    /// Похожесть на последние три песни, а не только на ту, что играет: одна случайная песня не уводит вечер в сторону.
    public static func toSet(_ b: SetItem, after past: [SetItem]) -> Double {
        var sum = 0.0, all = 0.0
        for (x, w) in zip(past.suffix(3).reversed(), [0.6, 0.25, 0.15]) { sum += score(x, b) * w; all += w }
        return all > 0 ? sum / all : 0.5
    }
}
