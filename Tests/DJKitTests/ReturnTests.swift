import Foundation
import MixCore
import Testing
@testable import DJKit

/// Голос новой песни должен открыться чуть позже, чем замолчит старая. После перехода он обязан звучать, а не остаться закрытым до конца песни.
@Test(arguments: [0.0, 0.06, 0.8]) func wordsComeBackAfterTheMix(late: Double) {
    let n = Int(mixRate * 20)
    func song(sings: Float) -> (PCM, VoiceTrack) {
        let p = PCM(frames: n), v = VoiceTrack(frames: n)
        for i in 0..<n {
            let t = Double(i) / mixRate, sing = Float(sin(2 * .pi * 1000 * t)) * 0.2 * sings, s = Float(sin(2 * .pi * 200 * t)) * 0.2 + sing
            for c in 0..<2 { p.samples![c * n + i] = s; v.samples![c * n + i] = Int16(sing * 32767) }
        }
        return (p, v)
    }
    /// Сколько в звуке голоса: доля тона 1000 Гц.
    func sung(_ x: ArraySlice<Float>) -> Double {
        var c = 0.0, s = 0.0
        for (i, v) in x.enumerated() { let w = 2 * .pi * 1000 * Double(i) / mixRate; c += Double(v) * cos(w); s += Double(v) * sin(w) }
        return 2 * (c * c + s * s).squareRoot() / Double(x.count)
    }
    /// core: переход собран в ядре напрямую, и ручка честно не успевает.
    func run(core: Bool) -> [Float] {
        let m = Mixer(), a = song(sings: 0), b = song(sings: 1)
        m.load(a.0, deck: 0, trim: 1); m.load(b.0, deck: 1, trim: 1); m.voice(1, b.1); m.play(0, true)
        var p = TransitionPlan(from: 0, style: .loop, moment: .soon, exit: 1, entry: 2, entryDelay: 0, length: 3, tempo: 1, tempoGlide: 0, echoTime: 0.4, beat: 0.5, beatMatched: false, lanes: [
            .init(toDeck: false, param: DJ_FADER, points: [(0, 1), (3, 0)]),
            .init(toDeck: true, param: DJ_VOICE, points: [(0, 0), (3 + late - 0.01, 0), (3 + late, 1)]),
        ], score: 0, reasons: [])
        p.drop = 3
        if core { var t = p.coreTransition(); t.fromStop = 3; dj_arm(m.core, &t) } else { m.arm(p) }
        return m.renderOffline(seconds: 9)[0]
    }
    for core in [false, true] {
        let x = run(core: core), at = { (t: Double) in Int(t * mixRate) }
        #expect(sung(x[at(2)..<at(3)]) < 0.01, "голос слышен раньше времени")
        #expect(sung(x[at(6)..<at(8)]) > 0.15, "после перехода слов нет: \(sung(x[at(6)..<at(8)]))")
    }
}
