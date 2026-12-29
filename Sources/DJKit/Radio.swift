import Foundation

/// Радио: бесконечный поток по своим песням. Крутит сами песни, их ремиксы и похожие.
/// Своего плеера у него нет: оно только решает, что поставить в общую очередь следующим.
public enum Radio {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case own, remix, similar
        public var title: String { switch self { case .own: "Мои песни"; case .remix: "Ремиксы"; case .similar: "Похожие" } }
    }

    /// Песня, которую выбрало радио, и из-за какой твоей песни.
    public struct Pick: Codable, Hashable, Identifiable, Sendable {
        public var track: Track, kind: Kind, seed: String?
        public init(track: Track, kind: Kind, seed: String? = nil) { self.track = track; self.kind = kind; self.seed = seed }
        public var id: String { track.id }
        /// Коротко, для очереди: название песни там и так видно.
        public var tag: String { switch kind { case .own: "твоя песня"; case .remix: Radio.remixed(track) ? "ремикс" : "новая версия"; case .similar: "похожая" } }
        public var why: String {
            switch kind {
            case .own: "твоя песня"
            case .remix: Radio.remixed(track) ? seed.map { "ремикс на «\($0)»" } ?? "ремикс" : "новая версия твоей песни"
            case .similar: seed.map { "похожа на «\($0)»" } ?? "похожая"
            }
        }
    }

    /// Сколько песен держим в очереди заранее.
    public static let ahead = 3
    /// Через сколько песен может вернуться другая версия той же песни.
    static let gap = 20

    /// Кости. Своё начальное число нужно только проверкам.
    public struct Dice: RandomNumberGenerator, Sendable {
        var state: UInt64
        public init(_ seed: UInt64 = .random(in: 1 ... .max)) { state = seed }
        public mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: Версии песен

    /// Всё, что сказано о версии: пометка, скобки и хвост после тире.
    static func mark(_ t: Track) -> String {
        var s = (t.version ?? "") + " " + t.title.matches(of: /[\(\[](.*?)[\)\]]/).map { String($0.1) }.joined(separator: " ")
        if let r = t.title.range(of: " - ", options: .backwards) { s += " " + t.title[r.upperBound...] }
        return s.lowercased()
    }
    private static func reworked(_ mark: String) -> Bool {
        if mark.contains(/remix|rmx|ремикс|bootleg|бутлег|mash ?-?up|м[эе]шап|rework|refix|\bflip\b/) { return true }
        // «Club Mix» и «DJ Кто-то Edit» это другая версия, а «Original Mix» и «Radio Edit» та же самая песня.
        return mark.replacing(/\b(original|radio|extended|album|single|clean|explicit|video|full|main|short|long|dj|оригинальн\w+|радио)\s+(mix|edit|version|cut|версия)/, with: "").contains(/\b(mix|edit)\b/)
    }
    public static func remixed(_ t: Track) -> Bool { reworked(mark(t)) || t.title.lowercased().contains(/\b(remix|rmx|ремикс|bootleg|бутлег|mashup|мэшап)\b/) }

    /// Название без пометок о версии: «Медуза (X Remix)», «Медуза - Ремикс» и «Медуза» это одна песня.
    static func root(_ t: Track) -> [String] {
        var s = t.title
        if let r = s.range(of: " - ", options: .backwards), reworked(s[r.upperBound...].lowercased()) { s = String(s[..<r.lowerBound]) }
        let words = Track.bare(s).filter { !["remix", "rmx", "ремикс", "bootleg", "бутлег", "mashup", "мэшап"].contains($0) }
        return Array(words.prefix { $0 != "feat" && $0 != "ft" })
    }

    /// Одна и та же песня в любой версии. Такие рядом не ставим.
    public static func same(_ a: Track, _ b: Track) -> Bool {
        if a.id == b.id || Track.sameSong(a, b) { return true }
        let x = root(a), y = root(b)
        return !x.isEmpty && x == y && (x.joined().count > 5 || Renown.sameArtist(a.artist, b.artist))
    }

    /// Ремиксы именно этой песни из того, что нашёл поиск. Каверы, караоке и чужие песни с таким же названием не годятся.
    /// Русские хиты часто перевыпускают с другими артистами и слово «ремикс» не пишут, поэтому такие версии тоже берём.
    public static func remixes(of seed: Track, in found: [Track]) -> [Track] {
        func people(_ t: Track) -> Set<String> { Set(t.artist.lowercased().components(separatedBy: ", ")) }
        /// По чему видно, что это та же самая запись с другого сборника.
        func sign(_ t: Track) -> String { remixed(t) ? mark(t) : people(t).sorted().joined(separator: ",") }
        let name = root(seed).joined(), band = people(seed)
        var seen: Set<String> = [seed.id], signs: Set<String> = [sign(seed)], out: [Track] = []
        guard !name.isEmpty else { return [] }
        for t in found where (remixed(t) || !people(t).isSubset(of: band) && abs(t.duration - seed.duration) > 5) && !t.fake && lasts(t) && Renown.latin(root(t).joined()) == Renown.latin(name) && Renown.sameArtist(t.artist, seed.artist) {
            // Один и тот же ремикс выпускают на разных сборниках.
            guard seen.insert(t.id).inserted, signs.insert(sign(t)).inserted else { continue }
            out.append(t)
        }
        return out
    }

    static func lasts(_ t: Track) -> Bool { t.duration > 80 && t.duration < 480 }

    // MARK: Что можно поставить

    /// Что уже звучало и стоит в очереди. По этому видно, что повторять нельзя.
    public struct Past: Sendable {
        /// От старых к новым. Последняя это та, после которой встанет новая.
        public var recent: [Track]
        /// Не открылись.
        public var skip: Set<String>
        public var clean: Bool
        /// Насколько песня приелась за прошлые дни, 0...1.
        var tired: @Sendable (Track) -> Double
        var ids: Set<String>, songs: Set<String>
        public init(recent: [Track], skip: Set<String> = [], clean: Bool = false, tired: @escaping @Sendable (Track) -> Double = { _ in 0 }) {
            self.recent = recent; self.skip = skip; self.clean = clean; self.tired = tired
            ids = Set(recent.map(\.id)); songs = Set(recent.map(Advisor.songKey))
        }
        func allows(_ t: Track) -> Bool {
            Radio.lasts(t) && !skip.contains(t.id) && !(clean && (t.explicit || t.title.split(separator: " ").contains { Lyrics.isRude(String($0)) }))
        }
    }

    /// Какие виды пробовать для песни номер `n`, по порядку. Ремиксов больше всего, ради них радио и включают.
    /// Свои песни всегда в конце списка: ремикса может не найтись, а музыка идти должна.
    static func order(_ n: Int, _ allowed: Set<Kind>) -> [Kind] {
        let round = [Kind.own, .remix, .similar, .remix].filter(allowed.contains)
        guard !round.isEmpty else { return [.own] }
        let first = round[n % round.count]
        return [first] + [.remix, .own, .similar].filter { $0 != first && allowed.contains($0) } + (allowed.contains(.own) ? [] : [.own])
    }

    /// Несколько песен из списка, лучшие впереди: ближе по духу к последней, не приелись, другой артист, и немного случая, чтобы вечера не повторялись.
    /// `again`: когда всё уже сыграно, идти по второму кругу, начиная с того, что звучало давнее всего.
    static func line(_ list: [Track], after past: Past, count: Int, again: Bool = false, dice: inout Dice) -> [Track] {
        func star(_ t: Track) -> String { t.artist.components(separatedBy: ", ")[0].lowercased() }
        let last = past.recent.last, stars = past.recent.suffix(3).map(star)
        var able: [(track: Track, value: Double)] = []
        for t in list where past.allows(t) {
            var v = 0.7 * (last.map { Similar.look($0, t) } ?? 0.5) + Double.random(in: 0...0.8, using: &dice) - 0.6 * past.tired(t)
            if past.songs.contains(Advisor.songKey(t)) { v -= 0.5 }
            if stars.last == star(t) { v -= 1 } else if stars.contains(star(t)) { v -= 0.4 }
            able.append((t, v))
        }
        func take(_ from: [Track], _ gap: Int) -> [Track] {
            let near = past.recent.suffix(gap)
            var out: [Track] = []
            for t in from where !out.contains(where: { same($0, t) }) && !near.contains(where: { same($0, t) }) {
                out.append(t)
                if out.count == count { break }
            }
            return out
        }
        let fresh = take(able.filter { !past.ids.contains($0.track.id) }.sorted { $0.value > $1.value }.map(\.track), gap)
        guard fresh.isEmpty, again else { return fresh }
        let at = Dictionary(past.recent.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, b in b })
        let old = able.map(\.track).sorted { (at[$0.id] ?? -1, $0.id) < (at[$1.id] ?? -1, $1.id) }
        for g in [10, 5, 2, 1] { let l = take(old, g); if !l.isEmpty { return l } }
        return []
    }
}

