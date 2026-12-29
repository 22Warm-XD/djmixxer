import Foundation

/// Знают ли песню. Чарты и «похожее» забиты каверами и песнями, которые слушали десять человек, а на танцполе нужны те, что узнают с первых секунд.
public enum Renown {
    /// 0...1. `likes`: сколько людей сохранили альбом с этой песней. `fans`: сколько сохранили артиста.
    /// У кавер-групп поклонников сотни, у неизвестных единицы, у известных артистов десятки тысяч и больше.
    public static func known(likes: Int?, fans: Int?) -> Double {
        // Фабрика каверов: сколько бы людей ни сохранило, песня у неё чужая.
        if let fans, fans < 0 { return 0 }
        func part(_ x: Int, _ low: Double, _ wide: Double) -> Double { min(1, max(0, (log10(Double(x) + 1) - low) / wide)) }
        let album = likes.map { part($0, 2, 2.3) }, artist = fans.map { part($0, 3, 2.3) }
        switch (album, artist) {
        case let (a?, b?): return 0.45 * a + 0.55 * b
        case let (a?, nil): return 0.9 * a
        case let (nil, b?): return 0.9 * b
        default: return 0.3
        }
    }
    /// Ниже этого песню на вечере почти никто не узнает.
    public static let stranger = 0.2

    /// Русские буквы латиницей: «Баста» и «Basta», «Татьяна Буланова» и «Tatiana Bulanova» это одни и те же люди.
    static func latin(_ s: String) -> String {
        let t: [Character: String] = ["а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sch", "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya"]
        return s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).map { t[$0] ?? String($0) }.joined()
    }
    /// Есть ли среди исполнителей хоть один общий.
    static func sameArtist(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> Set<String> { Set(latin(s).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 && $0 != "the" && $0 != "feat" && $0 != "and" }.map { String($0.prefix(4)) }) }
        let x = words(a), y = words(b)
        return x.isEmpty || y.isEmpty ? latin(a) == latin(b) : !x.isDisjoint(with: y)
    }
}

extension Track {
    /// Кавер, караоке, минусовка или ускоренная версия. Узнать такое можно по названию.
    public var fake: Bool {
        let name = title.lowercased(), mark = ((version ?? "") + " " + title.matches(of: /[\(\[](.*?)[\)\]]/).map { String($0.1) }.joined(separator: " ")).lowercased(), who = artist.lowercased()
        return (name + " " + mark).contains(/karaoke|караоке|минусовка|backing track|originally performed|in the style of|made famous|tribute|nightcore|sped ?up|speed ?up|slowed|ringtone|рингтон|lullaby/)
            || mark.contains(/\bcover\b|кавер|instrumental|инструментал|\b8d\b|acoustic|акустик|a ?cappella|акапелла|piano|\blive\b|концерт/)
            || who.contains(/karaoke|караоке|tribute|hit singers|countdown singers|cover (band|hits|team|crew|nation)|kidz bop|workout|backing|playback|sing ?along|lullaby|music makers|hits? (crew|band|machine|factory|masters)|party (band|hits|crew)|top 40|vox freaks|pop order|90s forever|generation dj|soundalike|кавер/)
    }

    /// Название по словам, без скобок. Сравнений бывают тысячи подряд, поэтому простым проходом: регулярное выражение тут в десятки раз медленнее.
    static func bare(_ s: String) -> [String] {
        let text = Array(s.lowercased())
        var out: [String] = [], word = "", i = 0
        while i < text.count {
            let c = text[i]
            if c == "(" || c == "[", let end = text[(i + 1)...].firstIndex(where: { $0 == ")" || $0 == "]" }) { i = end + 1; continue }
            if c.isLetter || c.isNumber { word.append(c == "ё" ? "е" : c) } else if !word.isEmpty { out.append(word); word = "" }
            i += 1
        }
        if !word.isEmpty { out.append(word) }
        return out
    }
    /// Одна и та же песня у разных исполнителей: «Be My Lover» и «Wanna Be My Lover». Второй раз за вечер её ставить незачем.
    public static func sameSong(_ a: Track, _ b: Track) -> Bool {
        let x = bare(a.title), y = bare(b.title)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y { return x.joined().count > 5 || Renown.sameArtist(a.artist, b.artist) }
        let (short, long) = x.count <= y.count ? (Set(x), Set(y)) : (Set(y), Set(x))
        return short.count >= 3 && short.joined().count >= 8 && short.isSubset(of: long) && long.count - short.count <= 1
    }

    /// Новогодняя или рождественская. На новогоднем вечере такие нужны, но не сплошняком.
    public var festive: Bool {
        (title + " " + (version ?? "")).lowercased().contains(/christmas|xmas|x-mas|santa|jingle|mistletoe|rudolph|let it snow|sleigh|noel|navidad|merry|holiday|reindeer|snowman|winter wonderland|silent night|bethlehem|drummer boy|auld lang|frosty|новогод|нов(ый|ым|ого) год|рождеств|елочк|ёлочк|дед мороз|снегуроч|белые кони|три белых коня|январская вьюга|new year|saint nick|deck the hall|kalikimaka|2000 miles|pretty paper|silver bells|do you hear what i hear|man with the bag|stay another day|one more sleep|wonderful time of the year|звенит январ|зима-холода/)
    }
}
