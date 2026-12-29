import Foundation
import Testing
@testable import DJKit

@Test func missingOpeningNeedsSilenceThenVocalInsideTheLine() {
    func map(_ start: Int, _ end: Int) -> VoiceMap {
        var levels = [UInt8](repeating: 0, count: 160)
        for i in start..<end { levels[i] = 235 }
        return VoiceMap(level: levels, loud: -18, sung: 0.3, notes: [])
    }
    let text = Lyrics(lrc: "[00:02.00]Первая строка\n[00:03.50]Следующая строка")
    #expect(Store.missingOpening(text, map(53, 65)))
    #expect(!Store.missingOpening(text, map(40, 65)))
    #expect(!Store.missingOpening(text, map(70, 90)))
    #expect(!Store.missingOpening(text, map(0, 0)))
    #expect(!Store.missingOpening(Lyrics(lrc: "Строка без времени"), map(53, 65)))
}

@Test func quietVoiceJobRechecksPlaybackAndReleasesQueue() async {
    // Здесь только очередь с двумя маленькими замыканиями. Модель не запускается.
    let stopped: Int? = await HTDemucs.serial(stop: { true }) { 1 }
    #expect(stopped == nil)
    let available: Int? = await HTDemucs.serial(stop: { false }) { 2 }
    #expect(available == 2)
}
