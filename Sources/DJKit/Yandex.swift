import CryptoKit
import Foundation
import Security

public struct Account: Codable, Hashable, Identifiable, Sendable {
    public var id: String   // uid
    public var name: String
    public var hasPlus: Bool
}

public struct Playlist: Codable, Hashable, Identifiable, Sendable {
    public var owner: String
    public var kind: String
    public var title: String
    public var count: Int
    public var cover: String?
    public var isLikes = false
    public init(owner: String, kind: String, title: String, count: Int, cover: String? = nil, isLikes: Bool = false) {
        self.owner = owner; self.kind = kind; self.title = title; self.count = count; self.cover = cover; self.isLikes = isLikes
    }
    public var id: String { "\(owner):\(kind)" }
    /// Полка аккаунта: «Мне нравится», свои, потом чужие с сердечком. Каждый по одному разу.
    static func shelf(_ uid: String, mine: [Playlist], liked: [Playlist]) -> [Playlist] {
        var seen = Set<String>()
        return ([Playlist(owner: uid, kind: "likes", title: "Мне нравится", count: 0, isLikes: true)] + mine + liked).filter { seen.insert($0.id).inserted }
    }
    /// Сколько песен в плейлисте появилось и сколько пропало. Ничего, если список тот же самый и в том же порядке.
    public static func news(_ old: [Track], _ new: [Track]) -> (added: Int, gone: Int)? {
        let a = old.map(\.id), b = new.map(\.id)
        guard a != b else { return nil }
        let was = Set(a), now = Set(b)
        return (now.subtracting(was).count, was.subtracting(now).count)
    }
    public func coverURL(_ size: Int) -> URL? {
        cover.flatMap { URL(string: "https://" + $0.replacingOccurrences(of: "%%", with: "\(size)x\(size)")) }
    }
}

public struct Artist: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var cover: String?
    public var count: Int
    public init(id: String, name: String, cover: String?, count: Int) { self.id = id; self.name = name; self.cover = cover; self.count = count }
    public func coverURL(_ size: Int) -> URL? {
        cover.flatMap { URL(string: "https://" + $0.replacingOccurrences(of: "%%", with: "\(size)x\(size)")) }
    }
}

/// Место в чарте: насколько поднялся (+) или упал (−), новинка или нет.
public struct ChartMark: Hashable, Sendable {
    public var place: Int
    public var shift: Int
    public var isNew: Bool
}

/// Токены лежат в Связке ключей, на диск в открытом виде не попадают.
/// Входы в аккаунты. Лежат в отдельном файле, который может читать только твой пользователь Мака.
/// Связка ключей не подходит: программа без платной подписи Apple после каждой сборки для неё чужая.
public enum TokenVault {
    struct Entry: Codable { var token: String; var account: Account }
    static let service = "djmixxer.yandex"
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "djmixxer/access")

    private static func file(_ uid: String) -> URL { folder.appending(path: uid.filter(\.isNumber) + ".json") }
    static func save(_ token: String, _ account: Account) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let temp = folder.appending(path: UUID().uuidString)
        guard fm.createFile(atPath: temp.path, contents: try JSONEncoder().encode(Entry(token: token, account: account)), attributes: [.posixPermissions: 0o600]) else { throw DJError("Не получилось сохранить вход на диск") }
        _ = try fm.replaceItemAt(file(account.id), withItemAt: temp)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(account.id).path)
        var skip = URLResourceValues(); skip.isExcludedFromBackup = true
        var f = folder; try? f.setResourceValues(skip)
    }
    static func load(_ uid: String) -> String? {
        (try? Data(contentsOf: file(uid))).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }?.token
    }
    static func delete(_ uid: String) {
        try? FileManager.default.removeItem(at: file(uid))
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: uid] as CFDictionary)
    }
    /// Все сохранённые входы.
    public static var accounts: [Account] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }?.account }.sorted { $0.name < $1.name }
    }
}

