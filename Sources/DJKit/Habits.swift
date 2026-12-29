import Foundation

/// Что уже звучало и что уже советовали. Без этого после каждого запуска советы начинаются с одних и тех же песен.
public struct Habits: Codable, Sendable {
    struct Shown: Codable, Sendable { var times: Int; var at: Date }
    var played: [String: Date] = [:]
    var shown: [String: Shown] = [:]
    public init() {}

    public mutating func play(_ t: Track, at now: Date = .now) {
        let k = Advisor.songKey(t)
        played[k] = now; shown[k] = nil
        if played.count > 600 { played = played.filter { now.timeIntervalSince($0.value) < 30 * 3600 } }
    }
    /// Песни висели наверху советов, а их не взяли.
    public mutating func pass(_ list: [Track], at now: Date = .now) {
        shown = shown.filter { now.timeIntervalSince($0.value.at) < 6 * 3600 }
        for t in list { let k = Advisor.songKey(t); shown[k] = Shown(times: (shown[k]?.times ?? 0) + 1, at: now) }
    }
    /// 0...1: насколько песня приелась. Играла недавно: почти единица, через сутки с небольшим уже свежая.
    public func tired(_ t: Track, at now: Date = .now) -> Double {
        let k = Advisor.songKey(t)
        let old = played[k].map { min(1, max(0, 1 - (now.timeIntervalSince($0) / 3600 - 6) / 24)) } ?? 0
        let seen = shown[k].map { now.timeIntervalSince($0.at) < 6 * 3600 ? min(0.6, 0.2 * Double($0.times)) : 0 } ?? 0
        return max(old, seen)
    }
}
