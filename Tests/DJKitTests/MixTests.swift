import AVFoundation
import MixCore
import Testing
@testable import DJKit

/// Синтетический трек с заранее известным темпом, сеткой и частями.
func makeTrack(bpm: Double, offset: Double, bars: Int = 64, root: Double = 220, minor: Bool = true) -> PCM {
    let beat = 60 / bpm
    let total = Int((offset + Double(bars) * 4 * beat + 1) * mixRate)
    let pcm = PCM(frames: total)
    let s = pcm.samples!
    var seed: UInt32 = 7
    func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: seed)) / Float(Int32.max) }
    func hit(_ t: Double, _ len: Double, _ f: (Double) -> Float) {
        let a = Int((t * mixRate).rounded())
        for i in 0..<Int(len * mixRate) where a + i < total && a + i >= 0 {
            let v = f(Double(i) / mixRate)
            s[a + i] += v
            s[total + a + i] += v
        }
    }
    let chords: [Double] = [0, 5, 7, 3]
    for bar in 0..<bars {
        // 0–7 вступление, 8–23 тихо, 24–39 припев, 40–47 проигрыш, 48–63 припев
        let loud = (24..<40).contains(bar) || (48..<64).contains(bar)
        let mid = loud || (8..<24).contains(bar)
        let t0 = offset + Double(bar * 4) * beat
        for b in 0..<4 {
            let t = t0 + Double(b) * beat
            hit(t, 0.18) { x in Float(sin(2 * .pi * (55 * x + 6 * (1 - exp(-x * 40)))) * exp(-x * 14)) * (b == 0 ? 0.62 : 0.5) }
            if mid { hit(t + beat / 2, 0.04) { x in noise() * 0.12 * Float(exp(-x * 90)) } }
            if loud, b % 2 == 1 { hit(t, 0.12) { x in noise() * 0.25 * Float(exp(-x * 30)) } }
        }
        let r = root * pow(2, chords[bar % 4] / 12)
        for iv in [0.0, minor ? 3 : 4, 7] {
            let f = r * pow(2, iv / 12)
            hit(t0, beat * 4) { x in Float(sin(2 * .pi * f * x)) * (loud ? 0.09 : mid ? 0.05 : 0.02) * Float(min(1, x * 50)) }
        }
        if mid { hit(t0, beat * 4) { x in Float(sin(2 * .pi * r / 4 * x)) * (loud ? 0.14 : 0.06) * Float(min(1, x * 50)) } }
    }
    return pcm
}

/// Только щелчки: по ним видно точность сведения.
func clicks(bpm: Double, offset: Double, count: Int, freq: Double) -> PCM {
    let beat = 60 / bpm
    let total = Int((offset + Double(count) * beat + 1) * mixRate)
    let pcm = PCM(frames: total)
    for i in 0..<count {
        let a = Int(((offset + Double(i) * beat) * mixRate).rounded())
        for k in 0..<1500 {
            let v = Float(sin(2 * .pi * freq * Double(k) / mixRate) * exp(-Double(k) / 250)) * 0.6
            pcm.samples![a + k] += v
            pcm.samples![total + a + k] += v
        }
    }
    return pcm
}

func rms(_ x: ArraySlice<Float>) -> Float { sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count))) }

@Test(arguments: [(128.0, 0.31), (100.0, 0.05), (92.5, 0.4), (140.0, 1.2), (174.0, 0.2), (75.0, 0.5)])
func findsTempoAndGrid(bpm: Double, offset: Double) {
    let a = Analyzer.analyze(makeTrack(bpm: bpm, offset: offset))
    // Двойной и половинный темп для сведения равноценны.
    let ratio = [1, 2, 0.5].map { a.bpm / (bpm * $0) }.min { abs($0 - 1) < abs($1 - 1) }!
    #expect(abs(ratio - 1) < 0.0005, "bpm \(a.bpm)")
    let beat = 60 / bpm
    let phase = (a.firstDownbeat - offset) / beat
    let err = (phase - phase.rounded()) * beat
    #expect(abs(err) < 0.008, "сдвиг сетки \(err * 1000) мс")
    if abs(a.bpm - bpm) < 1 {
        #expect(Int(phase.rounded()) % 4 == 0, "сильная доля мимо: \(phase)")
    }
    #expect(a.gridConfidence > 0.3)
    #expect(a.sections.contains { $0.kind == .chorus && $0.start > 10 }, "части не нашлись")
    print("bpm", bpm, "→", a.bpm, "err ms", err * 1000, "conf", a.gridConfidence, a.key, a.sections.map { "\($0.kind.rawValue)@\(Int($0.start))" })
}

