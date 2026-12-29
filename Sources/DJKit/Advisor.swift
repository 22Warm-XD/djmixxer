import Foundation

/// Совет: что поставить следующим и почему.
public struct Advice: Identifiable, Sendable {
    public var track: Track
    public var score: Double
    public var reason: String
    /// Трек уже разобран, и мы точно знаем, как он сведётся.
    public var checked: Bool
    /// Биты совпадут, треки можно накладывать друг на друга.
    public var fits = false
    /// Совет самого Яндекса: похожие треки или его волна.
    public var yandex = false
    /// Слово, которое есть в обеих песнях: на нём можно сделать красивый переход.
    public var word: String?
    /// 0...1: насколько песню знают. Чарт и свой список знают лучше, чем «похожее».
    public var known = 0.4
    public var id: String { track.id }
}

/// Кандидаты приходят из разных мест, каждое место голосует. Потом решает то, как трек ложится на текущий.
public enum Advisor {
    public enum Source: Sendable {
        case similar, wave, playlist, chart, kin
        var yandex: Bool { self == .similar || self == .wave }
    }

    /// Сначала те, чьи биты точно совпадут, потом непроверенные, в конце с другим темпом.
    static func place(_ a: Advice) -> Double { a.score + (a.fits ? 2 : a.checked ? 0 : 1) }

    public static func ordered(_ all: [Advice]) -> [Advice] { all.sorted { place($0) == place($1) ? $0.id < $1.id : place($0) > place($1) } }

    /// Кого показать и проверить: советам Яндекса своё место, чтобы их не вытеснили плейлист и чарт.
    public static func short(_ all: [Advice], yandex: Int = 14, others: Int = 10) -> [Advice] {
        let list = ordered(all)
        let theirs = list.filter(\.yandex).prefix(yandex), ours = list.filter { !$0.yandex }.prefix(others)
        return ordered(Array(theirs) + ours)
    }

    static func weight(_ s: Source, rank: Int) -> Double {
        let fade = 1 / (1 + Double(rank) / 25)
        return switch s { case .playlist: 0.40 * fade; case .similar: 0.42 * fade; case .wave: 0.45 * fade; case .chart: 0.30 * fade; case .kin: 0.45 * fade }
    }

    static func fame(_ s: Source, rank: Int) -> Double {
        switch s { case .chart: max(0.65, 1 - Double(rank) / 150); case .playlist: 0.75; case .wave: 0.4; case .similar: 0.35; case .kin: 0.7 }
    }

    /// Насколько песню знают: место в списке плюс число поклонников, если оно известно.
    static func fame(_ s: Source, rank: Int, _ t: Track, _ fans: [String: Int]) -> Double {
        let base = fame(s, rank: rank), crowd = t.artistIDs?.compactMap { fans[$0] }.max()
        guard t.likes != nil || crowd != nil else { return base }
        let real = Renown.known(likes: t.likes, fans: crowd)
        // Чарту и своему списку верим больше, чем счётчикам: туда песня уже попала.
        return s.yandex ? real : max(base, real)
    }

    /// Что показать: сначала то, что ляжет. С другим темпом только когда больше предложить нечего, и не больше двух песен одного артиста.
    public static func tidy(_ all: [Advice]) -> [Advice] {
        var stars: [String: Int] = [:], out: [Advice] = []
        let list = ordered(all), good = list.count(where: \.fits)
        for a in list {
            let star = a.track.artist.components(separatedBy: ", ")[0].lowercased()
            if a.checked, !a.fits, good >= 4, a.word == nil { continue }
            guard stars[star, default: 0] < 2, !out.contains(where: { Track.sameSong($0.track, a.track) }) else { continue }
            stars[star, default: 0] += 1; out.append(a)
        }
        return out
    }

    /// Одна и та же песня в разных изданиях считается одной.
    public static func songKey(_ t: Track) -> String {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        return plain(t.artist.components(separatedBy: ", ")[0]) + "|" + plain(t.title.components(separatedBy: " (")[0])
    }

