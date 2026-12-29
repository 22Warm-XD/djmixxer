import Foundation
import Testing
@testable import DJKit

@Test func singingIsBright() {
    #expect(Singing.joined([3...4, 1...2, 2.1...2.5, 1.2...1.4]) == [1...2.5, 3...4] && Singing.joined([]).isEmpty)
    // Строчку допели раньше, чем думает текст: хвост без голоса не горит.
    #expect(Singing.trimmed([10...16], heard: [9...14]) == [10...14.3])
    // macOS почти ничего не услышала: верим тексту, строчки не пропадают.
    #expect(Singing.trimmed([10...16, 20...26], heard: [10...11]) == [10...16, 20...26] && Singing.trimmed([], heard: [1...2]).isEmpty)
    let r = [1.0...2.0, 3.0...4.0]
    r.withUnsafeBufferPointer { b in
        // Подсказка с прошлой полоски ничего не портит: ответ тот же, что и с самого начала.
        var k = 0
        for t in stride(from: 0.0, to: 5, by: 0.01) { var fresh = 0; #expect(Singing.level(t, b, &k) == Singing.level(t, b, &fresh)) }
        var a = 0; #expect(Singing.level(0.5, b, &a) == 0 && Singing.level(1.5, b, &a) == 1 && Singing.level(2.5, b, &a) == 0 && Singing.level(3.5, b, &a) == 1 && Singing.level(9, b, &a) == 0)
    }
}
