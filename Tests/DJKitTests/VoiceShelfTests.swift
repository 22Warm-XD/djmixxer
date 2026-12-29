import Foundation
import Testing
@testable import DJKit

private func noise(_ frames: Int, _ seed: Int) -> VoiceTrack {
    let v = VoiceTrack(frames: frames)
    var x = UInt32(truncatingIfNeeded: seed &* 7919 + 1)
    for i in 0..<frames * 2 { x = x &* 1_664_525 &+ 1_013_904_223; v.samples![i] = i % 5000 < 2500 ? Int16(truncatingIfNeeded: x >> 18) : 0 }
    return v
}
private func same(_ a: VoiceTrack, _ b: VoiceTrack) -> Bool { a.frames == b.frames && memcmp(a.samples!, b.samples!, a.frames * 4) == 0 }

/// Голос с диска обязан быть бит в бит тем же, а испорченный файл не должен сойти за голос.
@Test func voiceShelfKeepsExactVoice() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "voices-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let shelf = VoiceShelf(dir), v = noise(200_003, 1)
    #expect(shelf.load("песня|1|2.5") == nil)
    shelf.save("песня|1|2.5", v)
    #expect(shelf.has("песня|1|2.5") && !shelf.has("песня|1|2.6"))
    #expect(same(try #require(shelf.load("песня|1|2.5")), v))
    let file = try #require(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
    try Data("мусор".utf8).write(to: file)
    #expect(shelf.load("песня|1|2.5") == nil)
    #expect(!shelf.has("песня|1|2.5"))
    // Обрывок прошлой записи убирается при запуске, свежий остаётся.
    let old = dir.appending(path: "a.tmp.caf"), new = dir.appending(path: "b.tmp.caf")
    for u in [old, new] { try Data([1]).write(to: u) }
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3600)], ofItemAtPath: old.path)
    _ = VoiceShelf(dir)
    #expect(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: new.path))
}

/// Места на полке мало: уходят самые давние, свежий остаётся.
@Test func voiceShelfDropsOldest() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "voices-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let shelf = VoiceShelf(dir, limit: 500_000)
    for k in 0..<6 { shelf.save("п\(k)", noise(100_000, k)); Thread.sleep(forTimeInterval: 0.02) }
    #expect(shelf.has("п5") && !shelf.has("п0"))
    #expect(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).allSatisfy { !$0.lastPathComponent.contains("tmp") })
}

@Test func modelMapFollowsFileAndCache() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let hq = VoiceShelf(dir.appending(path: "ht")), native = VoiceShelf(dir.appending(path: "mac"))
    let v = noise(8000, 7), key = "a|42|100"
    let map = VoiceMap(level: [0, 240, 230], loud: -18, sung: 0.4, notes: [])
    native.save(key, v)
    hq.saveMap(key, map)
    #expect(hq.map(key) == nil)
    hq.save(key, v)
    hq.saveMap(key, map)
    #expect(hq.map(key)?.level == map.level && native.map(key) == nil)
    #expect(hq.map("a|42|101") == nil)
    let files = try FileManager.default.contentsOfDirectory(at: dir.appending(path: "ht"), includingPropertiesForKeys: nil)
    try FileManager.default.removeItem(at: #require(files.first { $0.pathExtension == "caf" }))
    #expect(hq.map(key) == nil && native.has(key))
}