    public static func candidates(_ lists: [(Source, [Track])], after current: Track, skip: Set<String>, skipSongs: Set<String>, cleanOnly: Bool, recent: [Track] = [], fans: [String: Int] = [:], tired: (Track) -> Double = { _ in 0 }) -> [Advice] {
        var found: [String: Advice] = [:]
        func star(_ t: Track) -> String { t.artist.components(separatedBy: ", ")[0].lowercased() }
        let own = songKey(current), lead = star(current), before = Set(recent.suffix(3).map(star))
        for (source, list) in lists {
            // Свой список длинный и лежит как попало: вперёд идут песни, похожие на ту, что играет.
            let mine = source == .playlist
            let line = mine ? list.prefix(1000).map { ($0, Similar.look(current, $0)) }.enumerated().sorted { ($0.element.1, -$0.offset) > ($1.element.1, -$1.offset) }.map(\.element.0) : list
            for (rank, t) in line.prefix(120).enumerated() {
                let key = songKey(t)
                // Кавер, караоке или та же песня, что уже звучала, но в чужом исполнении: советовать нечего.
                guard !t.fake || mine, !Track.sameSong(t, current), !recent.contains(where: { Track.sameSong($0, t) }) else { continue }
                let fame = Self.fame(source, rank: rank, t, fans)
                // Яндекс подбирает к свежей песне и то, что слышали десять человек.
                guard fame >= Renown.stranger || mine else { continue }
                guard key != own, !skip.contains(t.id), !skipSongs.contains(key), t.duration > 80, t.duration < 480, !(cleanOnly && (t.explicit || t.title.split(separator: " ").contains { Lyrics.isRude(String($0)) })) else { continue }
                // Похожая по жанру, годам и языку песня важнее места в списке.
                var w = weight(source, rank: rank) + 0.5 * (Similar.look(current, t) - 0.5) - 0.6 * tired(t) - (t.fake ? 0.6 : 0)
                if let old = found[key] { found[key]!.score = old.score + w * 0.7; found[key]!.known = max(old.known, fame); if source.yandex { found[key]!.yandex = true }; continue }
                // Один и тот же артист подряд утомляет.
                if star(t) == lead { w -= 0.5 } else if before.contains(star(t)) { w -= 0.25 }
                let why = switch source { case .similar: "похож на то, что играет"; case .wave: "Яндекс поставил бы следом"; case .playlist: "из открытого списка"; case .chart: "\(rank + 1) место в чарте"; case .kin: "хит похожего артиста" }
                found[key] = Advice(track: t, score: w, reason: why, checked: false, yandex: source.yandex, known: fame)
            }
        }
        return found.values.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
    }

    /// Насколько хорошо трек сводится с текущим и нужен ли он залу именно сейчас.
    /// `past` это уже сыгранное от старых к новым, последняя песня играет сейчас. `progress` это место в вечере, 0...1.
    public static func judge(_ a: Advice, current: MixTrack, next: MixTrack, past: [SetItem] = [], progress: Double = 0.5) -> Advice {
        var out = a
        out.checked = true
        let item = SetItem(track: a.track, analysis: next.analysis, known: a.known)
        // Без истории сравниваем только с тем, что играет.
        let before = past.isEmpty ? [SetItem(track: Track(source: .file(path: ""), title: "", artist: "?", duration: current.analysis.duration), analysis: current.analysis)] : past
        let step = SetPlanner.step(before.last!, item)
        // За повтор артиста кандидат уже оштрафован в `candidates`.
        let (value, why) = SetPlanner.score(item, after: before, progress: progress, artists: false)
        // Темп сошёлся, а песня совсем из другой оперы: первой такую не ставим.
        let alike = past.isEmpty ? 1 : Similar.toSet(item, after: before)
        out.fits = step.good && alike >= 0.3
        out.score += value + 0.4 * (alike - 0.5)
        var reasons = Array(why.prefix(3))
        // Пробуем свести по-настоящему: где выйти, куда войти, не оборвётся ли припев.
        let d = current.analysis.duration
        var current = current, next = next
        // К началу перехода голос обеих песен будет отделён.
        current.stem = Voice.available; next.stem = Voice.available
        let ways = Planner.plans(from: current, deck: 0, position: d * 0.35, rate: 1, to: next)
        if let p = ways.max(by: { $0.score < $1.score }) { out.score += max(-0.5, min(1.6, p.score)) * 0.35 }
        // В обеих песнях есть одно слово, и на нём получается переход: такие пары диджеи ищут специально.
        // Сам переход тут ещё не построить: голос у песни отделят, только когда её поставят.
        if let t = current.twins(with: next, after: d * 0.35).first, t.weight >= 0.6 {
            out.score += 0.5 * t.weight
            out.word = t.word
            reasons = Array(reasons.prefix(2)) + ["общее слово «\(t.word)»"]
        }
        let grid = next.analysis.main
        out.score += (grid.confidence - 0.6) * 0.3
        out.reason = "\(Int(grid.bpm.rounded())) уд/мин · " + reasons.joined(separator: ", ")
        return out
    }
}
