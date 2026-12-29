import AVFoundation
import CryptoKit
import Foundation

public struct Track: Codable, Hashable, Identifiable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        case yandex(id: String, albumID: String?)
        case file(path: String)
    }
    public var source: Source
    public var title: String
    public var version: String?
    public var artist: String
    public var duration: Double
    public var cover: String?
    /// Цвет обложки от Яндекса, "#rrggbb".
    public var color: String?
    public var explicit: Bool
    /// Первый исполнитель в Яндексе: по нему открывается карточка артиста.
    public var artistID: String?
    /// Жанр и год по Яндексу: по ним видно похожие песни ещё до скачивания.
    public var genre: String?
    public var year: Int?
    /// Сколько людей сохранили альбом с этой песней. У сборников это ни о чём не говорит, там пусто.
    public var likes: Int?
    /// Все исполнители по порядку, для них же узнаём число поклонников.
    public var artistIDs: [String]?

    public init(source: Source, title: String, version: String? = nil, artist: String, duration: Double,
                cover: String? = nil, color: String? = nil, explicit: Bool = false, artistID: String? = nil, genre: String? = nil, year: Int? = nil, likes: Int? = nil, artistIDs: [String]? = nil) {
        self.source = source
        self.title = title
        self.version = version
        self.artist = artist
        self.duration = duration
        self.cover = cover
        self.color = color
        self.explicit = explicit
        self.artistID = artistID
        self.genre = genre
        self.year = year
        self.likes = likes
        self.artistIDs = artistIDs
    }

    public var id: String {
        switch source {
        case .yandex(let id, _): return "ya-\(id)"
        case .file(let path):
            return "file-" + SHA256.hash(data: Data(path.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        }
    }
    public var fullTitle: String { version.map { "\(title) (\($0))" } ?? title }

    public func coverURL(_ size: Int) -> URL? {
        guard let cover else { return nil }
        return URL(string: "https://" + cover.replacingOccurrences(of: "%%", with: "\(size)x\(size)"))
    }

    public static func fromFile(_ url: URL) async -> Track? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 5 else { return nil }
        let meta = (try? await asset.load(.commonMetadata)) ?? []
        func value(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first else { return nil }
            return try? await item.load(.stringValue)
        }
        // Без тегов берём имя файла: «Исполнитель - Название».
        let name = url.deletingPathExtension().lastPathComponent
        let parts = name.components(separatedBy: " - ")
        let title = await value(.commonIdentifierTitle) ?? (parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : name)
        let artist = await value(.commonIdentifierArtist) ?? (parts.count > 1 ? parts[0] : "Мой файл")
        return Track(source: .file(path: url.path), title: title, artist: artist, duration: duration)
    }

    public static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "mp4"]

    public static func scan(_ urls: [URL]) async -> [Track] {
        var files: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = walker?.nextObject() as? URL { if audioExtensions.contains(f.pathExtension.lowercased()) { files.append(f) } }
            } else if audioExtensions.contains(url.pathExtension.lowercased()) {
                files.append(url)
            }
        }
        var out: [Track] = []
        for f in files { if let t = await fromFile(f) { out.append(t) } }
        return out
    }
}

public struct LyricLine: Codable, Hashable, Sendable, Identifiable {
    public var time: Double
    public var text: String
    /// Строчка повторяется в песне: скорее всего, припев.
    public var hook: Bool = false
    public init(time: Double, text: String, hook: Bool = false) { self.time = time; self.text = text; self.hook = hook }
    public var id: Double { time }
    /// Тут играет только музыка.
    public var silent: Bool { text.isEmpty || text == "♪" }
}

public struct Lyrics: Codable, Sendable {
    public var lines: [LyricLine]
    public var synced: Bool
    public var rude: Bool

