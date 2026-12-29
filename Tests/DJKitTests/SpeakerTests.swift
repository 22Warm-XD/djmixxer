import CoreAudio
import Foundation
import Testing
@testable import DJKit

/// Колонки выдернули и воткнули обратно прямо посреди песни. Устройство поддельное, видно только этому тесту, звук выключен.
/// Нужен настоящий выход звука, поэтому запуск отдельный: SPEAKER=1 swift test --filter speakerComesBack
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPEAKER"] != nil)) func speakerComesBack() throws {
    func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v?.takeRetainedValue() as String? ?? "" : ""
    }
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var home = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &home)
    let mac = text(home, kAudioDevicePropertyDeviceUID), uid = "djmixxer.test." + UUID().uuidString
    func plug() -> AudioDeviceID {
        var id = AudioDeviceID(0)
        let d: [String: Any] = [kAudioAggregateDeviceNameKey: "Колонки", kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
                                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: mac]], kAudioAggregateDeviceMainSubDeviceKey: mac]
        return AudioHardwareCreateAggregateDevice(d as CFDictionary, &id) == noErr ? id : 0
    }

    let m = Mixer(), song = PCM(frames: Int(mixRate * 60))
    for i in 0..<song.frames * 2 { song.samples![i] = 0 }
    m.setMaster(0); m.load(song, deck: 0, trim: 1)
    var id = plug()
    try #require(id != 0)
    defer { if id != 0 { AudioHardwareDestroyAggregateDevice(id) } }
    m.speaker.use(uid)
    try m.start(); m.play(0, true)
    /// Ждёт, пока звук пойдёт через нужное устройство, и меряет самую долгую остановку песни.
    func watch(_ seconds: Double) -> (hole: Double, went: Double) {
        let from = m.deck(0).position, t0 = Date.now
        var last = from, moved = Date.now, hole = 0.0
        while Date.now.timeIntervalSince(t0) < seconds {
            let p = m.deck(0).position
            if p != last { last = p; moved = .now }
            hole = max(hole, Date.now.timeIntervalSince(moved)); usleep(3000)
        }
        return (hole, (last - from) / mixRate)
    }
    _ = watch(2)
    #expect(m.sound.name == "Колонки")
    for round in 1...3 {
        AudioHardwareDestroyAggregateDevice(id); id = 0
        let gone = watch(3)
        #expect(m.sound.name != "Колонки" && m.isRunning, "музыка не ушла в мак")
        id = plug()
        let back = watch(3)
        #expect(m.sound.name == "Колонки" && m.isRunning, "музыка не вернулась в колонки")
        print(String(format: "круг %d: выдернули, тишина %.2f с, песня прошла %.2f с | вернули, тишина %.2f с, песня прошла %.2f с", round, gone.hole, gone.went, back.hole, back.went))
        for x in [gone, back] { #expect(x.hole < 1); #expect(x.went > 1.9 && x.went < 3.2, "песня прыгнула или встала") }
    }
}

/// Выбрали карту в «Звук» и перезапустили программу: музыка снова в карте, хотя в системе выбран мак. Звук выключен.
/// SPEAKER=1 swift test --filter hallSurvivesRestart
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPEAKER"] != nil)) func hallSurvivesRestart() throws {
    let mac = try #require(Speaker.outs().first { $0.kind == .mac }).uid, uid = "djmixxer.test." + UUID().uuidString
    var id = AudioDeviceID(0)
    let d: [String: Any] = [kAudioAggregateDeviceNameKey: "Карта", kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
                            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: mac]], kAudioAggregateDeviceMainSubDeviceKey: mac]
    try #require(AudioHardwareCreateAggregateDevice(d as CFDictionary, &id) == noErr)
    defer { AudioHardwareDestroyAggregateDevice(id); UserDefaults.standard.removeObject(forKey: "hallPick") }
    func open(_ pick: Bool) throws -> String {
        let m = Mixer(); m.setMaster(0)
        if pick { m.speaker.use(uid) }
        try m.start(); usleep(700_000)
        defer { m.speaker.close() }
        return m.sound.name
    }
    #expect(try open(true) == "Карта")
    #expect(try open(false) == "Карта")
    UserDefaults.standard.removeObject(forKey: "hallPick")
    #expect(try open(false) != "Карта")
}
