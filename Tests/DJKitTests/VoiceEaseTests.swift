import Foundation
import Testing
@testable import DJKit

/// Пока листают список, отделение голоса замирает. Оно обязано потом закончиться и дать ровно тот же голос.
@Test(.timeLimit(.minutes(10))) func voiceSurvivesScrolling() async throws {
    guard Voice.available else { return }
    let pcm = PCM(frames: 48000 * 4)
    for i in 0..<pcm.frames * 2 { pcm.samples![i] = 0.3 * sinf(Float(i % pcm.frames) * 0.02) * sinf(Float(i % pcm.frames) * 0.0004) }
    let plain = try #require(await Voice.split(pcm))
    let hand = Task.detached { while !Task.isCancelled { Voice.ease(); try? await Task.sleep(for: .milliseconds(50)) } }
    try await Task.sleep(for: .milliseconds(100))
    // Листают без остановки: срочный голос всё равно не ждёт вечно.
    let eased = try #require(await Task(priority: .userInitiated) { await Voice.split(pcm) }.value)
    hand.cancel()
    let later = try #require(await Task(priority: .utility) { await Voice.split(pcm) }.value)
    let bytes = pcm.frames * 2 * MemoryLayout<Int16>.size
    #expect(memcmp(plain.samples!, eased.samples!, bytes) == 0)
    #expect(memcmp(plain.samples!, later.samples!, bytes) == 0)
}