/// Неофициальный доступ к Яндекс Музыке. Адреса и подписи сверены с открытой библиотекой MarshalX/yandex-music-api.
public actor Yandex {
    public static let shared = Yandex()

    private let base = "https://api.music.yandex.net"
    private let mobile = "YandexMusicAndroid/24023621"
    private let desktop = "YandexMusicDesktopAppWindows/5.95.0"
    private let clientID = "23cabbbdc6cd418abb4b39c32c41195d"
    private let clientSecret = "53bc75238f0c4d08a118e51fe9203300"
    private let session: URLSession
    private var tokens: [String: String] = [:]
    private var cards: [String: ArtistCard] = [:], fans: [String: Int] = [:]

    init() {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.waitsForConnectivity = false
        c.urlCache = nil // плейлист всегда свежий, а не вчерашняя копия
        session = URLSession(configuration: c)
    }

    // MARK: Вход

    public struct DeviceCode: Sendable {
        public var userCode: String
        public var url: URL
        public var expires: Date
        var deviceCode: String
        var interval: Double
    }

    public func startLogin() async throws -> DeviceCode {
        let id = String((0..<10).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
        let j = try await oauth("device/code", ["client_id": clientID, "device_id": id, "device_name": "Mac"])
        guard let user = j["user_code"] as? String, let dev = j["device_code"] as? String else {
            throw DJError("Яндекс не выдал код входа")
        }
        let url = (j["verification_url"] as? String).flatMap(URL.init) ?? URL(string: "https://ya.ru/device")!
        // Страницу открываем в браузере, поэтому пускаем только на адреса Яндекса.
        guard url.scheme == "https", let host = url.host(), host == "ya.ru" || host == "yandex.ru" || host.hasSuffix(".yandex.ru") || host.hasSuffix(".ya.ru") || host.hasSuffix(".yandex.com") else {
            throw DJError("Яндекс вернул странный адрес входа")
        }
        return DeviceCode(userCode: user, url: url, expires: .now + (number(j["expires_in"]) ?? 300),
                          deviceCode: dev, interval: max(2, number(j["interval"]) ?? 5))
    }

    /// Ждёт, пока человек введёт код на странице Яндекса.
    public func finishLogin(_ code: DeviceCode) async throws -> Account {
        while Date.now < code.expires {
            try await Task.sleep(for: .seconds(code.interval))
            do {
                let j = try await oauth("token", ["grant_type": "device_code", "code": code.deviceCode,
                                                  "client_id": clientID, "client_secret": clientSecret])
                guard let token = j["access_token"] as? String else { throw DJError("Яндекс не выдал доступ") }
                return try await register(token)
            } catch let e as OAuthError where e.code == "authorization_pending" || e.code == "slow_down" { continue }
        }
        throw DJError("Код устарел, начни вход заново")
    }

    /// Вход через сайт: страница Яндекса, где можно войти по коду из письма, СМС или паролю.
    public nonisolated var site: URL { URL(string: "https://oauth.yandex.ru/authorize?response_type=token&client_id=\(clientID)")! }

    /// После входа Яндекс возвращает доступ в адресе своей же страницы.
    public nonisolated static func token(in url: URL) -> String? {
        guard url.scheme == "https", let host = url.host(), host == "music.yandex.ru" || host == "oauth.yandex.ru", let f = url.fragment else { return nil }
        return URLComponents(string: "?" + f)?.queryItems?.first { $0.name == "access_token" }?.value
    }
    public func finishSite(_ token: String) async throws -> Account { try await register(token) }

    private func register(_ token: String) async throws -> Account {
        let j = try await call("/account/status", token: token)
        guard let a = j["account"] as? [String: Any], let uid = string(a["uid"]) else { throw DJError("Не удалось узнать аккаунт") }
        let name = (a["displayName"] as? String) ?? (a["fullName"] as? String) ?? (a["login"] as? String) ?? "Аккаунт"
        let plus = (j["plus"] as? [String: Any])?["hasPlus"] as? Bool ?? false
        let account = Account(id: uid, name: name, hasPlus: plus)
        tokens[uid] = token
        try TokenVault.save(token, account)
        return account
    }

    public func logout(_ uid: String) {
        tokens[uid] = nil
        TokenVault.delete(uid)
    }

    private func token(_ uid: String?) -> String? {
        guard let uid else { return nil }
        if let t = tokens[uid] { return t }
        let t = TokenVault.load(uid)
        tokens[uid] = t
        return t
    }

    // MARK: Поиск и плейлисты

    public struct SearchResult: Sendable {
        public var tracks: [Track] = []
        public var playlists: [Playlist] = []
        public var artists: [Artist] = []
        public var marks: [String: ChartMark] = [:]
        public var corrected: String?
        public init(tracks: [Track] = [], playlists: [Playlist] = [], artists: [Artist] = [], marks: [String: ChartMark] = [:], corrected: String? = nil) {
            self.tracks = tracks
            self.playlists = playlists
            self.artists = artists
            self.marks = marks
            self.corrected = corrected
        }
    }

    public func search(_ text: String, as uid: String?) async throws -> SearchResult {
        let j = try await call("/search", ["text": text, "type": "all", "page": "0", "nocorrect": "false", "playlist-in-best": "true"], token: token(uid))
        var r = SearchResult()
        r.tracks = list(j["tracks"], "results").compactMap(track)
        r.playlists = list(j["playlists"], "results").compactMap(playlist)
        r.artists = Array(list(j["artists"], "results").compactMap(artist).filter { $0.count > 0 }.prefix(8))
        if j["misspellCorrected"] as? Bool == true { r.corrected = j["text"] as? String }
        // Искали артиста: его песни важнее чужих треков с таким же названием.
        let best = (j["best"] as? [String: Any])?["type"] as? String
        if let a = r.artists.first, best == "artist" || plain(a.name) == plain(text) {
            let own = (try? await self.artist(a.id, limit: 30, as: uid)) ?? []
            let seen = Set(own.map(\.id))
            r.tracks = own + r.tracks.filter { !seen.contains($0.id) }
        }
        return r
    }

    /// Только песни, без артистов и плейлистов: для сборки чартов.
    func tracks(named text: String, as uid: String?) async throws -> [Track] {
        let j = try await call("/search", ["text": text, "type": "track", "page": "0"], token: token(uid))
        return list(j["tracks"], "results").compactMap(track)
    }

    private func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Песни артиста, самые популярные сначала.
    public func artist(_ id: String, limit: Int = 100, as uid: String?) async throws -> [Track] {
        guard id.allSatisfy(\.isNumber) else { return [] }
        let j = try await call("/artists/\(id)/tracks", ["page": "0", "page-size": String(limit)], token: token(uid))
        return (j["tracks"] as? [[String: Any]] ?? []).compactMap(track)
    }

    public func similarArtists(_ id: String, as uid: String?) async -> [Artist] {
        guard id.allSatisfy(\.isNumber), let j = try? await call("/artists/\(id)/brief-info", token: token(uid)) else { return [] }
        return (j["similarArtists"] as? [[String: Any]] ?? []).compactMap(artist)
    }

    /// Что известно об артисте: сколько у него поклонников, что у него слушают чаще всего и кто на него похож.
    public struct ArtistCard: Sendable { public var fans: Int, popular: [Track], kin: [String] }
    public func card(_ id: String, as uid: String?) async -> ArtistCard? {
        if let c = cards[id] { return c }
        guard id.allSatisfy(\.isNumber), let j = try? await call("/artists/\(id)/brief-info", token: token(uid)), let a = j["artist"] as? [String: Any] else { return nil }
        // Полторы тысячи песен и мало поклонников бывает только у тех, кто перепевает чужие хиты.
        let likes = number(a["likesCount"]) ?? 0, songs = number((a["counts"] as? [String: Any])?["tracks"]) ?? 0
        let c = ArtistCard(fans: songs > 600 && likes < songs * 150 ? -1 : Int(likes), popular: (j["popularTracks"] as? [[String: Any]] ?? []).compactMap(track),
                           kin: (j["similarArtists"] as? [[String: Any]] ?? []).compactMap { string($0["id"]) })
        cards[id] = c; fans[id] = c.fans
        if cards.count > 400 { cards.removeAll() }
        return c
    }
    /// Сколько поклонников у каждого артиста. Спрашиваем по три сразу, а ответы помним: за вечер одни и те же артисты приходят десятки раз.
    public func fans(of ids: [String], as uid: String?) async -> [String: Int] {
        await open(Array(Set(ids).filter { fans[$0] == nil }.sorted()), as: uid)
        return fans
    }
    private func open(_ ids: [String], as uid: String?) async {
        var rest = ids[...]
        await withTaskGroup(of: Void.self) { g in
            func more() { if let id = rest.popFirst() { g.addTask { _ = await self.card(id, as: uid) } } }
            for _ in 0..<3 { more() }
            while await g.next() != nil { if Task.isCancelled { break }; more() }
        }
    }
    /// Числа с прошлых запусков.
    public func remember(_ known: [String: Int]) { fans.merge(known) { new, _ in new } }
    /// Известные песни похожих артистов. Яндекс к свежей песне подбирает «похожее», которое слышали десять человек, а тут каждая чем-то знаменита.
    public func kin(_ artistID: String?, as uid: String?) async -> [Track] {
        guard let artistID, let me = await card(artistID, as: uid) else { return [] }
        let near = Array(me.kin.prefix(8))
        await open(near.filter { cards[$0] == nil }, as: uid)
        let lists = near.compactMap { cards[$0] }.filter { $0.fans > 3000 }.map { Array($0.popular.prefix(5)) }
        // По очереди от каждого, чтобы один артист не занял весь список.
        return (0..<5).flatMap { i in lists.compactMap { $0.indices.contains(i) ? $0[i] : nil } } + me.popular.prefix(4)
    }

    public func chart(_ c: Chart, as uid: String?) async throws -> SearchResult {
        let j = try await call("/landing3/chart/\(c.rawValue)", token: token(uid))
        var r = SearchResult()
        for e in list(j["chart"], "tracks") {
            guard let t = (e["track"] as? [String: Any]).flatMap(track) else { continue }
            let m = e["chart"] as? [String: Any]
            r.tracks.append(t)
            r.marks[t.id] = ChartMark(place: Int(number(m?["position"]) ?? Double(r.tracks.count)), shift: Int(number(m?["shift"]) ?? 0), isNew: m?["progress"] as? String == "new")
        }
        return r
    }

    /// «Волна» от трека: что Яндекс поставил бы следом. Работает только со входом.
    /// Яндекс отдаёт по пять штук, поэтому просим несколько раз, каждый раз продолжая с последнего.
    public func wave(_ trackID: String, as uid: String?, rounds: Int = 4) async -> [Track] {
        guard let token = token(uid), trackID.allSatisfy(\.isNumber) else { return [] }
        var found: [Track] = [], seen: Set<String> = [], last = trackID
        for _ in 0..<rounds {
            guard !Task.isCancelled, let j = try? await call("/rotor/station/track:\(trackID)/tracks", ["settings2": "true", "queue": last], token: token) else { break }
            let fresh = (j["sequence"] as? [[String: Any]] ?? []).compactMap { ($0["track"] as? [String: Any]).flatMap(track) }.filter { seen.insert($0.id).inserted }
            guard let end = fresh.last, case .yandex(let id, _) = end.source else { break }
            found += fresh
            last = id
        }
        return found
    }

    public func suggest(_ part: String) async -> [String] {
        guard let j = try? await call("/search/suggest", ["part": part], token: nil) else { return [] }
        return Array((j["suggestions"] as? [String] ?? []).prefix(6))
    }

    public func similar(_ trackID: String, as uid: String?) async throws -> [Track] {
        let j = try await call("/tracks/\(trackID)/similar", token: token(uid))
        return (j["similarTracks"] as? [[String: Any]] ?? []).compactMap(track)
    }

    public func playlists(of uid: String) async throws -> [Playlist] {
        let j = try await call("/users/\(uid)/playlists/list", token: token(uid))
        let mine = (j["items"] as? [[String: Any]] ?? []).compactMap(playlist)
        // Плейлисты друзей и чужие, которым поставили сердечко, Яндекс отдаёт отдельно. Не ответил: свои всё равно покажем.
        let liked = (try? await call("/users/\(uid)/likes/playlists", token: token(uid)))?["items"] as? [[String: Any]] ?? []
        return Playlist.shelf(uid, mine: mine, liked: liked.compactMap { ($0["playlist"] as? [String: Any]).flatMap(playlist) })
    }

    public func tracks(in p: Playlist, as uid: String?) async throws -> [Track] {
        if p.isLikes {
            let j = try await call("/users/\(p.owner)/likes/tracks", token: token(uid))
            let ids = ((j["library"] as? [String: Any])?["tracks"] as? [[String: Any]] ?? []).compactMap { e -> String? in
                guard let id = string(e["id"]) else { return nil }
                return string(e["albumId"]).map { "\(id):\($0)" } ?? id
            }
            return try await tracks(ids, as: uid)
        }
        let path = p.kind == "uuid" ? "/playlist/\(p.owner)" : "/users/\(p.owner)/playlists/\(p.kind)"
        let j = try await call(path, token: token(uid))
        let entries = j["tracks"] as? [[String: Any]] ?? []
        let full = entries.compactMap { ($0["track"] as? [String: Any]).flatMap(track) }
        if full.count >= entries.count / 2 { return full }
        return try await tracks(entries.compactMap { string($0["id"]) }, as: uid)
    }

    /// Ссылка на плейлист или трек из Яндекс Музыки.
    public func open(link: String, as uid: String?) async throws -> [Track]? {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespaces)), let host = url.host(), host.hasPrefix("music.yandex.") else { return nil }
        let p = url.pathComponents.filter { $0 != "/" }
        func safe(_ s: String) -> Bool { s.wholeMatch(of: /[A-Za-z0-9._\-]+/) != nil }
        guard p.allSatisfy(safe) else { return nil }
        if let i = p.firstIndex(of: "track"), i + 1 < p.count { return try await tracks([p[i + 1]], as: uid) }
        if p.count >= 4, p[0] == "users", p[2] == "playlists" {
            return try await tracks(in: Playlist(owner: p[1], kind: p[3], title: "", count: 0), as: uid)
        }
        if p.count >= 2, p[0] == "playlists" { return try await tracks(in: Playlist(owner: p[1], kind: "uuid", title: "", count: 0), as: uid) }
        if p.count >= 2, p[0] == "album" {
            let j = try await call("/albums/\(p[1])/with-tracks", token: token(uid))
            return (j["volumes"] as? [[[String: Any]]] ?? []).flatMap { $0 }.compactMap(track)
        }
        return nil
    }

    private func tracks(_ ids: [String], as uid: String?) async throws -> [Track] {
        var out: [Track] = []
        for start in stride(from: 0, to: ids.count, by: 200) {
            let part = ids[start..<min(ids.count, start + 200)].joined(separator: ",")
            let data = try await raw(base + "/tracks", form: ["track-ids": part, "with-positions": "false"], token: token(uid), client: mobile)
            let j = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            out += (j?["result"] as? [[String: Any]] ?? []).compactMap(track)
        }
        return out
    }

    // MARK: Файл и текст

    /// Скачивает трек во временный файл.
    public func download(_ trackID: String, as uid: String?) async throws -> URL {
        guard let token = token(uid) else { throw DJError("Сначала войди в Яндекс Музыку") }
        var last: Error = DJError("Яндекс не отдал трек")
        for (quality, codecs) in [("hq", ["mp3"]), ("nq", ["mp3"]), ("hq", ["aac-mp4", "mp3"])] {
            do {
                let ts = String(Int(Date.now.timeIntervalSince1970))
                let sign = hmac("\(ts)\(trackID)\(quality)\(codecs.joined())raw", key: "kzqU4XhfCaY6B6JTHODeq5").dropLast()
                let j = try await call("/get-file-info", [
                    "ts": ts, "trackId": trackID, "quality": quality, "codecs": codecs.joined(separator: ","), "transports": "raw", "sign": String(sign),
                ], token: token, client: desktop)
                let info = j["downloadInfo"] as? [String: Any] ?? j
                guard let link = (info["url"] as? String) ?? (info["urls"] as? [String])?.first, let url = URL(string: link), url.scheme == "https" else {
                    throw DJError("Яндекс не дал ссылку на трек")
                }
                let (file, response) = try await session.download(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DJError("Файл трека не скачался") }
                let ext = (info["codec"] as? String)?.contains("mp4") == true ? "m4a" : "mp3"
                let kept = file.deletingPathExtension().appendingPathExtension(ext)
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.moveItem(at: file, to: kept)
                return kept
            } catch { last = error }
            try Task.checkCancellation()
        }
        throw last
    }

    public func lyrics(_ trackID: String, as uid: String?) async -> Lyrics? {
        guard let token = token(uid) else { return nil }
        let ts = String(Int(Date.now.timeIntervalSince1970))
        let sign = hmac("\(trackID)\(ts)", key: "p93jhgh689SBReK6ghtw62")
        for format in ["LRC", "TEXT"] {
            guard let j = try? await call("/tracks/\(trackID)/lyrics", ["format": format, "timeStamp": ts, "sign": sign], token: token),
                  let link = j["downloadUrl"] as? String, let url = URL(string: link), url.scheme == "https",
                  let (data, _) = try? await session.data(from: url), let text = String(data: data, encoding: .utf8), !text.isEmpty else { continue }
            return Lyrics(lrc: text)
        }
        return nil
    }

    /// LRCLIB: бесплатная база текстов с таймкодами.
    public func openLyrics(_ t: Track) async -> Lyrics? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [.init(name: "track_name", value: t.title), .init(name: "artist_name", value: t.artist.components(separatedBy: ", ").first),
                        .init(name: "duration", value: String(Int(t.duration)))]
        // Текст приятен, но трек из-за него ждать не должен.
        guard let (data, r) = try? await session.data(for: URLRequest(url: c.url!, timeoutInterval: 4)) else { return nil }
        let status = (r as? HTTPURLResponse)?.statusCode
        if status == 404 { return Lyrics(lrc: "") } // точно нет, больше не спрашиваем
        guard status == 200, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = (j["syncedLyrics"] as? String) ?? (j["plainLyrics"] as? String), !text.isEmpty else { return nil }
        return Lyrics(lrc: text)
    }

    // MARK: Запросы

    struct OAuthError: Error { var code: String }

    private func oauth(_ path: String, _ form: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://oauth.yandex.ru/\(path)")!)
        r.httpMethod = "POST"
        r.httpBody = encode(form)
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, _) = try await session.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let e = j["error"] as? String {
            if e == "authorization_pending" || e == "slow_down" { throw OAuthError(code: e) }
            throw DJError(e == "access_denied" ? "Вход отменён" : "Яндекс не пустил: \(e)")
        }
        return j
    }

    private func call(_ path: String, _ query: [String: String] = [:], token: String?, client: String? = nil) async throws -> [String: Any] {
        var link = base + path
        if !query.isEmpty { link += "?" + String(data: encode(query), encoding: .utf8)! }
        let data = try await raw(link, form: nil, token: token, client: client ?? mobile)
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DJError("Непонятный ответ Яндекса") }
        if let items = j["result"] as? [Any] { return ["items": items] }
        return j["result"] as? [String: Any] ?? j
    }

    private func raw(_ link: String, form: [String: String]?, token: String?, client: String) async throws -> Data {
        var r = URLRequest(url: URL(string: link)!)
        if let form {
            r.httpMethod = "POST"
            r.httpBody = encode(form)
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        r.setValue(client, forHTTPHeaderField: "X-Yandex-Music-Client")
        r.setValue("ru", forHTTPHeaderField: "Accept-Language")
        if let token { r.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 401: throw DJError("Яндекс не принял вход. Войди в аккаунт заново")
        case 403: throw DJError("Нет доступа: плейлист закрыт или нужна подписка")
        case 404: throw DJError("Не нашлось")
        case 451: throw DJError("Трек недоступен в этой стране")
        default: throw DJError("Яндекс ответил ошибкой \(status)")
        }
    }

    private func encode(_ form: [String: String]) -> Data {
        var ok = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        ok.insert(charactersIn: "-._~")
        return Data(form.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: ok)!)" }.joined(separator: "&").utf8)
    }

    private func hmac(_ s: String, key: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: Data(key.utf8)))).base64EncodedString()
    }

    // MARK: Разбор

    private func string(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        return (v as? NSNumber)?.stringValue
    }
    private func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
    private func list(_ v: Any?, _ key: String) -> [[String: Any]] { (v as? [String: Any])?[key] as? [[String: Any]] ?? [] }

    private func track(_ j: [String: Any]) -> Track? {
        guard let id = string(j["id"]), let title = j["title"] as? String, j["available"] as? Bool ?? true else { return nil }
        let artists = (j["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let album = (j["albums"] as? [[String: Any]])?.first
        // Пометка на альбоме касается всего сборника, верим только пометке самого трека.
        let explicit = j["contentWarning"] as? String == "explicit" || j["explicit"] as? Bool == true
            || (j["disclaimers"] as? [String] ?? []).contains("explicit")
        return Track(
            source: .yandex(id: id, albumID: string(album?["id"])), title: title,
            version: (j["version"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            artist: artists.isEmpty ? "Неизвестный исполнитель" : artists.joined(separator: ", "),
            duration: (number(j["durationMs"]) ?? 0) / 1000,
            cover: (j["coverUri"] as? String) ?? (album?["coverUri"] as? String),
            color: (j["derivedColors"] as? [String: Any])?["accent"] as? String, explicit: explicit,
            artistID: string((j["artists"] as? [[String: Any]])?.first?["id"]),
            genre: album?["genre"] as? String, year: number(album?["year"]).map { Int($0) },
            likes: album?["type"] as? String == "compilation" ? nil : Int(number(album?["likesCount"]) ?? 0),
            artistIDs: (j["artists"] as? [[String: Any]] ?? []).prefix(4).compactMap { string($0["id"]) })
    }

    private func artist(_ j: [String: Any]) -> Artist? {
        guard let id = string(j["id"]), let name = j["name"] as? String else { return nil }
        return Artist(id: id, name: name, cover: (j["cover"] as? [String: Any])?["uri"] as? String,
                      count: Int(number((j["counts"] as? [String: Any])?["tracks"]) ?? 0))
    }

    private func playlist(_ j: [String: Any]) -> Playlist? {
        guard let kind = string(j["kind"]), let title = j["title"] as? String else { return nil }
        let owner = string(j["uid"]) ?? string((j["owner"] as? [String: Any])?["uid"])
        guard let owner else { return nil }
        let cover = j["cover"] as? [String: Any]
        return Playlist(owner: owner, kind: kind, title: title, count: Int(number(j["trackCount"]) ?? 0),
                        cover: (cover?["uri"] as? String) ?? (cover?["itemsUri"] as? [String])?.first ?? (j["ogImage"] as? String))
    }
}
