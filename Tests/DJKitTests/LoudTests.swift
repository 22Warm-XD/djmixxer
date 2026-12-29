import Testing
@testable import DJKit

@Test func loudScaleGoesBothWays() {
    for v in stride(from: Float(0), through: 1, by: 0.05) { #expect(abs(Loud.value(Loud.place(v)) - v) < 0.001) }
    #expect(Loud.place(-1) == 0 && Loud.place(3) == 1 && Loud.value(9) == 1 && Loud.value(-9) == 0)
    #expect(Loud.zone(0.8) == .clean && Loud.zone(0.85) == .edge && Loud.zone(0.9) == .edge && Loud.zone(0.95) == .over)
}

@Test func loudNeverJumpsIntoRed() {
    #expect(Loud.drag(from: 0.3, to: 1) == Loud.over)
    #expect(Loud.drag(from: 0.9, to: 1) == 1)
    #expect(Loud.drag(from: 1, to: 0.2) == 0.2)
    // Зажатая клавиша доходит до порога и стоит, новое нажатие идёт дальше.
    var v: Float = 0.33
    for _ in 0..<40 { v = Loud.step(v, up: true, held: true) }
    #expect(v == Loud.edge)
    v = Loud.step(v, up: true, held: false); #expect(abs(v - 0.85) < 0.001)
    for _ in 0..<9 { v = Loud.step(v, up: true, held: true) }
    #expect(v == Loud.over)
    for _ in 0..<9 { v = Loud.step(v, up: true, held: false) }
    #expect(v == 1)
    for _ in 0..<40 { v = Loud.step(v, up: false, held: true) }
    #expect(v == 0)
}

@Test func loudWarnsOnlyWhenSoundIsReallySqueezed() {
    var e = Loud.Ear(), t = 0.0
    func run(_ s: Double, _ level: Float, _ limiter: (Int) -> Float) { for i in 0..<Int(s * 15) { t += 1.0 / 15; e.hear(level: level, limiter: limiter(i), at: t) } }
    run(5, 0.7) { _ in 1 }
    #expect(e.zone(0.7) == .clean && abs(e.peak - 0.7) < 0.001)
    // Редкий удар не зажигает красное.
    run(6, 0.94) { $0 % 15 == 0 ? 0.8 : 1 }
    #expect(e.zone(0.7) == .clean && e.zone(0.85) == .edge)
    // Прижато почти всё время: красное, даже если ручка в зелёном.
    run(4, 0.94) { _ in 0.7 }
    #expect(e.zone(0.7) == .over && e.peak == 1)
    #expect(Loud.relief(0.95) == Loud.edge && Loud.relief(0.7) < 0.61)
    run(9, 0.6) { _ in 1 }
    #expect(e.zone(0.7) == .clean && e.top < 0.61)
}
