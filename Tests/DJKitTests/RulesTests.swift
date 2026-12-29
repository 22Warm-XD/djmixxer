import Foundation
import MixCore
import Testing
@testable import DJKit

/// Песня без звука: сетка, части и бас, по которым работает подбор. Припевы на тактах 16–32 и 48–64 из 80.
private func song(_ bpm: Double, camelot: Int = 8, major: Bool = false, dance: Bool = true, loud: Double = -8, bars: Int = 80, silent: Set<Int> = []) -> TrackAnalysis {
    let beat = 60 / bpm, bar = beat * 4, length = Double(bars) * bar
    func hot(_ b: Int) -> Bool { (16..<32).contains(b) || (48..<64).contains(b) }
    var low = [UInt8](repeating: 20, count: Int(length * TrackAnalysis.waveRate))
    for b in 0..<bars where !silent.contains(b) { for k in 0..<4 where dance || k == 0 || k == 2 {
        let at = Int((Double(b) * bar + Double(k) * beat) * TrackAnalysis.waveRate)
        for i in at..<min(low.count, at + 8) { low[i] = dance ? 230 : k == 0 ? 230 : 120 }
    } }
    let edges: [(Int, Int, TrackAnalysis.Section.Kind, Float)] = [(0, 8, .intro, 0.3), (8, 16, .calm, 0.6), (16, 32, .chorus, 1), (32, 48, .calm, 0.6), (48, 64, .chorus, 1), (64, bars, .outro, 0.4)]
    return TrackAnalysis(duration: length, grids: [.init(start: 0, end: length, bpm: bpm, firstDownbeat: 0, confidence: 1)], camelot: camelot, major: major, loudness: loud,
                         sections: edges.map { .init(start: Double($0.0) * bar, end: Double($0.1) * bar, kind: $0.2, energy: $0.3) },
                         barStarts: (0..<bars).map { Double($0) * bar }, barEnergy: (0..<bars).map { hot($0) ? 1 : 0.65 }, waveLow: low, waveMid: low, waveHigh: low)
}
private func item(_ name: String, _ a: TrackAnalysis, artist: String? = nil, known: Double = 0.5) -> SetItem {
    SetItem(track: Track(source: .file(path: "/" + name), title: name, artist: artist ?? name, duration: a.duration), analysis: a, known: known)
}
private func lane(_ p: TransitionPlan, _ to: Bool, _ q: Param, _ t: Double) -> Float { p.lanes.first { $0.toDeck == to && $0.param == q }?.value(at: t) ?? 1 }

@Test func profileTellsDanceFromRap() {
    let house = TrackProfile(song(126)), rap = TrackProfile(song(154, dance: false))
    #expect(house.dance && !rap.dance)
    #expect(rap.felt == 77 && house.felt == 126)
    #expect(house.level > rap.level + 0.3)
}

@Test func smallStretchBeatsBigOne() {
    let a = item("a", song(124))
    let near = SetPlanner.step(a, item("b", song(126))), mid = SetPlanner.step(a, item("c", song(132))), far = SetPlanner.step(a, item("d", song(90)))
    #expect(near.score > mid.score && mid.score > far.score)
    #expect(near.good && far.stretch == nil)
    #expect(Planner.stretchCost(0.02) < 0.03 && Planner.stretchCost(0.09) > 0.15)
}

@Test func strangeKeysHideTheMelody() throws {
    // 8A и 2A: мелодии вместе фальшивят, поэтому до припева от нового слышны только тарелочки.
    let a = MixTrack(analysis: song(124, camelot: 8)), b = MixTrack(analysis: song(124, camelot: 2)), c = MixTrack(analysis: song(124, camelot: 9))
    let sour = try #require(Planner.plans(from: a, deck: 0, position: 20, rate: 1, to: b, style: .drop).first)
    let sweet = try #require(Planner.plans(from: a, deck: 0, position: 20, rate: 1, to: c, style: .drop).first)
    #expect(sour.lanes.contains { $0.toDeck && $0.param == DJ_KEY } || (lane(sour, true, DJ_MID, sour.drop - sour.beat) < 0.1 && lane(sour, false, DJ_MID, sour.drop + 0.1) < 0.1))
    #expect(lane(sweet, true, DJ_MID, sweet.drop - sweet.beat) > 0.3)
    #expect(lane(sour, true, DJ_MID, sour.drop) == 1 && lane(sour, true, DJ_LOW, sour.drop) == 1)
}