@Test func findsChorusAndKey() {
    let a = Analyzer.analyze(makeTrack(bpm: 120, offset: 0.2))
    let chorus = a.sections.first { $0.kind == .chorus }
    #expect(chorus != nil)
    #expect(abs((chorus?.start ?? 0) - (0.2 + 24 * 2)) < 2.1, "припев \(chorus?.start ?? -1)")
    #expect(a.duration > 120)
}

@Test func unityIsTransparent() {
    let m = Mixer()
    let src = makeTrack(bpm: 120, offset: 0.2, bars: 8)
    let copy = Array(src.left)
    m.load(src, deck: 0, trim: 1)
    m.play(0, true)
    let out = m.renderOffline(seconds: 4)[0]
    // Громкость на выходе та же: разделение на полосы и лимитер ничего не портят.
    let a = rms(copy[44100..<150000]), b = rms(out[44100..<150000])
    #expect(abs(20 * log10(b / a)) < 0.4, "\(20 * log10(b / a)) дБ")
}

/// Главная проверка: удары второго трека попадают в удары первого.
@Test(arguments: [(120.0, 120.0), (124.0, 120.0), (120.0, 127.0), (100.0, 94.0), (128.0, 65.0)])
func beatsLandTogether(bpmA: Double, bpmB: Double) throws {
    let m = Mixer()
    let offA = 0.3, offB = 0.45
    // Первый щёлкает снизу, второй сверху: разделяем их фильтром по выходу.
    m.load(clicks(bpm: bpmA, offset: offA, count: 80, freq: 300), deck: 0, trim: 1)
    m.load(clicks(bpm: bpmB, offset: offB, count: 80, freq: 5000), deck: 1, trim: 1)
    let factor = [1, 2, 0.5].min { abs(bpmA / (bpmB * $0) - 1) < abs(bpmA / (bpmB * $1) - 1) }!
    let tempo = bpmA / (bpmB * factor)
    let beat = 60 / bpmA
    let exit = offA + 8 * beat
    let plan = TransitionPlan(
        from: 0, style: .smooth, moment: .soon, exit: exit, entry: offB, entryDelay: 0, length: 32 * beat, tempo: tempo,
        tempoGlide: 0, echoTime: 0.3, beat: beat, beatMatched: true, lanes: [], score: 0, reasons: [])
    m.arm(plan)
    m.play(0, true)
    let out = m.renderOffline(seconds: exit + 30 * beat)[0]
    // Верх: разность соседних отсчётов глушит 300 Гц.
    var hi = [Float](repeating: 0, count: out.count)
    for i in 2..<out.count { hi[i] = abs(out[i] - 2 * out[i - 1] + out[i - 2]) }
    let delay = 64.0 / mixRate
    var worst = 0.0
    let stepB = factor == 0.5 ? 0.5 : 1.0 // у второго трека удары чаще или реже
    var k = factor == 2 ? 2.0 : 1.0
    while k < 28 {
        let t = exit + k * beat + delay
        let a = Int((t - 0.03) * mixRate), b = Int((t + 0.03) * mixRate)
        let window = hi[a..<b]
        let top = window.max()!
        let on = window.firstIndex { $0 > top * 0.35 }!
        worst = max(worst, abs(Double(on) / mixRate - t))
        k += factor == 2 ? 2 : max(1, stepB)
    }
    print("A", bpmA, "B", bpmB, "tempo", tempo, "worst ms", worst * 1000)
    #expect(worst < 0.013, "расхождение \(worst * 1000) мс")
}