    public init(lrc: String) {
        var out: [LyricLine] = []
        let stamp = /\[(\d+):(\d+(?:[.,]\d+)?)\]/
        for raw in lrc.split(whereSeparator: \.isNewline) {
            let times = raw.matches(of: stamp)
            guard !times.isEmpty else { continue }
            let text = raw.replacing(stamp, with: "").trimmingCharacters(in: .whitespaces)
            for m in times {
                let sec = Double(m.2.replacingOccurrences(of: ",", with: ".")) ?? 0
                out.append(.init(time: (Double(m.1) ?? 0) * 60 + sec, text: text))
            }
        }
        out.sort { $0.time < $1.time }
        synced = !out.isEmpty
        if out.isEmpty {
            out = lrc.split(whereSeparator: \.isNewline).enumerated().map { .init(time: Double($0.offset), text: String($0.element)) }
        }
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var count: [String: Int] = [:]
        for l in out { count[norm(l.text), default: 0] += 1 }
        for i in out.indices { let k = norm(out[i].text); out[i].hook = k.count > 5 && count[k]! >= 2 }
        lines = out
        rude = out.contains { Lyrics.isRude($0.text) }
    }

    /// Русский мат по тому же словарю, что и вырезание, плюс английский.
    public static func isRude(_ s: String) -> Bool {
        Censor.rudeLine(s) || s.lowercased().contains(/\b(fuck|motherfuck|shit|bitch|nigg)/)
    }

    /// Слова возле перехода: последняя спетая строчка перед уходом или первая после вступления.
    public func near(_ t: Double, start: Bool) -> String {
        if start { return opens(at: t).map { lines[$0].text } ?? "проигрыш" }
        return lines.last { !$0.silent && $0.time < t - 0.5 }?.text ?? "проигрыш"
    }

    /// Какую строчку услышат, если голос откроется в эту секунду: ту, что уже идёт, если впереди больше половины, иначе следующую.
    public func opens(at t: Double) -> Int? {
        let next = lines.indices.first { !lines[$0].silent && lines[$0].time > t - 0.8 }
        guard let now = lines.indices.last(where: { !lines[$0].silent && lines[$0].time <= t - 0.8 }), now + 1 < lines.count else { return next }
        let end = lines[now + 1].time, rest = end - t
        return rest > 1.2 && rest > (end - lines[now].time) * 0.5 ? now : next
    }

    /// Промежутки, где поют.
    public var vocals: [ClosedRange<Double>] {
        guard synced else { return [] }
        var out: [ClosedRange<Double>] = []
        for (i, l) in lines.enumerated() where !l.text.isEmpty && l.text != "♪" {
            let next = i + 1 < lines.count ? lines[i + 1].time : l.time + 5
            let end = max(l.time + 0.2, min(next, l.time + 6))
            if let last = out.last, l.time - last.upperBound < 0.8 { out[out.count - 1] = last.lowerBound...max(end, last.upperBound) }
            else { out.append(l.time...end) }
        }
        return out
    }

    /// Текст, в котором видно мелодию без слов: между строчками стоит «♪», если голос молчит семь секунд и дольше.
    /// `sung` = где голос слышен на самом деле. Без него считаем, что строчку поют секунд шесть.
    public func sheet(sung: [ClosedRange<Double>]?, duration: Double) -> Lyrics {
        guard synced, let first = lines.first else { return self }
        let least = 7.0
        var out = self
        out.lines = first.time >= least && !first.silent ? [.init(time: 0, text: "♪")] : []
        for (i, l) in lines.enumerated() {
            out.lines.append(l)
            let after = i + 1 < lines.count ? lines[i + 1] : nil, next = after?.time ?? duration
            guard !l.silent, after?.silent != true else { continue }
            // Голос обычно слышен чуть раньше времени строчки, поэтому самое начало следующей сюда не берём.
            let end = min(next, max(l.time + 1.5, sung?.last { $0.lowerBound < next - 0.6 && $0.upperBound > l.time }?.upperBound ?? l.time + 6))
            if next - end >= least { out.lines.append(.init(time: end + 0.3, text: "♪")) }
        }
        return out
    }

    /// Номер строчки, которую выбрали по времени. Мелодия могла чуть сдвинуться, когда отделился голос.
    public func row(_ t: Double) -> Int? { lines.lastIndex { $0.time <= t + 0.4 } }
    /// Сколько длится строчка.
    public func length(_ k: Int, _ duration: Double) -> Double { max(0, (k + 1 < lines.count ? lines[k + 1].time : duration) - lines[k].time) }

    public func index(at t: Double) -> Int? {
        guard synced else { return nil }
        return lines.lastIndex { $0.time <= t + 0.15 }
    }
}
