import Foundation
import os
import Testing
@testable import DJKit

/// Одну песню просят послушать двое: слушаем один раз, оба получают и черновик, и итог.
@Test func songIsHeardOnce() async {
    let ears = Listening(), runs = OSAllocatedUnfairLock(initialState: 0), halves = OSAllocatedUnfairLock(initialState: 0)
    func ask() async -> Int {
        await ears.listen("песня", half: { _ in halves.withLock { $0 += 1 } }) { half in
            runs.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(100))
            var h = Censor.Listened(); h.pieces = [.init(text: "раз", start: 1, end: 2)]
            await half(h)
            try? await Task.sleep(for: .milliseconds(100))
            h.whole = h.pieces
            return h
        }.whole.count
    }
    async let a = ask()
    try? await Task.sleep(for: .milliseconds(30))
    async let b = ask() // до черновика
    try? await Task.sleep(for: .milliseconds(120))
    async let c = ask() // после черновика
    #expect(await [a, b, c] == [1, 1, 1])
    #expect(runs.withLock { $0 } == 1 && halves.withLock { $0 } == 3)
    #expect(await ask() == 1)
    #expect(runs.withLock { $0 } == 2)
}

/// Очередь поменялась посреди прослушивания: работа всё равно доделывается и не пропадает.
@Test func listeningSurvivesCancel() async {
    let ears = Listening(), done = OSAllocatedUnfairLock(initialState: false)
    let t = Task {
        await ears.listen("песня", half: { _ in }) { _ in
            for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(20)); if Task.isCancelled { return .init() } }
            done.withLock { $0 = true }
            return .init()
        }
    }
    try? await Task.sleep(for: .milliseconds(30))
    t.cancel()
    _ = await t.value
    #expect(done.withLock { $0 })
}