@Test func loopStaysOnGrid() {
    let m = Mixer()
    m.load(clicks(bpm: 120, offset: 0, count: 60, freq: 1000), deck: 0, trim: 1)
    m.loop(0, 2.0...4.0)
    m.play(0, true)
    let out = m.renderOffline(seconds: 14)[0]
    #expect(m.deck(0).position / mixRate < 4.1)
    for k in 1..<27 {
        let t = Int((Double(k) * 0.5 + 64 / mixRate) * mixRate)
        let w = out[(t - 1500)..<(t + 1500)]
        let on = w.firstIndex { abs($0) > 0.15 }
        #expect(on != nil && abs(on! - t) < 90, "удар \(k): \((on ?? 0) - t)")
    }
}

@Test(arguments: MixStyle.allCases)
func everyStyleFinishesClean(style: MixStyle) throws {
    let pa = makeTrack(bpm: 124, offset: 0.2), pb = makeTrack(bpm: 121, offset: 0.35, root: 247)
    let a = MixTrack(analysis: Analyzer.analyze(pa)), b = MixTrack(analysis: Analyzer.analyze(pb))
    let plans = Planner.plans(from: a, deck: 0, position: 30, rate: 1, to: b, style: style)
    let plan = try #require(plans.first)
    print(style.rawValue, plans.map { "\($0.moment.rawValue) exit \(String(format: "%.2f", $0.exit)) entry \(String(format: "%.2f", $0.entry)) len \(String(format: "%.1f", $0.length)) score \(String(format: "%.2f", $0.score)) \($0.reasons)" })
    let m = Mixer()
    m.load(pa, deck: 0, trim: a.analysis.trim)
    m.load(pb, deck: 1, trim: b.analysis.trim)
    m.seek(0, seconds: 30)
    m.play(0, true)
    m.arm(plan)
    let seconds = plan.exit - 30 + plan.length + plan.tempoGlide + 4
    let out = m.renderOffline(seconds: seconds)[0]
    #expect(m.mix.finished == 1 && m.mix.phase == 0)
    #expect(!m.deck(0).playing && m.deck(1).playing)
    let s = m.deck(1).params
    #expect(abs(s.7 - 1) < 0.001, "темп вернулся")
    #expect(abs(s.0 - 1) < 0.01 && abs(s.1 - 1) < 0.01 && abs(s.4) < 0.01, "ручки в норме \(s)")
    #expect(out.allSatisfy { $0.isFinite && abs($0) <= 0.99 })
    // Нет провалов в тишину дольше полусекунды.
    let block = 22050
    for i in stride(from: block, to: out.count - block, by: block) { #expect(rms(out[i..<(i + block)]) > 0.008, "тишина на \(Double(i) / mixRate)") }
}

/// В середине песни сменился бит: 140, потом 155.
@Test func findsBeatSwitch() {
    let a = makeTrack(bpm: 140, offset: 0.1, bars: 40), b = makeTrack(bpm: 155, offset: 0, bars: 56)
    let cut = Int((0.1 + 36 * 240 / 140.0) * mixRate), start = Int(4 * 240 / 155.0 * mixRate)
    let n = cut + b.frames - start
    let pcm = PCM(frames: n)
    for c in 0..<2 {
        (pcm.samples! + c * n).update(from: a.samples! + c * a.frames, count: cut)
        (pcm.samples! + c * n + cut).update(from: b.samples! + c * b.frames + start, count: b.frames - start)
    }
    let r = Analyzer.analyze(pcm)
    #expect(r.grids.count == 2, "\(r.grids)")
    #expect(abs(r.grids[0].bpm - 140) < 0.05 && abs(r.grids.last!.bpm * (r.grids.last!.bpm < 100 ? 2 : 1) - 155) < 0.05)
    #expect(abs(r.grids.last!.start - Double(cut) / mixRate) < 1)
}

/// Время ударов на выходе, если слышно только одну деку.
private func onsets(_ plan: TransitionPlan, _ pa: PCM, _ pb: PCM, hear: Int, seek: Double, seconds: Double) -> [Double] {
    var p = plan
    p.lanes = plan.lanes.filter { $0.param == DJ_TEMPO }
    p.drums = nil
    let m = Mixer()
    m.load(pa, deck: 0, trim: hear == 0 ? 1 : 0)
    m.load(pb, deck: 1, trim: hear == 1 ? 1 : 0)
    m.seek(0, seconds: seek)
    m.play(0, true)
    m.arm(p)
    let x = m.renderOffline(seconds: seconds)[0]
    var out: [Double] = [], i = 0
    while i < x.count {
        if abs(x[i]) > 0.12 { out.append(Double(i) / mixRate); i += Int(0.2 * mixRate) } else { i += 1 }
    }
    return out
}

/// Весь путь целиком: разбор, план и звук. Удары обоих треков должны совпасть, даже если темпы далеко.
@Test(arguments: [(124.0, 121.0), (123.0, 139.0), (139.0, 123.0), (128.0, 118.0), (90.0, 172.0)])
func plannedMixIsLocked(bpmA: Double, bpmB: Double) throws {
    let a = MixTrack(analysis: Analyzer.analyze(makeTrack(bpm: bpmA, offset: 0.2))), b = MixTrack(analysis: Analyzer.analyze(makeTrack(bpm: bpmB, offset: 0.35, root: 247)))
    for style in [MixStyle.drop, .smooth, .words] {
        let plan = try #require(Planner.plans(from: a, deck: 0, position: 20, rate: 1, to: b, style: style).first)
        let seek = max(0, plan.exit - 1), end = plan.exit - seek + plan.length
        let ca = clicks(bpm: bpmA, offset: 0.2, count: 256, freq: 2000), cb = clicks(bpm: bpmB, offset: 0.35, count: 256, freq: 2000)
        let one = onsets(plan, ca, cb, hear: 0, seek: seek, seconds: end - 0.1), two = onsets(plan, clicks(bpm: bpmA, offset: 0.2, count: 256, freq: 2000), clicks(bpm: bpmB, offset: 0.35, count: 256, freq: 2000), hear: 1, seek: seek, seconds: end - 0.1)
        let from = plan.exit - seek + plan.entryDelay + 0.1
        let few = one.filter { $0 > from }.count <= two.filter { $0 > from }.count ? (one, two) : (two, one)
        let errors = few.0.filter { $0 > from }.map { t in few.1.map { abs($0 - t) }.min() ?? 9 }
        let worst = errors.max() ?? 9
        print("вместе", bpmA, bpmB, style.rawValue, "ударов", errors.count, "худший мс", Int(worst * 1000), "разгон", plan.entryDelay, "темп", plan.tempo)
        #expect(errors.count >= 8 && worst < 0.022)
    }
}

/// Припев нельзя обрывать: ждём его конца.
@Test func waitsForChorusEnd() throws {
    let a = MixTrack(analysis: Analyzer.analyze(makeTrack(bpm: 124, offset: 0.2))), b = MixTrack(analysis: Analyzer.analyze(makeTrack(bpm: 126, offset: 0.2)))
    let chorus = try #require(a.analysis.sections.first { $0.kind == .chorus })
    for into in [2.0, 8, 14, 20] {
        let p = Planner.plans(from: a, deck: 0, position: chorus.start + into, rate: 1, to: b)[0]
        let handover = p.exit + p.drop // темпы почти равны
        print("припев", chorus.start, chorus.end, "позиция", chorus.start + into, "передача", handover, p.style.rawValue, p.reasons)
        #expect(handover > chorus.end - 1.5, "оборвали припев на \(handover), конец в \(chorus.end)")
    }
}

/// Мост: барабаны не замолкают, новый трек бьёт точно в конце счёта.
@Test func bridgeKeepsTheBeat() throws {
    let pa = makeTrack(bpm: 78, offset: 0.2), pb = makeTrack(bpm: 127, offset: 0.35, root: 247)
    let a = MixTrack(analysis: Analyzer.analyze(pa)), b = MixTrack(analysis: Analyzer.analyze(pb))
    let plan = try #require(Planner.plans(from: a, deck: 0, position: 20, rate: 1, to: b, style: .bridge).first)
    #expect(plan.style == .bridge)
    let d = try #require(plan.drums)
    // Счёт ударов сходится ровно к вступлению.
    let beats = d.rampFrom * d.bpmFrom / 60 + (d.rampTo - d.rampFrom) * (d.bpmFrom + d.bpmTo) / 120
    // После разгона барабаны ещё несколько ударов ведут нового, пока он поднимается.
    #expect(abs(beats + (plan.drop - d.rampTo) * d.bpmTo / 60 - Double(d.beats)) < 1e-6 && plan.entryDelay > d.rampTo - 1 && plan.entryDelay <= plan.drop)
    let m = Mixer()
    m.load(pa, deck: 0, trim: 0); m.load(pb, deck: 1, trim: 0)
    m.seek(0, seconds: plan.exit - 1); m.play(0, true); m.arm(plan)
    let x = m.renderOffline(seconds: 1 + plan.length)[0]
    let step = 60 / min(d.bpmFrom, d.bpmTo)
    for t in stride(from: 1.05, to: 1 + plan.drop - step, by: step) { #expect(rms(x[Int(t * mixRate)..<Int((t + step) * mixRate)]) > 0.05, "барабаны пропали на \(t)") }
}

/// «Бас и слова»: после смены от первого трека слышен только низ, а второй звучит с первого слова.
@Test func wordsOverBass() throws {
    let pa = makeTrack(bpm: 124, offset: 0.2), pb = makeTrack(bpm: 126, offset: 0.35, root: 247)
    let B = Analyzer.analyze(pb), sing = B.main.barTime(24) - 0.3 // затакт: голос чуть раньше сильной доли
    let a = MixTrack(analysis: Analyzer.analyze(pa)), b = MixTrack(analysis: B, vocals: [sing...(sing + 20)])
    let plan = try #require(Planner.plans(from: a, deck: 0, position: 20, rate: 1, to: b, style: .words).first)
    #expect(plan.style == .words)
    #expect(abs(plan.arrive - (sing + 0.3)) < 0.05, "вступает на \(plan.arrive), слова на \(sing), сетка \(b.analysis.main.firstDownbeat) \(b.analysis.main.bpm), зацепки \(b.wordCues)")
    /// Громкость низа и верха одной деки.
    func bands(_ deck: Int, _ from: Double, _ to: Double) -> (low: Float, high: Float) {
        var p = plan; p.drums = nil
        let m = Mixer()
        // Дека забирает звук себе, поэтому каждый раз нужен новый.
        m.load(makeTrack(bpm: 124, offset: 0.2), deck: 0, trim: deck == 0 ? 1 : 0); m.load(makeTrack(bpm: 126, offset: 0.35, root: 247), deck: 1, trim: deck == 1 ? 1 : 0)
        let seek = plan.exit - 1
        m.seek(0, seconds: seek); m.play(0, true); m.arm(p)
        let x = m.renderOffline(seconds: 1 + to)[0]
        var lp: Float = 0, hp: Float = 0, low: [Float] = [], high: [Float] = []
        for (i, v) in x.enumerated() {
            lp += 0.02 * (v - lp); hp += 0.15 * (v - hp)
            if i > Int((1 + from) * mixRate) { low.append(lp); high.append(v - hp) }
        }
        return (rms(low[...]), rms(high[...]))
    }
    let D = plan.drop, beat = plan.beat, E = plan.length - beat
    let before = bands(0, D - 4 * beat, D - beat), after = bands(0, D + beat, E - beat)
    let voice = bands(1, D + beat, E - beat), full = bands(1, E + beat * 0.2, E + 8 * beat)
    print("вступает", plan.arrive, "голос", sing, "сетка", b.analysis.main.firstDownbeat, b.analysis.main.bpm, "зацепки", b.wordCues.map { "\($0.bar) \($0.sing)" })
    print("первый до/после", before, after, "второй до/после баса", voice, full)
    #expect(after.low > before.low * 0.5 && after.high < before.high * 0.5)
    #expect(voice.high > full.high * 0.3 && voice.low < full.low * 0.6)
}
