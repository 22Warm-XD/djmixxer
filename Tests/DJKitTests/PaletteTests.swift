import CoreGraphics
import Testing
@testable import DJKit

private func cover(_ parts: [(Int, [UInt8])]) -> [UInt8] { parts.flatMap { n, c in (0..<n).flatMap { _ in c + [255] } } }

/// Цвет окна берётся с обложки, а не из ответа Яндекса, который для половины песен просто серый.
@Test func coverColorWins() throws {
    // Чёрная обложка с красной надписью: цвет красный, а не «средний» грязный.
    let red = try #require(Palette.from(pixels: cover([(1500, [12, 12, 14]), (100, [220, 30, 40])])))
    let (h, s, _) = Palette.hsv(red.main)
    #expect(!red.gray && (h < 0.05 || h > 0.95) && s > 0.3, "\(red)")
    // Два цвета: главный тот, которого больше, второй тоже нашёлся.
    let two = try #require(Palette.from(pixels: cover([(1000, [30, 60, 220]), (600, [240, 200, 20])])))
    #expect(abs(Palette.hsv(two.main).0 - 0.64) < 0.06 && abs(Palette.hsv(two.second).0 - 0.14) < 0.05, "\(two)")
    // Чёрно-белая честно остаётся серой.
    #expect(try #require(Palette.from(pixels: cover([(800, [20, 20, 20]), (800, [240, 240, 240])]))).gray)
    #expect(Palette.from(pixels: []) == nil)
}

/// На любом цвете читаются тёмные буквы, а две волны рядом всегда можно различить.
@Test func colorsAreReadableAndApart() {
    for h in stride(from: Float(0), to: 1, by: 0.02) { for s: Float in [0, 0.1, 0.5, 1] { for v: Float in [0.05, 0.4, 1] {
        let c = Palette.lively(Palette.rgb(h, s, v))
        #expect(Palette.light(c) > 0.48 && c.min() >= 0 && c.max() <= 1.001, "\(h) \(s) \(v): \(c)")
        let one = Palette(main: c, second: Palette.lively(Palette.turn(c, 0.07)))
        let next = one.apart(from: c)
        #expect(Palette.gap(next.main, c) >= 0.3 && Palette.light(next.main) > 0.48, "слились: \(c) и \(next.main)")
    } } }
    let silver = Palette(main: .init(0.86, 0.88, 0.9), second: .init(0.7, 0.7, 0.72), gray: true)
    #expect(Palette.gap(silver.apart(from: silver.main).main, silver.main) >= 0.3)
}
