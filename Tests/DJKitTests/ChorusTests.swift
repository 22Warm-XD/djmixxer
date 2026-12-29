import Foundation
import Testing
@testable import DJKit

/// Песня без текста: куплеты разные, припев три раза одинаковый и чуть громче. Он и должен найтись.
@Test func chorusFoundBySound() {
    // Такт 2 с. Припевы: такты 16–24, 40–48, 64–72.
    let hot = [16..<24, 40..<48, 64..<72], bars = 80
    var at: [Double] = [], sound = Data(), g = Rand(seed: 5)
    func tone(_ i: Int) -> [UInt8] { var r = Rand(seed: UInt64(1000 + i)); return (0..<36).map { _ in UInt8(60 + r.next() % 90) } }
    for q in 0..<(bars * 4) {
        let chorus = hot.first { $0.contains(q / 4) }
        at.append(Double(q) * 0.5)
        let v = tone(chorus.map { q - $0.lowerBound * 4 } ?? 5000 + q)
        for (k, b) in v.enumerated() { sound.append(UInt8(min(255, Int(b) + (chorus != nil && k < 24 ? 20 : 0) + Int(g.next() % 12)))) }
    }
    var a = TrackAnalysis(duration: 160, grids: [.init(start: 0, end: 160, bpm: 120, firstDownbeat: 0, confidence: 1)], camelot: 1, major: false, loudness: -10,
                          sections: [.init(start: 0, end: 160, kind: .calm, energy: 0.5)], barStarts: (0..<bars).map { Double($0) * 2 }, barEnergy: .init(repeating: 0.5, count: bars), waveLow: [], waveMid: [], waveHigh: [])
    #expect(a.repeats().isEmpty)
    a.beats = .init(at: at, sound: sound)
    let s = a.shaped(nil).sections.filter { $0.kind == .chorus }
    #expect(s.map(\.start) == [32, 80, 128] && s.map(\.end) == [48, 96, 144])
    // Битые данные не роняют.
    a.beats = .init(at: at, sound: Data(count: 7)); #expect(a.repeats().isEmpty)
    a.beats = .init(at: at, sound: Data(count: at.count * 36)); _ = a.shaped(nil)
    a.beats = .init(at: at.map { _ in 3 }, sound: sound); _ = a.shaped(nil)
}

private struct Rand { var s: UInt64; init(seed: UInt64) { s = seed &* 0x9E3779B97F4A7C15 | 1 }; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s >> 20 } }

/// Насколько точно припев находится по звуку. Мерим на песнях, где он известен по тексту. CHORUS=1 LIB=/библиотека
@Test(.enabled(if: ProcessInfo.processInfo.environment["CHORUS"] != nil)) func chorusQuality() async throws {
    let env = ProcessInfo.processInfo.environment, root = URL(filePath: env["LIB"]!)
    func read<T: Decodable>(_ id: String, _ kind: String, _ t: T.Type) -> T? { (try? Data(contentsOf: root.appending(path: "info/\(id)\(kind).json"))).flatMap { try? JSONDecoder().decode(t, from: $0) } }
    var ids = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "tracks").path).filter { $0.hasSuffix(".mp3") }.map { String($0.dropLast(4)) }.sorted()
    ids = ids.filter { read($0, ".lyrics", Lyrics.self)?.hooks.isEmpty == false }
    ids = stride(from: 0, to: ids.count, by: max(1, ids.count / Int(env["CHORUS"]!)!)).map { ids[$0] }
    typealias R = ClosedRange<Double>
    func over(_ a: [R], _ b: [R]) -> Double { a.reduce(0) { r, x in r + b.reduce(0) { $0 + max(0, min(x.upperBound, $1.upperBound) - max(x.lowerBound, $1.lowerBound)) } } }
    func joined(_ h: [R]) -> [R] { var o: [R] = []; for x in h { if let l = o.last, x.lowerBound - l.upperBound < 6 { o[o.count - 1] = l.lowerBound...max(l.upperBound, x.upperBound) } else { o.append(x) } }; return o }
    var sum = [[Double]](repeating: [0, 0, 0, 0, 0], count: 2), n = 0.0
    await withTaskGroup(of: [[Double]]?.self) { g in
        var it = ids.makeIterator()
        func next() { if let id = it.next() { g.addTask {
            guard let raw = read(id, "", TrackAnalysis.self), let l = read(id, ".lyrics", Lyrics.self)?.fitted(to: raw.duration), let pcm = try? PCM.decode(root.appending(path: "tracks/\(id).mp3")) else { return nil }
            let ear = read(id, ".ear", Ear.self), h = joined(l.hooks)
            guard !h.isEmpty else { return nil }
            var a = raw.tuned(ear, l), out: [[Double]] = []
            for new in [false, true] {
                a.beats = new ? Analyzer.beats(pcm, raw) : nil
                let t0 = Date.now
                let d = a.shaped(nil, parts: ear?.parts ?? []).sections.filter { $0.kind.hot }.map { $0.start...$0.end }, took = Date.now.timeIntervalSince(t0) * 1000
                let o = over(d, h), all = d.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
                out.append([all > 0 ? o / all : 0, o / h.reduce(0) { $0 + $1.upperBound - $1.lowerBound }, Double(h.filter { over(d, [$0]) > 0.5 * ($0.upperBound - $0.lowerBound) }.count) / Double(h.count),
                            Double(h.filter { x in d.contains { abs($0.lowerBound - x.lowerBound) < a.main.bar * 1.2 } }.count) / Double(h.count), took])
            }
            return out
        } } }
        for _ in 0..<7 { next() }
        while let r = await g.next() { if let r { n += 1; for k in 0..<2 { for i in 0..<5 { sum[k][i] += r[k][i] } } }; next() }
    }
    for (k, name) in ["по громкости", "по повторам "].enumerated() { print("припевы", name, "| лишнего мало", String(format: "%.2f полнота %.2f найдено %.2f начало точно %.2f, %.0f мс", sum[k][0] / n, sum[k][1] / n, sum[k][2] / n, sum[k][3] / n, sum[k][4] / n), "песен", Int(n)) }
    #expect(sum[1][2] / n > 0.65)
}
