import Foundation

/// Закреплённые плейлисты: порядок, названия и сохранённые списки песен, чтобы они открывались и без интернета.
public struct Pins: Codable, Sendable, Equatable {
    public private(set) var list: [Playlist] = []
    public init() {}

    public func has(_ p: Playlist) -> Bool { list.contains { $0.id == p.id } }
    /// Новый встаёт вниз, остальные со своих мест не сдвигаются.
    public mutating func add(_ p: Playlist) { if !has(p) { list.append(p) } }
    public mutating func remove(_ p: Playlist) { list.removeAll { $0.id == p.id } }
    /// Плейлист переименовали в Яндексе: обновляем и у себя. Правда, если что-то поменялось.
    public mutating func refresh(_ known: [Playlist]) -> Bool {
        let old = list, by = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        list = list.map { by[$0.id] ?? $0 }
        return old != list
    }

    /// Имя файла со списком песен плейлиста. Владелец и номер приходят из сети, поэтому берём из них только буквы, цифры и тире.
    public static func file(_ p: Playlist) -> String {
        "pin-" + "\(p.owner)-\(p.kind)".map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" }
    }
}
