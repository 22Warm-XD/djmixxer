import AVFoundation
import Foundation
import MixCore
import Testing
@testable import DJKit

/// Готовый переход в файл, чтобы послушать ушами. DEMO=/библиотека PAIRS="А > Б; В > Г" OUT=/папка [AT=0.45] [DEMOSTYLE=voice]
@Test(.enabled(if: ProcessInfo.processInfo.environment["DEMO"] != nil)) func renderDemos() async throws {
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["DEMO"]!)), list = store.load("files", as: [Track].self) ?? [], out = URL(filePath: e["OUT"]!)
    for pair in e["PAIRS"]!.components(separatedBy: "; ") {
        let n = pair.components(separatedBy: " > ")
        guard n.count == 2, let t = list.first(where: { $0.title.hasPrefix(n[0]) }), let u = list.first(where: { $0.title.hasPrefix(n[1]) }) else { print("нет пары \(pair)"); continue }
        var a = try await store.prepare(t, account: nil), b = try await store.prepare(u, account: nil)
        let va = savedVoice(store, t, frames: a.1.frames), vb = savedVoice(store, u, frames: b.1.frames)
        a.0.stem = va != nil; b.0.stem = vb != nil
        guard let p = Planner.plans(from: a.0.mix, deck: 0, position: a.0.analysis.duration * (e["AT"].flatMap(Double.init) ?? 0.4), rate: 1, to: b.0.mix, style: e["DEMOSTYLE"].flatMap(MixStyle.init(rawValue:))).first else { continue }
        let m = Mixer()
        m.load(a.1, deck: 0, trim: a.0.analysis.trim); m.load(b.1, deck: 1, trim: b.0.analysis.trim)
        if let va { m.voice(0, va) }; if let vb { m.voice(1, vb) }
        let lead = min(max(10, p.lead + 1), p.exit) // темп начинает меняться раньше сведения, это тоже надо услышать
        // Та же старая песня без сведения: видно, какие скачки громкости её собственные.
        let alone = Mixer(); alone.load(try PCM.decode(store.file(for: t)!), // ядро забирает звук насовсем, поэтому контролю нужна своя копия
                                         deck: 0, trim: a.0.analysis.trim); alone.seek(0, seconds: p.exit - lead); alone.set(0, DJ_FADER, 1); alone.play(0, true)
        let own = alone.renderOffline(seconds: lead + p.length), sec = Int(mixRate)
        let level = (0..<own[0].count / sec).map { i -> Float in let q = own[0][(i * sec)..<((i + 1) * sec)]; return 10 * log10(max(1e-9, q.reduce(0) { $0 + $1 * $1 } / Float(sec))) }
        print("САМА \(t.title): " + zip(level.dropFirst(), level).enumerated().filter { $0.element.0 - $0.element.1 > 3 }.map { String(format: "%+.1f дБ на %d с", $0.element.0 - $0.element.1, $0.offset + 1) }.joined(separator: ", "))
        m.seek(0, seconds: p.exit - lead); m.play(0, true); m.arm(p)
        let x = m.renderOffline(seconds: lead + p.length + 14), frames = x[0].count
        let f = AVAudioFormat(standardFormatWithSampleRate: mixRate, channels: 2)!, buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for c in 0..<2 { let src = x[min(c, x.count - 1)]; for i in 0..<frames { let edge = min(1, Float(min(i, frames - i)) / Float(mixRate)); buf.floatChannelData![c][i] = src[i] * edge } }
        if e["LEVELS"] != nil {
            // Громкость по полсекунды: сведение, старая одна, старая одна с отделённым голосом.
            let split = Mixer(); split.load(try PCM.decode(store.file(for: t)!), deck: 0, trim: a.0.analysis.trim); if let v = savedVoice(store, t, frames: a.1.frames) { split.voice(0, v) }; split.seek(0, seconds: p.exit - lead); split.set(0, DJ_FADER, 1); split.play(0, true)
            let third = split.renderOffline(seconds: lead + p.length), half = Int(mixRate / 2)
            func db(_ y: [[Float]], _ i: Int) -> String { guard (i + 1) * half <= y[0].count else { return "  -  " }; var q: Float = 0; for c in y { for k in (i * half)..<((i + 1) * half) { q += c[k] * c[k] } }; return String(format: "%5.1f", 10 * log10(max(1e-9, q / Float(half * y.count)))) }
            print("УРОВНИ \(t.title) → \(u.title), сведение с \(lead) с, длина \(p.length), вход нового \(lead + p.entryDelay)")
            for i in 8..<34 { print(String(format: "%5.1f с  вместе ", Double(i) / 2) + db(x, i) + "  одна " + db(own, i) + "  одна с голосом " + db(third, i)) }
            for l in p.lanes { print("  \(l.toDeck ? "новая" : "старая") ручка \(l.param.rawValue): " + l.points.prefix(9).map { String(format: "%.1f:%.2f", $0.0, $0.1) }.joined(separator: " ")) }
        }
        let name = "\(t.title.prefix(18)) → \(u.title.prefix(18)) (\(p.style.title)).m4a".replacingOccurrences(of: "/", with: "-")
        let file = try AVAudioFile(forWriting: out.appending(path: name), settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: mixRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
        try file.write(from: buf)
        print(String(format: "ДЕМО %@: сведение с %.0f по %.0f с, новый поёт с %.0f с, темп старого ×%.3f, нового ×%.3f | ", name, lead, lead + p.length, lead + p.entryDelay + (p.enters - p.entry) / p.tempo, Double(p.lanes.first { !$0.toDeck && $0.param == DJ_TEMPO }?.points.last?.1 ?? 1), p.tempo) + p.reasons.joined(separator: ", "))
    }
}
