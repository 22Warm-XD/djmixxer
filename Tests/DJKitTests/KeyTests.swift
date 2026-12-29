import Foundation
import MixCore
import Testing
@testable import DJKit

/// Сдвиг по нотам: тон меняется ровно на столько полутонов, удары остаются на местах, а после возврата песня снова звучит точно как была.
@Test(arguments: [(-2, 1.0), (2, 1.0), (1, 1.06), (-1, 0.94), (3, 0.93)])
func keyShiftKeepsTheBeat(semitones: Int, tempo: Double) {
    let p = Float(pow(2, Double(semitones) / 12))
    // Высота тона: считаем переходы через ноль.
    let tone = PCM(frames: Int(mixRate * 12))
    for i in 0..<tone.frames { let v = Float(sin(2 * .pi * 440 * Double(i) / mixRate)) * 0.4; tone.samples![i] = v; tone.samples![tone.frames + i] = v }
    let m = Mixer()
    m.load(tone, deck: 0, trim: 1); m.set(0, DJ_KEY, p); m.set(0, DJ_TEMPO, Float(tempo)); m.play(0, true)
    let x = m.renderOffline(seconds: 5)[0]
    var zero = 0
    for i in Int(mixRate)..<Int(4 * mixRate) where x[i] <= 0 && x[i + 1] > 0 { zero += 1 }
    #expect(abs(Double(zero) / 3 / (440 * Double(p)) - 1) < 0.004, "тон \(Double(zero) / 3), ждали \(440 * Double(p))")
    #expect(abs(m.deck(0).position / mixRate - 5 * tempo) < 0.03, "место \(m.deck(0).position / mixRate)")

    // Удары: шаг между щелчками зависит только от темпа. На седьмой секунде возвращаем свою высоту.
    let pcm = clicks(bpm: 120, offset: 0.5, count: 40, freq: 1500), q = Mixer(), plain = Mixer()
    plain.load(clicks(bpm: 120, offset: 0.5, count: 40, freq: 1500), deck: 0, trim: 1); plain.play(0, true)
    let raw = plain.renderOffline(seconds: 14)[0]
    q.load(pcm, deck: 0, trim: 1); q.set(0, DJ_KEY, p); q.set(0, DJ_TEMPO, Float(tempo)); q.play(0, true)
    let y = q.renderOffline(seconds: 7)[0]
    var hits: [Double] = [], i = 0
    while i < y.count { if abs(y[i]) > 0.12 { hits.append(Double(i) / mixRate); i += Int(mixRate * 0.2) } else { i += 1 } }
    let want = hits.indices.map { hits[0] + Double($0) * 0.5 / tempo }
    let off = zip(hits, want).map { abs($0 - $1) }.max()!
    #expect(hits.count >= 11 && off < 0.013, "удар уехал на \(off * 1000) мс")
    q.set(0, DJ_KEY, 1); q.set(0, DJ_TEMPO, 1)
    _ = q.renderOffline(seconds: 0.5)
    let from = Int(q.deck(0).position), z = q.renderOffline(seconds: 2)[0]
    // Песня после возврата совпадает с той же песней без сдвига отсчёт в отсчёт. Сдвиг во времени может быть любым постоянным.
    let best = (-1200...1200).map { d -> Float in
        var e: Float = 0
        for j in stride(from: 2000, to: 60000, by: 7) { let k = from + j + d; e = max(e, abs(z[j] - (k >= 0 && k < raw.count ? raw[k] : 0))); if e > 0.05 { break } }
        return e
    }.min()!
    #expect(best < 0.002, "после возврата звук отличается на \(best)")
}
