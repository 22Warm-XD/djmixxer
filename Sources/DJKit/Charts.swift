import Foundation

public enum Chart: String, CaseIterable, Sendable {
    case russia, world, dance, classics
    public var title: String {
        switch self {
        case .russia: "Чарт России"
        case .world: "Чарт мира"
        case .dance: "Танцы мира"
        case .classics: "Хиты дискотек"
        }
    }
    public var symbol: String {
        switch self {
        case .russia: "flame.fill"
        case .world: "globe"
        case .dance: "figure.dance"
        case .classics: "sparkles"
        }
    }
    /// Из каких списков собираем. Чем больше независимых, тем меньше случайного: что слушают, что ищут по звуку и что стоит в готовых подборках.
    var outside: [Yandex.Outside] {
        switch self {
        case .russia: [.apple("ru"), .shazam("top-200/russia")]
        case .world: [.deezer(1174735073), .deezer(6463016644), .shazam("top-200/world"), .shazam("genre/world/pop")]
        case .dance: [.deezer(706093725), .shazam("genre/world/electronic")]
        case .classics: [.deezer(6237312204)]
        }
    }
}

/// Готовый чарт: песни Яндекса и их места.
public struct ChartList: Codable, Sendable {
    public var at: Date
    public var tracks: [Track] = []
    public var places: [Int] = []
    /// Сколько песен было в исходном списке.
    public var total: Int = 0
    /// Насколько песня поднялась или упала и новая ли она, если список это знает.
    public var shifts: [Int]?, fresh: [Bool]?
    /// Все ли песни проверены. Если Яндекс не отвечал, список завтра надо собрать заново.
    public var whole = true
    public var marks: [String: ChartMark] {
        Dictionary(tracks.indices.filter { $0 < places.count }.map { i in
            (tracks[i].id, ChartMark(place: places[i], shift: shifts.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? 0, isNew: fresh.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? false))
        }, uniquingKeysWith: { a, _ in a })
    }
}

public struct ChartEntry: Sendable {
    public var place: Int, artist: String, title: String, duration: Double
    /// Номер песни в Яндексе, если список сам оттуда.
    public var id: String?
    /// В скольких списках песня стоит.
    public var votes = 1
    /// Песню поставил живой составитель подборки, а не счётчик прослушиваний: известность проверять незачем.
    public var picked = false
    public init(place: Int, artist: String, title: String, duration: Double, id: String? = nil) { self.place = place; self.artist = artist; self.title = title; self.duration = duration; self.id = id }