/// Подбирает песни для радио: ищет ремиксы и похожие, помнит найденное и слушает заранее, ляжет ли песня на ту, что играет.
public actor RadioStation {
    /// Что радио умеет делать руками программы. В проверках сюда подставляются выдуманные ответы.
    public struct Ways: Sendable {
        var remixes: @Sendable (Track) async throws -> [Track]
        var similar: @Sendable (Track) async throws -> [Track]
        /// Песня уже на диске, интернет ей не нужен.
        var ready: @Sendable (Track) -> Bool
        /// Готовый разбор с диска.
        var known: @Sendable (Track) -> TrackAnalysis?
        /// Скачать и разобрать. `rude`: в словах мат.
        var prepare: @Sendable (Track) async throws -> (analysis: TrackAnalysis, rude: Bool)
        public init(remixes: @escaping @Sendable (Track) async throws -> [Track], similar: @escaping @Sendable (Track) async throws -> [Track], ready: @escaping @Sendable (Track) -> Bool,
                    known: @escaping @Sendable (Track) -> TrackAnalysis?, prepare: @escaping @Sendable (Track) async throws -> (analysis: TrackAnalysis, rude: Bool)) {
            self.remixes = remixes; self.similar = similar; self.ready = ready; self.known = known; self.prepare = prepare
        }
    }

    public struct Ask: Sendable {
        var mine: [Track], past: Radio.Past, kinds: Set<Radio.Kind>, online: Bool, progress: Double
        /// `online`: есть вход в аккаунт, и новое можно скачивать.
        public init(mine: [Track], past: Radio.Past, kinds: Set<Radio.Kind>, online: Bool, progress: Double = 0.5) { self.mine = mine; self.past = past; self.kinds = kinds; self.online = online; self.progress = progress }
    }

    public struct Answer: Sendable {
        public var pick: Radio.Pick?
        /// Не открылись: второй раз их не берём.
        public var failed: Set<String> = []
        /// Интернета не было.
        public var offline = false
        /// Связь есть, а песни не отдают: например, кончилась подписка.
        public var refused = false
        /// Последняя ошибка словами для человека.
        public var trouble: String?
    }

    /// Что уже находили. Второй раз у Яндекса не спрашиваем, а без интернета берём отсюда.
    public struct Finds: Codable, Sendable {
        struct Found: Codable, Sendable { var at: Date, tracks: [Track] }
        var remix: [String: Found] = [:], alike: [String: Found] = [:]
        public init() {}
        /// Пустой ответ перепроверяем через три дня, полный через две недели.
        static func fresh(_ f: Found, _ now: Date) -> Bool { now.timeIntervalSince(f.at) < (f.tracks.isEmpty ? 3 : 14) * 86400 }
        static func trim(_ d: inout [String: Found], _ most: Int) {
            guard d.count > most else { return }
            for (k, _) in d.sorted(by: { $0.value.at < $1.value.at }).prefix(d.count - most * 4 / 5) { d[k] = nil }
        }
    }

    private let ways: Ways
    private var dice: Radio.Dice, count = 0, lost = Date.distantPast
    /// Когда Яндекс перестал отдавать песни и что он при этом сказал.
    private var shut: (at: Date, why: String?) = (.distantPast, nil)
    /// Сколько песен подряд не скачалось.
    private var missed = 0
    public private(set) var finds: Finds

    public init(_ ways: Ways, finds: Finds = .init(), dice: Radio.Dice = .init()) { self.ways = ways; self.finds = finds; self.dice = dice }

    /// Включили заново или сменили аккаунт: круг начинается со своей песни, а отказы забываем.
    public func restart() { count = 0; lost = .distantPast; shut = (.distantPast, nil); missed = 0 }

    /// Следующая песня. Она уже скачана и разобрана, на деку встанет сразу.
    public func next(_ ask: Ask) async -> Answer {
        var out = Answer()
        let closed = Date.now.timeIntervalSince(shut.at) < 300
        let online = ask.online && Date.now.timeIntervalSince(lost) > 40 && !closed
        if ask.online, closed { out.refused = true; out.trouble = shut.why } else { out.offline = ask.online && !online }
        // Сначала то, чего сегодня ещё не было, потом второй круг. Не вышло с интернетом: то же самое по тому, что лежит на диске.
        for (net, again) in online ? [(true, false), (true, true), (false, false), (false, true)] : [(false, false), (false, true)] {
            for kind in Radio.order(count, ask.kinds) {
                if net, out.offline || out.refused { break }
                let picks = await find(kind, ask, net, again)
                if Task.isCancelled { return out }
                if let p = await choose(picks, ask, &out) { count += 1; out.pick = p; return out }
                if Task.isCancelled { return out }
                if net, Date.now.timeIntervalSince(lost) < 40 { out.offline = true }
                // Пять песен подряд не скачались, хотя связь есть: дело не в песнях. Пять минут не мучаем Яндекс, а сами песни плохими не считаем.
                if net, !out.offline, missed >= 5 { out.refused = true; shut = (.now, out.trouble); missed = 0; out.failed = [] }
            }
        }
        return out
    }

    private func key(_ t: Track) -> String { Advisor.songKey(t) + "|" + Radio.mark(t).filter { $0.isLetter || $0.isNumber } }

    private func find(_ kind: Radio.Kind, _ ask: Ask, _ net: Bool, _ again: Bool) async -> [Radio.Pick] {
        guard kind != .own else {
            let list = net ? ask.mine : ask.mine.filter(ways.ready)
            return Radio.line(list, after: ask.past, count: 4, again: again, dice: &dice).map { .init(track: $0, kind: .own) }
        }
        let mine = Set(ask.mine.map(\.id))
        guard net else {
            // Без интернета: всё, что нашли раньше и успели скачать.
            var from: [String: String] = [:], list: [Track] = []
            for s in ask.mine { for t in (kind == .remix ? finds.remix[key(s)] : finds.alike[s.id])?.tracks ?? [] where from[t.id] == nil && ways.ready(t) { from[t.id] = s.title; list.append(t) } }
            return Radio.line(list, after: ask.past, count: 4, again: again, dice: &dice).map { .init(track: $0, kind: kind, seed: from[$0.id]) }
        }
        // Своя песня могла уже звучать сама, ремиксу на неё это не мешает: рядом они всё равно не встанут.
        var past = ask.past
        past.ids = []
        var out: [Radio.Pick] = []
        for s in Radio.line(ask.mine, after: past, count: 8, again: true, dice: &dice) {
            let old = kind == .remix ? finds.remix[key(s)] : finds.alike[s.id]
            var list = old?.tracks ?? []
            if old.map({ Finds.fresh($0, .now) }) != true {
                do {
                    list = try await kind == .remix ? ways.remixes(s) : ways.similar(s)
                    let f = Finds.Found(at: .now, tracks: Array(list.prefix(kind == .remix ? 6 : 12)))
                    if kind == .remix { finds.remix[key(s)] = f; Finds.trim(&finds.remix, 500) } else { finds.alike[s.id] = f; Finds.trim(&finds.alike, 200) }
                } catch {
                    if Task.isCancelled { return [] }
                    if error is URLError { lost = .now; return out }
                }
            }
            if Task.isCancelled { return [] }
            let sofar = out.map(\.track)
            if let t = Radio.line(list.filter { t in !mine.contains(t.id) && !sofar.contains { Radio.same($0, t) } }, after: ask.past, count: 1, again: again, dice: &dice).first { out.append(.init(track: t, kind: kind, seed: s.title)) }
            if out.count == 3 { break }
        }
        return out
    }

    /// Из нескольких берём первую, которая ляжет на последнюю песню бит в бит. Не легла ни одна: лучшую из них.
    private func choose(_ picks: [Radio.Pick], _ ask: Ask, _ out: inout Answer) async -> Radio.Pick? {
        let past = ask.past.recent.suffix(5).compactMap { t in ways.known(t).map { SetItem(track: t, analysis: $0) } }
        let now = past.last.flatMap { $0.track.id == ask.past.recent.last?.id ? $0 : nil }
        var best: (pick: Radio.Pick, value: Double)?
        // Скачанные сравниваются сразу, поэтому они первые.
        for p in picks.filter({ ways.ready($0.track) }) + picks.filter({ !ways.ready($0.track) }) where !out.failed.contains(p.id) {
            let here = ways.ready(p.track)
            do {
                let got = try await ways.prepare(p.track)
                if !here { missed = 0 }
                if Task.isCancelled { return nil }
                if ask.past.clean, got.rude { out.failed.insert(p.id); continue }
                guard let now else { return p }
                let item = SetItem(track: p.track, analysis: got.analysis)
                if SetPlanner.step(now, item).good { return p }
                let value = SetPlanner.score(item, after: past, progress: ask.progress).value
                if best.map({ value > $0.value }) ?? true { best = (p, value) }
            } catch {
                if Task.isCancelled || error is CancellationError { return nil }
                out.trouble = (error as? URLError) != nil ? nil : error.localizedDescription
                if error is URLError { lost = .now; out.offline = true; break }
                out.failed.insert(p.id)
                if !here { missed += 1 }
            }
        }
        return best?.pick
    }
}

extension Yandex {
    /// Ремиксы на песню. Ищем по названию: отдельного списка версий Яндекс не даёт.
    public func remixes(of t: Track, as uid: String?) async throws -> [Track] {
        let who = t.artist.components(separatedBy: ", ")[0], name = Radio.root(t).joined(separator: " ")
        guard !name.isEmpty, who != "Мой файл", who != "Неизвестный исполнитель" else { return [] }
        var found = Radio.remixes(of: t, in: try await tracks(named: "\(who) \(name) remix", as: uid))
        if found.count < 2, Similar.russian(t) { found = Radio.remixes(of: t, in: found + (try await tracks(named: "\(who) \(name) ремикс", as: uid))) }
        return found
    }

    /// Похожие песни, которые хоть кто-то знает.
    public func alike(_ t: Track, as uid: String?) async throws -> [Track] {
        guard case .yandex(let id, _) = t.source else { return [] }
        let list = try await similar(id, as: uid).filter { !$0.fake }.prefix(14)
        let fans = await fans(of: list.compactMap { $0.artistIDs?.first ?? $0.artistID }, as: uid)
        return list.filter { x in Renown.known(likes: x.likes, fans: x.artistIDs?.compactMap { fans[$0] }.max()) >= Renown.stranger }
    }
}
