import Foundation
import MixCore
import Testing
@testable import DJKit

private func song(_ n: Int, _ v: Float) -> PCM { let p = PCM(frames: n); for i in 0..<(n * 2) { p.samples![i] = v + Float(i % 7) }; return p }

@Test func larderGivesExactCopies() {
    let l = Larder(limit: 100_000), p = song(1000, 0.25)
    l.put("а", p)
    let c = l.pcm("а")!.copy()
    #expect(c.frames == 1000 && c.samples != p.samples)
    #expect((0..<2000).allSatisfy { c.samples![$0] == p.samples![$0] })
    // Копию забрала дека, в кладовой песня цела.
    dropped(c)
    #expect(l.pcm("а")?.samples != nil)
    let v = VoiceTrack(frames: 1000); for i in 0..<2000 { v.samples![i] = Int16(i - 1000) }
    l.put("а", voice: v)
    let w = l.voice("а")!.copy()
    #expect((0..<2000).allSatisfy { w.samples![$0] == Int16($0 - 1000) })
    #expect(l.size == 1000 * 8 + 1000 * 4)
}
private func dropped(_ p: PCM) { if let s = p.take() { dj_release(s) } }

@Test func larderKeepsWhatIsUsed() {
    let l = Larder(limit: 60_000) // влезает семь песен по восемь тысяч байт
    for i in 0..<7 { l.put("\(i)", song(1000, 0)) }
    _ = l.pcm("0")
    l.put("новая", song(1000, 0))
    #expect(l.pcm("0") != nil && l.pcm("новая") != nil && l.pcm("1") == nil)
    #expect(l.size <= 60_000)
    l.put("огромная", song(5000, 0))
    #expect(l.pcm("огромная") == nil)
    l.shrink(0)
    #expect(l.size == 0 && l.songs == 0)
}
