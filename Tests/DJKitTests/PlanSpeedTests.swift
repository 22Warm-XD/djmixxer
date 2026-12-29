import Testing
@testable import DJKit

/// Начала фраз собраны заранее. Поменяли голос или строчки: список обязан поменяться следом.
@Test func phraseStartsFollowTheirSources() {
    let grid = TrackAnalysis.Grid(start: 0, end: 60, bpm: 120, firstDownbeat: 0, confidence: 1)
    let wave = [UInt8](repeating: 100, count: Int(60 * TrackAnalysis.waveRate))
    let analysis = TrackAnalysis(duration: 60, grids: [grid], camelot: 3, major: false, loudness: -12, sections: [],
                                 barStarts: [], barEnergy: [], waveLow: wave, waveMid: wave, waveHigh: wave)
    var m = MixTrack(analysis: analysis, vocals: [10...14, 20...26], starts: [12, 23, 40])
    #expect(m.phrase(from: 9, pickup: 0, until: 30) == 10)
    #expect(m.phrase(from: 11, pickup: 0, until: 30) == 12) // строчка внутри голоса
    #expect(m.phrase(from: 30, pickup: 0, until: 50) == nil) // строчка без голоса не в счёт
    m.vocals.append(39...44)
    #expect(m.phrase(from: 30, pickup: 0, until: 50) == 39)
    m.starts = [41]
    #expect(m.phrase(from: 11, pickup: 0, until: 30) == 20)
    #expect(m.phrase(from: 40, pickup: 0, until: 50) == 41)
}
