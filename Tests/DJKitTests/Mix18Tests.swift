import Foundation
import MixCore
import Testing
@testable import DJKit

// Two level sections and an optional quiet passage. Only the envelope differs.
private func bed18(_ hole: Range<Double>? = nil, stem: Bool = true, bpm: Double = 120) -> MixTrack {
    let end = 96.0
    let wave = (0..<Int(end * TrackAnalysis.waveRate)).map { i in
        UInt8(hole?.contains(Double(i) / TrackAnalysis.waveRate) == true ? 2 : 130)
    }
    let grid = TrackAnalysis.Grid(start: 0, end: end, bpm: bpm, firstDownbeat: 0, confidence: 1)
    let analysis = TrackAnalysis(duration: end, grids: [grid], camelot: 3, major: false, loudness: -12,
        sections: [.init(start: 0, end: 48, kind: .chorus, energy: 0.8), .init(start: 48, end: end, kind: .outro, energy: 0.6)],
        barStarts: (0..<48).map { Double(2 * $0) }, barEnergy: Array(repeating: 0.7, count: 48),
        waveLow: wave, waveMid: wave, waveHigh: wave)
    return MixTrack(analysis: analysis, stem: stem)
}

private func plan18(_ start: Double) -> TransitionPlan {
    var p = TransitionPlan(from: 0, style: .voice, moment: .afterChorus, exit: start, entry: 20,
        entryDelay: 0, length: 12, tempo: 1, tempoGlide: 0, echoTime: 0.5, pace: 1,
        beat: 0.5, beatMatched: true, lanes: [
            .init(toDeck: false, param: DJ_LOW, points: [(9.96, 1), (10, 0)]),
            .init(toDeck: true, param: DJ_LOW, points: [(9.96, 0), (10, 1)]),
            .init(toDeck: true, param: DJ_BEAT, points: [(7.5, 0), (10, 1)]),
            .init(toDeck: true, param: DJ_VOICE, points: [(1.95, 0), (2, 0.65), (5, 1)]),
            .init(toDeck: false, param: DJ_FADER, points: [(10, 1), (12, 0)])
        ], score: 1, reasons: [])
    p.drop = 10
    p.voiceFrom = 22
    p.leaveOffset = 2
    return p
}

@Test func mix18AvoidsQuietBeatOnlyWhenThereIsARealAlternative() {
    let a = bed18(34..<37), b = bed18(), first = plan18(30), other = plan18(18)
    var wrong = other
    wrong.style = .smooth
    let flat = Planner.steadier(first, candidates: [other], order: [0], b, b, rate: 1, whole: false)
    #expect(flat.exit == first.exit)
    let blocked = Planner.steadier(first, candidates: [wrong, plan18(8)], order: [0, 1], a, b, rate: 1, whole: false)
    #expect(blocked.exit == first.exit)
    let shifted = Planner.steadier(first, candidates: [other], order: [0], a, b, rate: 1, whole: false)
    #expect(shifted.exit == other.exit && shifted.style == first.style)
    #expect(shifted.enters == first.enters && shifted.tempo == 1)
}

@Test func mix18BassNeedsARealBeatOnTheOtherSide() {
    let source = plan18(30), a = bed18(38..<41), b = bed18()
    var p = source
    Planner.carryBass(&p, a, b, rate: 1)
    let low = p.lanes[1]
    #expect(low.value(at: 8.4) == 0 && low.value(at: 9.5) > 0.4 && low.value(at: 10) == 1)
    #expect(p.lanes[0].value(at: 8.4) == 1 && p.lanes[0].value(at: 10) == 0)
    #expect(p.lanes[2].value(at: 7) == 0 && p.lanes[3].value(at: 2) == 0.65)
    #expect(p.drop == source.drop && p.enters == source.enters && p.arrive == source.arrive)
    #expect(p.coreTransition().laneCount == Int32(p.lanes.count + 1))
    for (x,y) in [(b,b),(a,bed18(28..<32))] {
        var same = source
        Planner.carryBass(&same, x, y, rate: 1)
        #expect(same.lanes[1].value(at: 9.5) == 0)
    }
}
