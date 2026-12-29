import Foundation
import Testing
@testable import DJKit

private func repeatedCue(_ blocks: [(Double,Double,UInt8)], stem: Bool = true) -> MixTrack {
    let a = TrackAnalysis(duration: 100, grids: [.init(start: 0, end: 100, bpm: 100, firstDownbeat: 0, confidence: 1)],
                          camelot: 8, major: false, loudness: -12, sections: [], barStarts: [], barEnergy: [],
                          waveLow: [], waveMid: [], waveHigh: [])
    var levels = [UInt8](repeating: 0, count: 2000)
    for (x,y,v) in blocks { for k in Int(x * 20)..<Int(y * 20) { levels[k] = v } }
    let map = VoiceMap(level: levels, loud: -17, sung: 0.5, notes: [])
    var m = MixTrack(analysis: a, map: map, stem: stem)
    m.sheet = [12.0, 29.0, 67.0].map { SungLine(time: $0, next: $0 + 2.4, words: ["снова", "виден", "берег"], hook: true) }
    return m
}

@Test func cleanerRepeatNeedsLostOpeningAndFullText() {
    var m = repeatedCue([(12.65,14,240), (29,31,242), (67,69,235)])
    let before = m.lineOnset(12)
    #expect(m.cleanerRepeat(for: 12) == 29)
    #expect(m.lineOnset(12) == before)
    #expect(m.cleanerRepeatHint(for: 12) == "Начало плохо отделилось. Чище на 0:29")
    #expect(m.cleanerRepeat(for: 29) == nil)
    m.sheet[1].words[2] = "город"
    #expect(m.cleanerRepeat(for: 12) == 67)
    #expect(m.cleanerRepeatHint(for: 12) == "Начало плохо отделилось. Чище на 1:07")
    m.sheet[2].words[1] = "другой"
    #expect(m.cleanerRepeat(for: 12) == nil)
}

@Test func cleanerRepeatLooksBackAndSkipsWeakCandidates() {
    let m = repeatedCue([(12,14,239), (29.60,31,235), (67.60,69,245)])
    #expect(m.cleanerRepeat(for: 67) == 12)
    #expect(m.cleanerRepeat(for: 12) == nil)
    #expect(m.cleanerRepeat(for: 80) == nil)
    #expect(m.cleanerRepeat(for: .nan) == nil)
    #expect(repeatedCue([(12.65,14,245), (29,29.2,240)]).cleanerRepeat(for: 12) == nil)
    #expect(repeatedCue([(12.65,14,245), (29,31,240)], stem: false).cleanerRepeat(for: 12) == nil)
    #expect(repeatedCue([]).cleanerRepeat(for: 12) == nil)
}

@Test func cleanerRepeatAvoidsIntactAndUnrelatedLines() {
    var m = repeatedCue([(12,12.25,242), (12.65,14,236), (29,31,245)])
    #expect(m.cleanerRepeat(for: 12) == nil)
    m = repeatedCue([(12.65,14,240), (29,31,240)])
    m.sheet[1].next += 2
    #expect(m.cleanerRepeat(for: 12) == nil)
    m.sheet = []
    #expect(m.cleanerRepeat(for: 12) == nil)
}

@Test func pickedOnsetRequiresMoreThanTwoSharedWords() {
    // Короткое слово отделено от прошлого паузой в один кадр. Карта слов
    // склеит их, но повтор через такт подтверждает самостоятельный вход.
    let a = TrackAnalysis(duration: 100, grids: [.init(start: 0, end: 100, bpm: 75, firstDownbeat: 0, confidence: 1)],
                          camelot: 8, major: false, loudness: -12, sections: [], barStarts: [], barEnergy: [],
                          waveLow: [], waveMid: [], waveHigh: [])
    var levels = [UInt8](repeating: 0, count: 2000)
    for r in [200..<233, 234..<239, 241..<260, 298..<312] { for i in r { levels[i] = 235 } }
    var m = MixTrack(analysis: a, map: VoiceMap(level: levels, loud: -17, sung: 0.5, notes: []), stem: true)
    m.sheet = [12.0, 15.1].map { SungLine(time: $0, next: $0 + 3.2, words: ["мы", "вместе", "рядом"], hook: true) }
    #expect(m.lineOnset(12) == 12.05)
    #expect(m.pickedOnset(12) == 11.70)
    m.sheet[1].words[2] = "снова"
    #expect(m.pickedOnset(12) == m.lineOnset(12))
}
