import Testing
@testable import DJKit

@Test func tempo16Meet() throws {
    func grid(_ bpm: Double, confidence: Double = 1) -> TrackAnalysis.Grid {
        .init(start: 0, end: 180, bpm: bpm, firstDownbeat: 0, confidence: confidence)
    }

    for (a, b) in [(101.3, 115.0), (77.5, 87.0)] {
        let m = try #require(Planner.meet(grid(a), rate: 1, grid(b)))
        #expect(abs(a * m.a - b * m.b) < 0.0001)
        #expect(abs(m.a + m.b - 2) < 0.0001)
        #expect(max(abs(m.a - 1), abs(m.b - 1)) <= 0.09)
    }
    #expect(Planner.meet(grid(70), rate: 1, grid(87)) == nil)
    #expect(Planner.meet(grid(140), rate: 1, grid(87)) == nil)
    #expect(Planner.meet(grid(101.3, confidence: 0.5), rate: 1, grid(115)) == nil)

    for (a, b) in [(87.0, 174.0), (174.0, 87.0)] {
        let m = try #require(Planner.meet(grid(a), rate: 1, grid(b)))
        #expect(m.a == 1 && m.b == 1)
    }
}
