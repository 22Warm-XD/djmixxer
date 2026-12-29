import AVFoundation
import Testing
import os
@testable import DJKit

/// Только синтетическая запись во временной папке. Оба разделителя заменены замыканием.
@Suite final class VocalCacheTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "vocal-cache-" + UUID().uuidString)
    private let oldMap = VoiceMap(level: [0, 211, 235, 0], loud: -18, sung: 0.3, notes: [])
    private let calls = OSAllocatedUnfairLock(initialState: [Bool]())

    deinit { try? FileManager.default.removeItem(at: root) }

    private static func stem(_ sample: Int16, frames: Int = 176_400) -> VoiceTrack {
        let v = VoiceTrack(frames: frames)
        v.samples!.update(repeating: sample, count: frames * 2)
        return v
    }

    private func song(_ store: Store, _ name: String = "test") throws -> Prepared {
        let url = root.appending(path: "\(name).caf")
        do {
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: mixRate, channels: 2, interleaved: true)!
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 176_400)!
            b.frameLength = b.frameCapacity
            for c in 0..<2 { b.floatChannelData![c].update(repeating: 0.1, count: Int(b.frameLength)) }
            try file.write(from: b)
        }
        let track = Track(source: .file(path: url.path), title: name, artist: "", duration: 4)
        let a = TrackAnalysis(duration: 4, grids: [], camelot: 1, major: true, loudness: -16,
                              sections: [], barStarts: [], barEnergy: [], waveLow: [], waveMid: [], waveHigh: [])
        store.save(a, for: track)
        return Prepared(track: track, file: url, analysis: a)
    }

    private func store(vocal: Bool = true, failVocal: Bool = false) -> Store {
        Store(root: root, ht: true, vocal: vocal) { [calls] pcm, vocal, _ in
            calls.withLock { $0.append(vocal) }
            return vocal && failVocal ? nil : Self.stem(vocal ? 2222 : 1111, frames: pcm.frames)
        }
    }

    @Test func upgradeOnlyInQuietAndKeepBothPairs() async throws {
        let s = store(), p = try song(s)
        s.keepHT(p, Self.stem(1111), oldMap)
        #expect(!s.voiceReady(p.track))
        #expect(s.voiceMap(p.track)?.level == oldMap.level)
        let live = try #require(await s.split(p))
        #expect(live.0.samples?[0] == 1111 && live.1.level == oldMap.level)
        s.loud = true
        #expect(s.voiceReady(p.track))
        await s.warmVoice(p.track)
        let playing = try #require(await s.split(p, settled: true))
        #expect(playing.0.samples?[0] == 1111 && playing.1.level == oldMap.level)
        #expect(calls.withLock { $0.isEmpty })

        s.loud = false
        await s.warmVoice(p.track)
        #expect(s.voiceReady(p.track))
        await s.warmVoice(p.track)
        let fresh = try #require(await s.split(p))
        #expect(fresh.0.samples?[0] == 2222 && fresh.1.level != oldMap.level)
        #expect(s.voiceMap(p.track)?.level == fresh.1.level)
        #expect(calls.withLock { $0 } == [true])

        let legacy = store(vocal: false)
        #expect(legacy.voiceReady(p.track))
        let original = try #require(await legacy.split(p, settled: true))
        #expect(original.0.samples?[0] == 1111 && original.1.level == oldMap.level)
        #expect(calls.withLock { $0 } == [true])
    }

    @Test func concurrentPrepWithOnlyVocalModel() async throws {
        let s = Store(root: root, ht: false, vocal: true) { [calls] pcm, vocal, _ in
            calls.withLock { $0.append(vocal) }
            return Self.stem(2222, frames: pcm.frames)
        }
        let p = try song(s)
        s.save(oldMap, "info/\(p.track.id).voice")
        #expect(s.usesHTDemucs && !s.voiceReady(p.track))
        #expect(s.voiceMap(p.track)?.level == oldMap.level)
        async let first = s.split(p, settled: true)
        async let second = s.split(p, settled: true)
        let results = await [first, second]
        #expect(results.allSatisfy { $0?.0.samples?[0] == 2222 && $0?.1.level == s.voiceMap(p.track)?.level })
        #expect(s.voiceReady(p.track) && s.voiceMap(p.track)?.level != oldMap.level)
        #expect(calls.withLock { $0 } == [true])
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "voices-htdemucs-955717e8-v1").path))
    }

    @Test func badNewAudioFallsBackToOldAudioAndMap() async throws {
        let s = store(), p = try song(s)
        s.keepHT(p, Self.stem(1111), oldMap)
        await s.warmVoice(p.track)
        let dir = root.appending(path: "voices-htdemucs-04573f0d-v1")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        try Data([0]).write(to: #require(files.first { $0.pathExtension == "caf" }))
        s.loud = true
        let result = try #require(await s.split(p))
        #expect(result.0.samples?[0] == 1111 && result.1.level == oldMap.level)
        #expect(s.voiceMap(p.track)?.level == oldMap.level)
        #expect(calls.withLock { $0 } == [true])
    }

    @Test(arguments: [true, false]) func failedUpgradeReusesOrBuildsLegacy(hasOld: Bool) async throws {
        let s = store(failVocal: true), p = try song(s)
        if hasOld { s.keepHT(p, Self.stem(1111), oldMap) }
        let result = try #require(await s.split(p, settled: true))
        #expect(result.0.samples?[0] == 1111)
        #expect(s.voiceMap(p.track)?.level == result.1.level)
        if hasOld { #expect(result.1.level == oldMap.level) }
        #expect(calls.withLock { $0 } == (hasOld ? [true] : [true, false]))
        #expect(!s.voiceReady(p.track))
        s.loud = true
        #expect(s.voiceReady(p.track))
    }

    @Test(arguments: [true, false]) func interruptedUpgradePreservesLegacy(cancel: Bool) async throws {
        let owner = OSAllocatedUnfairLock<Store?>(initialState: nil)
        let s = Store(root: root, ht: true, vocal: true) { [calls] pcm, vocal, stop in
            calls.withLock { $0.append(vocal) }
            if cancel { withUnsafeCurrentTask { $0?.cancel() } }
            else {
                owner.withLock { $0 }?.loud = true
                #expect(stop())
            }
            return Self.stem(2222, frames: pcm.frames)
        }
        owner.withLock { $0 = s }
        defer { owner.withLock { $0 = nil } }
        let p = try song(s)
        s.keepHT(p, Self.stem(1111), oldMap)
        let job = Task { await s.split(p, settled: true) }
        let result = await job.value
        if cancel { #expect(result == nil) }
        else { #expect(result?.0.samples?[0] == 1111) }
        #expect(s.voiceMap(p.track)?.level == oldMap.level)
        let live = try #require(await s.split(p))
        #expect(live.0.samples?[0] == 1111 && live.1.level == oldMap.level)
        #expect(calls.withLock { $0 } == [true])
    }

    @Test func prepOrderUsesLegacyMapUntilUpgraded() async throws {
        let s = store(), first = try song(s, "first"), gap = try song(s, "gap")
        var map = oldMap
        map.level = [UInt8](repeating: 0, count: 100)
        for i in 53..<65 { map.level[i] = 235 }
        s.keepHT(gap, Self.stem(1111), map)
        s.save(Lyrics(lrc: "[00:02.00]Первая строка\n[00:03.50]Следующая строка"), "info/\(gap.track.id).lyrics")
        let list = [first.track, gap.track]
        #expect(s.voicePrepOrder(list) == [gap.track, first.track])
        s.loud = true
        #expect(s.voicePrepOrder(list) == list)
        s.loud = false
        await s.warmVoice(gap.track)
        #expect(s.voicePrepOrder(list) == list)
        #expect(calls.withLock { $0 } == [true])
    }
}

@Test func localVocalModelDiscovery() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let home = root.appending(path: "models"), hub = root.appending(path: "hub")
    let local = home.appending(path: "04573f0d.safetensors")
    let blob = hub.appending(path: "models--adefossez--HTDemucs-ft/blobs/\(HTDemucs.vocalDigest)")
    func locate() -> URL? { HTDemucs.localVocalModel(home: home, hub: hub) }
    #expect(locate() == nil)
    try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createDirectory(at: home, withIntermediateDirectories: true)
    let data = root.appending(path: "offline")
    try Data([1]).write(to: data)
    try fm.createSymbolicLink(at: blob, withDestinationURL: data)
    #expect(locate()?.path == blob.path)
    try Data([2]).write(to: local)
    #expect(locate()?.path == local.path)
    try fm.removeItem(at: local)
    try fm.createDirectory(at: local, withIntermediateDirectories: true)
    #expect(locate()?.path == blob.path)
    try fm.removeItem(at: data)
    #expect(locate() == nil)
}
