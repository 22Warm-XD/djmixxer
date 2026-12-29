import MixCore
import Testing
@testable import DJKit

@Test func drop16GivesTheNewChorusRoom() throws {
    let beat = 0.5, drop = 8.0
    let lanes = Planner.dropLanes(drop, drop + 8 * beat, beat)
    let fresh = try #require(lanes.first { $0.toDeck && $0.param == DJ_FADER })
    let old = try #require(lanes.first { !$0.toDeck && $0.param == DJ_FADER })
    #expect(fresh.value(at: 2 * beat) < 0.25)
    #expect(abs(fresh.value(at: 6 * beat) - 0.45) < 0.001)
    #expect(fresh.value(at: drop) == 1)
    #expect(old.value(at: drop + beat) == 0)
}

@Test func words16ChecksTheBassAndTheKey() throws {
    func track(_ number: Int, major: Bool = false, missingBass: Bool = false) -> MixTrack {
        var low = [UInt8](repeating: 100, count: 16000)
        if missingBass { for i in 6400..<7400 { low[i] = 0 } }
        let grid = TrackAnalysis.Grid(start: 0, end: 160, bpm: 120, firstDownbeat: 0, confidence: 1)
        let a = TrackAnalysis(duration: 160, grids: [grid], camelot: number, major: major, loudness: -10,
                              sections: [.init(start: 0, end: 160, kind: .chorus, energy: 1)],
                              barStarts: (0..<80).map { Double($0 * 2) }, barEnergy: Array(repeating: 1, count: 80),
                              waveLow: low, waveMid: low, waveHigh: low)
        return MixTrack(analysis: a, stem: true)
    }
    func words(_ a: MixTrack, _ b: MixTrack) -> TransitionPlan? {
        Planner.build(a, b, deck: 0, exit: 64, strength: 1, style: .words, moment: .soon,
                      rate: 1, position: 15, door: Door(bar: 32, sing: 32, line: true)).first
    }

    let a = track(8)
    #expect(words(track(8, missingBass: true), track(8)) == nil)
    #expect(words(a, track(4, major: true)) == nil)
    let p = try #require(words(a, track(9)))
    #expect(!p.lanes.contains { $0.param == DJ_KEY })
    let low = try #require(p.lanes.first { $0.toDeck && $0.param == DJ_LOW })
    let end = p.length - p.beat
    #expect(low.value(at: end - 3) == 0 && low.value(at: end) == 1)
    #expect(low.value(at: end - 1) > 0.25 && low.value(at: end - 1) < 0.85)
    let shifted = try #require(words(a, track(3, major: true)))
    let pitch = try #require(shifted.lanes.first { !$0.toDeck && $0.param == DJ_KEY })
    #expect(pitch.value(at: 0) == 1 && pitch.value(at: shifted.length) == Planner.pitch(1))
    #expect(!shifted.lanes.contains { $0.toDeck && $0.param == DJ_KEY })
    for param in [DJ_VOICE, DJ_MID, DJ_HIGH] {
        let lane = try #require(shifted.lanes.first { !$0.toDeck && $0.param == param })
        #expect(lane.value(at: pitch.points[0].0) == 0)
    }
    var singing = a
    singing.words = [63.6...64.3]
    #expect(words(singing, track(8)) == nil)
}
