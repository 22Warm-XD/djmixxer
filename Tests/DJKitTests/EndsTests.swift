import Foundation
import MixCore
import Testing
@testable import DJKit

/// Песня без звука: припевы на тактах 16–32 и 48–64 из 80, поют с 8-го такта фразами по 4 такта с паузой в один удар.
private func song(_ bpm: Double, camelot: Int = 8, stem: Bool = true, sung: Float = 0.3, notes: [Int] = [0, 4, 7]) -> MixTrack {
    let beat = 60 / bpm, bar = beat * 4, bars = 80, length = Double(bars) * bar
    var low = [UInt8](repeating: 20, count: Int(length * TrackAnalysis.waveRate))
    for k in 0..<(bars * 4) { let at = Int(Double(k) * beat * TrackAnalysis.waveRate); for i in at..<min(low.count, at + 8) { low[i] = 230 } }
    let parts: [(Int, Int, TrackAnalysis.Section.Kind, Float)] = [(0, 8, .intro, 0.3), (8, 16, .calm, 0.7), (16, 32, .chorus, 1), (32, 48, .calm, 0.7), (48, 64, .chorus, 1), (64, bars, .outro, 0.5)]
    let a = TrackAnalysis(duration: length, grids: [.init(start: 0, end: length, bpm: bpm, firstDownbeat: 0, confidence: 1)], camelot: camelot, major: false, loudness: -8,
                          sections: parts.map { .init(start: Double($0.0) * bar, end: Double($0.1) * bar, kind: $0.2, energy: $0.3) },
                          barStarts: (0..<bars).map { Double($0) * bar }, barEnergy: (0..<bars).map { (16..<32).contains($0) || (48..<64).contains($0) ? 1 : 0.7 }, waveLow: low, waveMid: low, waveHigh: low)
    var level = [UInt8](repeating: 0, count: Int(length * VoiceMap.rate))
    for b in stride(from: 8, to: 64, by: 4) { for i in Int(Double(b) * bar * VoiceMap.rate)..<Int((Double(b + 4) * bar - beat) * VoiceMap.rate) { level[i] = 250 } }
    var n = [Float](repeating: 0, count: 12); for x in notes { n[x] = 1 / Float(notes.count) }
    return MixTrack(analysis: a, map: VoiceMap(level: level, loud: -17, sung: sung, notes: n), stem: stem)
}

/// Что может случиться посреди сведения.
enum Trouble: CaseIterable { case nothing, otherSong, otherNew, lateVoice, pauseOld, pauseNew, oldEnds, cancel, armAgain, tempoByHand }

/// Чем бы сведение ни кончилось, новая песня остаётся целой: каждая ручка в обычном положении, голос и музыка слышны.
@Test(arguments: MixStyle.allCases) func newSongIsWholeWhateverHappens(_ style: MixStyle) {
    let from = song(124), to = song(style == .echo || style == .loop ? 100 : 126)
    func sound(_ m: MixTrack, hz: Double) -> (PCM, VoiceTrack) {
        let n = Int(m.analysis.duration * mixRate), p = PCM(frames: n), v = VoiceTrack(frames: n)
        // Голос и музыка новой песни: два чистых тона, их легко найти в звуке. Период целый, поэтому хватает короткой таблицы.
        let table = (0..<441).map { i in (Float(sin(2 * .pi * hz * Double(i) / mixRate)) * 0.2, Float(sin(2 * .pi * 300 * Double(i) / mixRate)) * 0.2) }
        for i in 0..<n { let s = table[i % 441]; for c in 0..<2 { p.samples![c * n + i] = s.0 + s.1; v.samples![c * n + i] = Int16(s.0 * 32767) } }
        return (p, v)
    }
    func tone(_ x: ArraySlice<Float>, _ hz: Double) -> Double {
        var c = 0.0, s = 0.0
        for (i, v) in x.enumerated() { let w = 2 * .pi * hz * Double(i) / mixRate; c += Double(v) * cos(w); s += Double(v) * sin(w) }
        return 2 * (c * c + s * s).squareRoot() / Double(x.count)
    }
    guard let p = Planner.plans(from: from, deck: 0, position: 40, rate: 1, to: to, style: style).first else { return }
    // Звук считаем один раз, каждый микшер забирает свою копию.
    let old = sound(from, hz: 2000), new = sound(to, hz: 1000), all = Trouble.allCases, turn = MixStyle.allCases.firstIndex(of: style)!
    func copy(_ s: (PCM, VoiceTrack)) -> (PCM, VoiceTrack) { let q = PCM(frames: s.0.frames); q.samples!.update(from: s.0.samples!, count: s.0.frames * 2); return (q, s.1.copy()) }
    // Главное проверяет каждый стиль, остальное стили делят между собой по три.
    for (k, trouble) in all.enumerated() where k < 4 || (k + turn) % 2 == 0 { for part in trouble == .otherSong ? [0.35, 0.8] : [(k + turn) % 4 < 2 ? 0.35 : 0.8] {
        let m = Mixer(), a = copy(old), b = copy(new)
        m.load(a.0, deck: 0, trim: 1); m.load(b.0, deck: 1, trim: 1); m.voice(0, a.1)
        if trouble != .lateVoice { m.voice(1, b.1) }
        m.seek(0, seconds: p.exit - 0.2); m.play(0, true); m.arm(p)
        _ = m.renderOffline(seconds: 0.2 + p.length * part)
        switch trouble {
        case .nothing: break
        case .pauseOld: m.play(0, false)
        case .pauseNew: m.play(1, false)
        case .oldEnds: m.seek(0, seconds: from.analysis.duration)
        case .cancel: m.disarm()
        case .armAgain: m.arm(p)
        case .lateVoice: m.voice(1, b.1)
        case .tempoByHand: m.set(1, DJ_TEMPO, 1)
        case .otherSong: m.load(copy(old).0, deck: 0, trim: 1)
        case .otherNew: m.load(copy(new).0, deck: 1, trim: 1)
        }
        _ = m.renderOffline(seconds: p.length * (1 - part) + 0.5)
        // Обычно остаётся новая. Если заменили её, целой должна остаться старая.
        let left = trouble == .otherNew ? 0 : 1
        m.play(left, true)
        _ = m.renderOffline(seconds: max(4, p.tempoGlide) + 1)
        let s = m.deck(left), x = m.renderOffline(seconds: 0.5)[0][...], name = "\(style) \(trouble) на \(part)"
        let now = withUnsafeBytes(of: s.params) { Array($0.bindMemory(to: Float.self)) }, usual: [Float] = [1, 1, 1, 1, 0, 0, 1, 1, 1, 1, 1]
        for (i, q) in now.enumerated() { #expect(abs(q - usual[i]) < 0.01, "\(name): ручка \(i) = \(q)") }
        #expect(s.playing && !s.looping, "\(name): играет \(s.playing), петля \(s.looping)")
        let mine = tone(x, left == 1 ? 1000 : 2000), other = tone(x, left == 1 ? 2000 : 1000)
        #expect(mine > 0.1 && tone(x, 300) > 0.1, "\(name): голос \(mine), музыка \(tone(x, 300))")
        #expect(other < 0.01, "\(name): вторая ещё слышна \(other)")
    } }
}