    /// Один чарт из нескольких. Песня, которая есть везде, выше той, что высоко только в одном месте.
    /// На день выхода альбома артист занимает четверть списка, поэтому больше трёх песен каждому не даём. И каверов с караоке тут быть не должно.
    static func merge(_ lists: [[ChartEntry]], perArtist: Int = 3, festive: Int, limit: Int = 100) -> [ChartEntry] {
        var all: [(entry: ChartEntry, score: Double)] = [], index: [String: [Int]] = [:]
        for (n, list) in lists.enumerated() {
            for (i, e) in list.enumerated() {
                let key = plain(e.title), value = 1 / (1 + Double(i) / 25)
                guard !key.isEmpty, !Track(source: .file(path: ""), title: e.title, artist: e.artist, duration: 0).fake else { continue }
                if let k = index[key]?.first(where: { Renown.sameArtist(all[$0].entry.artist, e.artist) }) {
                    // В одном списке песня бывает дважды, это не второй голос.
                    if all[k].entry.last != n { all[k].score += value; all[k].entry.votes += 1; all[k].entry.last = n; all[k].entry.picked = all[k].entry.picked || e.picked }
                    continue
                }
                var e = e; e.last = n
                index[key, default: []].append(all.count); all.append((e, value))
            }
        }
        var stars: [String: Int] = [:], winter = 0, out: [ChartEntry] = []
        for (e, _) in all.sorted(by: { $0.score == $1.score ? $0.entry.place < $1.entry.place : $0.score > $1.score }) where out.count < limit {
            let star = Renown.latin((e.artist.split(separator: #/, | & /#).first.map(String.init) ?? e.artist)).filter { $0.isLetter || $0.isNumber }
            let snow = Track(source: .file(path: ""), title: e.title, artist: e.artist, duration: 0).festive
            guard stars[star, default: 0] < perArtist, !snow || winter < festive else { continue }
            stars[star, default: 0] += 1; if snow { winter += 1 }
            var e = e; e.place = out.count + 1; out.append(e)
        }
        return out
    }
    private var last = -1

    /// Без скобок, знаков и надстрочных точек: «Prada (feat. X)» и «prada» это одно и то же.
    static func plain(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        t = t.replacing(/[\(\[].*?[\)\]]/, with: "").replacing(/\b(feat|ft)\.?\s.*/, with: "")
        return t.filter { $0.isLetter || $0.isNumber }
    }

    static func words(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0 != "the" }
    }

    /// Та же песня того же артиста. Каверы и чужие песни с таким же названием не берём.
    public func best(of found: [Track]) -> Track? {
        // В заграничных списках русские имена и названия написаны латиницей, поэтому сравниваем и так.
        let t = Renown.latin(Self.plain(title)), a = Self.words(Renown.latin(artist))
        guard !t.isEmpty, !a.isEmpty else { return nil }
        // «The Supermen Lovers» и «The Supermen Lovers feat. X» одно и то же, а «Cher» и «Cheryl» нет: сравниваем целыми словами.
        func same(_ name: String) -> Bool { let n = Self.words(Renown.latin(name)); return !n.isEmpty && (n.starts(with: a) || a.starts(with: n)) }
        // Чем меньше, тем лучше: нужный артист первым, без пометок «ремикс» в скобках, та же длина.
        func cost(_ n: Int, _ x: Track) -> Double {
            let first = x.artist.components(separatedBy: ", ")[0]
            let marked = x.title.contains(/[\(\[]/) && !x.title.lowercased().contains(/[\(\[](feat|ft|with)\b/) && !title.contains(/[\(\[]/)
            let changed = x.version?.lowercased().contains(/remix|ремикс|edit|mix|version|версия/) == true && !title.contains(/[\(\[]/)
            // Не каждый список знает длину. Тогда верим порядку Яндекса: сверху то, что слушают.
            return (duration > 0 ? abs(x.duration - duration) : Double(n) * 2) + (same(first) ? 0 : 40) + (marked || changed ? 60 : 0) + (x.fake ? 90 : 0)
        }
        return found.enumerated().filter { Renown.latin(Self.plain($1.title)) == t && $1.artist.components(separatedBy: ", ").contains(where: same) }
            .min { cost($0.offset, $0.element) < cost($1.offset, $1.element) }?.element
    }
}

extension Yandex {
    static func entries(_ data: Data) -> [ChartEntry] {
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (j?["data"] as? [[String: Any]] ?? []).enumerated().compactMap { i, x in
            guard let a = (x["artist"] as? [String: Any])?["name"] as? String, let t = (x["title_short"] ?? x["title"]) as? String else { return nil }
            return ChartEntry(place: i + 1, artist: a, title: t, duration: (x["duration"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    /// Списки, которые открыты всем: ни входа, ни ключа. О человеке туда ничего не уходит.
    enum Outside: Sendable {
        case apple(String), shazam(String), deezer(Int)
        var url: URL? {
            switch self {
            case .apple(let country): URL(string: "https://rss.marketingtools.apple.com/api/v2/\(country)/music/most-played/100/songs.json")
            case .shazam(let place): URL(string: "https://www.shazam.com/services/charts/csv/\(place)")
            case .deezer(let id): URL(string: "https://api.deezer.com/playlist/\(id)/tracks?limit=100")
            }
        }
        func read(_ d: Data) -> [ChartEntry] {
            switch self {
            case .apple: Yandex.apple(d)
            case .shazam: Yandex.shazam(d)
            case .deezer: Yandex.entries(d).map { var e = $0; e.picked = true; return e }
            }
        }
    }
    static func apple(_ data: Data) -> [ChartEntry] {
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return ((j?["feed"] as? [String: Any])?["results"] as? [[String: Any]] ?? []).enumerated().compactMap { i, x in
            guard let a = x["artistName"] as? String, let t = x["name"] as? String else { return nil }
            return ChartEntry(place: i + 1, artist: a, title: t, duration: 0)
        }
    }
    /// Строка вида: 7,"NEXTIME & Даник","КИС Ю". Кавычка внутри названия бывает и удвоена, и просто забыта.
    static func shazam(_ data: Data) -> [ChartEntry] {
        String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            guard let m = line.firstMatch(of: /^(\d+),"(.*?)","(.*)"$/), let n = Int(m.1) else { return nil }
            return ChartEntry(place: n, artist: String(m.2).replacing("\"\"", with: "\""), title: String(m.3).replacing("\"\"", with: "\""), duration: 0)
        }
    }

    /// Собирает чарт из нескольких списков. `step` отдаёт то, что уже нашлось, чтобы список появлялся сразу, а не в конце.
    public func fullChart(_ c: Chart, as uid: String?, step: @Sendable (ChartList) async -> Void) async throws -> ChartList {
        // Наш собственный чарт Яндекса: у его песен уже есть номера, искать их не надо.
        var own: SearchResult?, lists: [[ChartEntry]] = [], known: [String: Track] = [:]
        if c == .russia {
            own = try? await chart(c, as: uid)
            for t in own?.tracks ?? [] { known[t.id] = t }
            if let own { lists.append(own.tracks.enumerated().map { ChartEntry(place: $0 + 1, artist: $1.artist, title: $1.title, duration: $1.duration, id: $1.id) }) }
        }
        lists += await withTaskGroup(of: (Int, [ChartEntry]).self) { g in
            for (i, o) in c.outside.enumerated() { if let url = o.url { g.addTask {
                guard let (d, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10)) else { return (i, []) }
                return (i, o.read(d))
            } } }
            var out: [Int: [ChartEntry]] = [:]; for await (i, l) in g { out[i] = l }
            return out.keys.sorted().map { out[$0]! }
        }
        lists.removeAll(where: \.isEmpty)
        guard !lists.isEmpty else { throw DJError("Чарт сейчас не открылся, попробуй позже") }
        let all = ChartEntry.merge(lists, festive: c == .russia ? 12 : 6)
        var hits: [Int: Track] = [:], silent = 0, done = 0
        for e in all { if let id = e.id { hits[e.place] = known[id] } }
        /// Песни по местам. Места считаем заново: ненайденные и неизвестные выпали.
        func list(_ fans: [String: Int] = [:], whole: Bool = false) -> ChartList {
            var l = ChartList(at: .now, total: all.count, whole: whole && silent == 0), seen: Set<String> = []
            for e in all {
                guard let t = hits[e.place], !t.fake, !seen.contains(t.id), !l.tracks.contains(where: { Track.sameSong($0, t) }) else { continue }
                // Песня есть только в одном списке и невысоко: оставляем, если её артиста хоть кто-то знает.
                if whole, e.votes < 2, !e.picked, e.place > 12, Renown.known(likes: t.likes, fans: t.artistIDs?.compactMap { fans[$0] }.max()) < 0.3 { continue }
                seen.insert(t.id); l.tracks.append(t); l.places.append(l.tracks.count)
            }
            if let marks = own?.marks { l.shifts = l.tracks.map { marks[$0.id]?.shift ?? 0 }; l.fresh = l.tracks.map { marks[$0.id]?.isNew ?? false } }
            return l
        }
        if !hits.isEmpty { await step(list()) }
        // По три запроса сразу: на большее Яндекс отвечает отказом.
        try await withThrowingTaskGroup(of: (Int, Track?, Bool).self) { g in
            var rest = all.filter { $0.id == nil }.makeIterator()
            func more() { if let e = rest.next() { g.addTask { let r = await self.find(e, as: uid); return (e.place, r.track, r.answered) } } }
            for _ in 0..<3 { more() }
            while let (place, t, ok) = try await g.next() {
                try Task.checkCancellation()
                if let t { hits[place] = t }
                if !ok { silent += 1 }
                done += 1
                if done % 8 == 0 { await step(list()) }
                // Яндекс совсем не отвечает: ждать сотню отказов незачем.
                if silent > 12, hits.isEmpty { throw DJError("Яндекс сейчас не отвечает") }
                more()
            }
        }
        let doubt = all.filter { $0.votes < 2 && !$0.picked && $0.place > 12 }.compactMap { hits[$0.place] }.filter { Renown.known(likes: $0.likes, fans: nil) < 0.6 }
        let fans = await fans(of: doubt.flatMap { $0.artistIDs ?? [] }, as: uid)
        try Task.checkCancellation()
        return list(fans, whole: true)
    }

    private func find(_ e: ChartEntry, as uid: String?) async -> (track: Track?, answered: Bool) {
        for k in 0..<3 {
            if Task.isCancelled { return (nil, false) }
            if let found = try? await tracks(named: "\(e.artist) \(e.title)", as: uid) { return (e.best(of: found), true) }
            try? await Task.sleep(for: .milliseconds(600 * (k + 1)))
        }
        return (nil, false)
    }
}