@Test func bassNeverVanishes() throws {
    // У старой песни последние 8 тактов каждого припева без баса: бит держит бочка, а бас новой ждёт припева.
    let a = MixTrack(analysis: song(124, camelot: 8, silent: Set(24..<32).union(56..<64)))
    for camelot in [9, 2] {
        let p = try #require(Planner.plans(from: a, deck: 0, position: 40, rate: 1, to: MixTrack(analysis: song(124, camelot: camelot)), style: .drop).first { $0.moment == .afterChorus })
        #expect((p.drums?.kick ?? 0) > 0.4 && lane(p, true, DJ_LOW, p.drop - p.beat * 6) == 0)
    }
    let full = try #require(Planner.plans(from: MixTrack(analysis: song(124)), deck: 0, position: 40, rate: 1, to: MixTrack(analysis: song(124)), style: .drop).first { $0.moment == .afterChorus })
    #expect(full.drums?.kick == 0)
}

@Test func songLivesLongEnough() throws {
    // Песня вступила припевом на 31-й секунде. Первый припев кончится через 31 секунду, а сменить просят не раньше 70.
    let a = song(124), m = MixTrack(analysis: a), b = MixTrack(analysis: song(125))
    let since = a.sections[2].start
    let old = try #require(Planner.plans(from: m, deck: 0, position: since + 5, rate: 1, to: b).first { $0.moment == .afterChorus })
    let new = try #require(Planner.plans(from: m, deck: 0, position: since + 5, rate: 1, to: b, since: since).first { $0.moment == .afterChorus })
    #expect(old.leave <= new.leave)
    #expect(new.leave - since >= 60)
}

@Test func orderMakesWavesAndEndsStrong() {
    var list: [SetItem] = []
    for (i, t) in [122.0, 124, 126, 128, 125, 123, 127, 121].enumerated() { list.append(item("d\(i)", song(t, camelot: 1 + i))) }
    for (i, t) in [84.0, 86, 88, 90].enumerated() { list.append(item("r\(i)", song(t, camelot: 1 + i, dance: false))) }
    let out = SetPlanner.order(list.shuffled())
    #expect(Set(out.map(\.id)) == Set(list.map(\.id)) && out.count == list.count)
    let sharp = zip(out, out.dropFirst()).filter { !SetPlanner.step($0, $1).good }.count
    #expect(sharp <= 2, "\(out.map(\.track.title))")
    #expect(out.last!.profile.level > 0.5, "\(out.map(\.track.title))")
    #expect(SetPlanner.order(list, keepFirst: true).first?.id == list[0].id)
}

@Test func bridgeFindsTheMiddle() {
    let a = item("a", song(104)), z = item("z", song(126)), pool = [item("m", song(114)), item("x", song(90)), item("y", song(150))]
    #expect(SetPlanner.bridge(from: a, to: z, using: pool).map(\.track.title) == ["m"])
    #expect(SetPlanner.bridge(from: a, to: item("n", song(105)), using: pool).isEmpty)
}

@Test func repeatsAndUnknownSongsLose() {
    let past = [item("p1", song(124), known: 0.2), item("p2", song(124), artist: "Звезда", known: 0.2)]
    let same = SetPlanner.score(item("q", song(124), artist: "Звезда"), after: past, progress: 0.5).value
    let other = SetPlanner.score(item("q", song(124), artist: "Другой"), after: past, progress: 0.5).value
    let hit = SetPlanner.score(item("q", song(124), artist: "Другой", known: 1), after: past, progress: 0.5).value
    let third = SetPlanner.score(item("q", song(124), artist: "Другой", known: 0.2), after: past, progress: 0.5).value
    #expect(other > same + 0.4 && hit > other && other > third + 0.2)
}
