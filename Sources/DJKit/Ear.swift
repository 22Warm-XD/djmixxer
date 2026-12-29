import AVFoundation
import Foundation
#if canImport(MusicUnderstanding)
import MusicUnderstanding
#endif

/// Второе мнение о песне: его даёт сама macOS 27, без интернета. Хранится рядом с моим разбором.
/// Если системы нет или она не справилась, всё работает по-старому.
public struct Ear: Codable, Sendable {
    public static let version = 1
    public var version = Ear.version
    public var bpm: Double
    public var beats: [Double]
    public var bars: [Double]
    /// Начала музыкальных фраз (обычно два такта) и больших частей.
    public var phrases: [Double]
    public var parts: [Double]
    /// Колесо Camelot, как в TrackAnalysis.
    public var camelot: Int?
    public var major: Bool?
    /// Где поют, где бьют барабаны, где есть бас.
    public var voice: [Span]
    public var drums: [Span]
    public var bass: [Span]
    /// Насколько точнее удары этой разметки ложатся на настоящие бочку и малый. Больше 1: точнее моей.
    public var vote: Double = 1

    public struct Span: Codable, Sendable, Hashable {
        public var start: Double, end: Double
        public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
    }

    static let notes = ["c": 0, "cSharp": 1, "dFlat": 1, "d": 2, "dSharp": 3, "eFlat": 3, "e": 4, "f": 5, "fSharp": 6, "gFlat": 6, "g": 7, "gSharp": 8, "aFlat": 8, "a": 9, "aSharp": 10, "bFlat": 10, "b": 11]
    static func wheel(_ note: Int, major: Bool) -> Int { (((major ? note : (note + 3) % 12) * 7 + 7) % 12) + 1 }

    /// Умеет ли эта система слушать музыку.
    public static var able: Bool {
        #if canImport(MusicUnderstanding)
        if #available(macOS 27, *) { return true }
        #endif
        return false
    }

    /// Слушает файл. nil = системе это не по силам.
    public static func listen(_ file: URL, _ pcm: PCM, _ mine: TrackAnalysis) async -> Ear? {
        #if canImport(MusicUnderstanding)
        guard #available(macOS 27, *) else { return nil }
        guard let s = try? await MusicUnderstandingSession(asset: AVURLAsset(url: file)) else { return nil }
        let r = await withTaskCancellationHandler {
            try? await s.analyze(for: [.rhythm, .key, .structure, .instrumentActivity])
        } onCancel: { Task { await s.cancel() } }
        guard let r, !Task.isCancelled else { return nil }
        func spans(_ x: [CMTimeRange]?) -> [Span] { (x ?? []).compactMap { let a = $0.start.seconds, b = $0.end.seconds; return a.isFinite && b.isFinite && b > a ? Span(a, b) : nil } }
        func times(_ x: [CMTime]?) -> [Double] { (x ?? []).map(\.seconds).filter(\.isFinite).sorted() }
        var length: [String: Double] = [:]
        for k in r.key?.ranges ?? [] { length["\(k.value.tonic.rawValue) \(k.value.mode == .major)", default: 0] += max(0, k.range.duration.seconds) }
        let key = length.max { $0.value < $1.value }?.key.split(separator: " "), note = key.flatMap { notes[String($0[0])] }, major = key.map { $0[1] == "true" }
        var e = Ear(bpm: Double(r.rhythm?.beatsPerMinute ?? 0), beats: times(r.rhythm?.beats), bars: times(r.rhythm?.bars),
                    phrases: spans(r.structure?.phrases).map(\.start), parts: spans(r.structure?.sections).map(\.start),
                    camelot: note.map { wheel($0, major: major!) }, major: note == nil ? nil : major,
                    voice: spans(r.instrumentActivity?.ranges[.vocal]), drums: spans(r.instrumentActivity?.ranges[.drum]), bass: spans(r.instrumentActivity?.ranges[.bass]))
        e.vote = Pulse(pcm).compare(e.beats, mine.main)
        return e
        #else
        return nil
        #endif
    }

    /// Где поют, кусками по музыкальным фразам. Отдельных строчек система не различает.
    public var sung: [ClosedRange<Double>] {
        voice.filter { $0.start >= 0 && $0.end < 1e5 && $0.end - $0.start > 0.8 }.flatMap { v -> [ClosedRange<Double>] in
            let cuts = [v.start] + phrases.filter { $0 > v.start + 1 && $0 < v.end - 1 } + [v.end]
            return zip(cuts, cuts.dropFirst()).compactMap { $1 - $0 > 0.2 ? $0...($1 - 0.05) : nil }
        }
    }
}

/// Судья для ударов: слушает, где в записи на самом деле бьют бочка (35–110 Гц) и малый с тарелками (1,5–6 кГц).
struct Pulse {
    private let kick: [Float], snare: [Float], rate: Double

    init(_ pcm: PCM) {
        let n = pcm.frames, l = pcm.left, r = pcm.right, h = Int(mixRate / 200)
        rate = mixRate / Double(h)
        func rises(_ lo: Double, _ hi: Double) -> [Float] {
            func make(_ f: Double, high: Bool) -> (Double, Double, Double, Double, Double) {
                let w = 2 * Double.pi * f / mixRate, a = sin(w) / 2.0.squareRoot(), c = cos(w), a0 = 1 + a
                let b = high ? (1 + c) / 2 : (1 - c) / 2
                return (b / a0, (high ? -2 : 2) * b / a0, b / a0, -2 * c / a0, (1 - a) / a0)
            }
            let f = [make(lo, high: true), make(hi, high: false)]
            var z = [0.0, 0, 0, 0], out: [Float] = [], sum = 0.0
            out.reserveCapacity(n / h)
            for i in 0..<n {
                var v = Double(l[i] + r[i]) * 0.5
                for k in 0..<2 {
                    let y = f[k].0 * v + z[k * 2]
                    z[k * 2] = f[k].1 * v - f[k].3 * y + z[k * 2 + 1]
                    z[k * 2 + 1] = f[k].2 * v - f[k].4 * y
                    v = y
                }
                sum += v * v
                if i % h == h - 1 { out.append(Float((sum / Double(h)).squareRoot())); sum = 0 }
            }
            return out.indices.map { max(0, out[$0] - ($0 >= 3 ? out[$0 - 3] : 0)) }
        }
        kick = rises(35, 110); snare = rises(1500, 6000)
    }

    private func mean(_ o: [Float], _ t: [Double]) -> Double {
        var s = 0.0, n = 0.0
        for x in t { let c = Int(x * rate); if c > 5, c + 6 < o.count { s += Double(o[(c - 5)...(c + 5)].max()!); n += 1 } }
        return n > 0 ? s / n : 0
    }

    /// Во сколько раз удары `beats` попадают в бочку и малый точнее, чем сетка `g`.
    func compare(_ beats: [Double], _ g: TrackAnalysis.Grid) -> Double {
        let his = beats.filter { $0 >= g.start && $0 < g.end }
        guard his.count > 20, g.bpm > 20 else { return 0 }
        let first = ((g.start - g.firstDownbeat) / g.beat).rounded(.up)
        let mine = stride(from: g.firstDownbeat + first * g.beat, to: g.end, by: g.beat).map { $0 }
        let a = mean(kick, his) * mean(snare, his), b = mean(kick, mine) * mean(snare, mine)
        return b > 1e-14 ? min(100, a / b) : a > 1e-14 ? 100 : 1
    }
}

extension TrackAnalysis {
    /// Мой разбор, исправленный вторым мнением. Точность сетки остаётся моей, от системы берём то, в чём она сильнее.
    public func tuned(_ ear: Ear?, _ lyrics: Lyrics? = nil) -> TrackAnalysis { heard(ear, lyrics).counted(ear, lyrics) }

    private func heard(_ ear: Ear?, _ lyrics: Lyrics?) -> TrackAnalysis {
        guard var ear, ear.version == Ear.version else { return self }
        let inside = { (t: Double) in t >= 0 && t <= duration + 1 }
        ear.beats = ear.beats.filter(inside)
        ear.bars = ear.bars.filter(inside)
        var out = self
        // Тональность: проверено сдвигом песен по высоте, система не ошибается там, где ошибался я.
        if let c = ear.camelot, (1...12).contains(c), let m = ear.major { out.camelot = c; out.major = m }
        // Биты: спорим только там, где сетка одна и темп тот же.
        guard grids.count == 1, ear.beats.count > 20, abs(ear.bpm / main.bpm - 1) < 0.012 else { return out }
        let g = main
        func offset(_ t: [Double]) -> Double {
            // Средний сдвиг по кругу, в долях удара.
            let v = t.reduce(into: (0.0, 0.0)) { let p = 2 * Double.pi * ($1 - g.firstDownbeat) / g.beat; $0.0 += cos(p); $0.1 += sin(p) }
            return atan2(v.1, v.0) / (2 * .pi)
        }
        let off = offset(ear.beats)
        var first = g.firstDownbeat
        if abs(off) > 0.3 {
            // Мы разошлись на полудара. Верим тому, кто попадает в настоящую бочку.
            guard ear.vote > 1.15 else { return out }
            first += off * g.beat
        }
        // Начало такта.
        if ear.bars.count > 10 {
            var count = [0, 0, 0, 0]
            for b in ear.bars { let n = Int(((b - first) / g.beat).rounded()); count[((n % 4) + 4) % 4] += 1 }
            let k = count.indices.max { count[$0] < count[$1] }!
            // В сильной доле ошибаемся оба примерно одинаково часто, поэтому решает текст: строчки начинаются около неё.
            if k != 0, Double(count[k]) > Double(ear.bars.count) * 0.7, let l = lyrics?.fitted(to: duration), l.synced {
                let sung = l.lines.map(\.time).filter { $0 > g.start && $0 < g.end }
                func near(_ from: Double) -> Double {
                    Double(sung.count { let x = ($0 - from) / g.beat; let p = x - (x / 4).rounded(.down) * 4; return p > 2.9 || p < 0.6 }) / Double(max(1, sung.count))
                }
                if sung.count >= 12, near(first + Double(k) * g.beat) > near(first) + 0.1 { first += Double(k) * g.beat }
            }
        }
        while first > g.bar * 0.99 { first -= g.bar }
        guard abs(first - g.firstDownbeat) > 0.02 else { return out }
        out.grids[0].firstDownbeat = first
        return out.rebarred()
    }

    /// Сетка сдвинулась: такты, их громкость и границы частей переезжают вместе с ней.
    func rebarred() -> TrackAnalysis {
        var out = self
        let g = grids[0], old = zip(barStarts, barEnergy).map { ($0, $1) }
        guard old.count > 1 else { return out }
        let n = max(1, Int((g.end - g.firstDownbeat) / g.bar + 0.02))
        out.barStarts = (0..<n).map(g.barTime)
        var j = 0
        out.barEnergy = out.barStarts.map { t in
            while j + 2 < old.count, old[j + 1].0 <= t { j += 1 }
            let k = min(1, max(0, (t - old[j].0) / max(0.01, old[j + 1].0 - old[j].0)))
            return old[j].1 * Float(1 - k) + old[j + 1].1 * Float(k)
        }
        for i in 1..<max(1, out.sections.count) {
            let t = min(duration, max(out.sections[i - 1].start, g.barTime(g.barIndex(out.sections[i].start))))
            out.sections[i].start = t
            out.sections[i - 1].end = t
        }
        return out
    }
}

/// Система после каждой песни оставляет себе около 30 МБ и не отдаёт: за вечер набежали бы гигабайты.
/// Поэтому песню слушает отдельный процесс, та же программа без окна. Послушал и закрылся, память вернулась.
/// Если он упадёт, музыка этого не заметит: песня останется с моим разбором.
public enum EarHelper {
    /// Чем слушать. Задаёт программа при запуске, в тестах пусто: там слушаем на месте.
    nonisolated(unsafe) public static var program: URL?
    static let flag = "--ear"

    /// Программу позвали только послушать песню. Тогда окна не будет, и сюда управление не вернётся.
    public static func serveIfAsked() {
        let a = CommandLine.arguments
        guard a.count == 5, a[1] == flag else { return }
        // Хозяин закрылся или упал: труба рвётся, и помощник уходит следом.
        Thread.detachNewThread { while let d = try? FileHandle.standardInput.read(upToCount: 1), !d.isEmpty {}; _exit(3) }
        Task.detached(priority: .userInitiated) {
            let file = URL(filePath: a[2])
            guard let d = try? Data(contentsOf: URL(filePath: a[3])), let mine = try? JSONDecoder().decode(TrackAnalysis.self, from: d),
                  let pcm = try? PCM.decode(file), let e = await Ear.listen(file, pcm, mine), let out = try? JSONEncoder().encode(e),
                  (try? out.write(to: URL(filePath: a[4]), options: .atomic)) != nil else { _exit(2) }
            _exit(0)
        }
        dispatchMain()
    }

    static func listen(_ file: URL, analysis: URL, hurry: Bool, limit: Double = 150) async -> Ear? {
        guard let program else { return nil }
        let out = FileManager.default.temporaryDirectory.appending(path: "ear-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process(), hold = Pipe()
        p.executableURL = program
        p.arguments = [flag, file.path, analysis.path, out.path]
        p.standardInput = hold; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.qualityOfService = hurry ? .userInitiated : .utility
        let box = Box(p)
        let fine = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                p.terminationHandler = { c.resume(returning: $0.terminationReason == .exit && $0.terminationStatus == 0) }
                do { try p.run() } catch { p.terminationHandler = nil; c.resume(returning: false); return }
                // Завис: ждать его вечно нельзя, за ним очередь.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + limit) { box.stop() }
                if Task.isCancelled { box.stop() }
            }
        } onCancel: { box.stop() }
        withExtendedLifetime(hold) {}
        guard fine, !Task.isCancelled, let d = try? Data(contentsOf: out) else { return nil }
        return try? JSONDecoder().decode(Ear.self, from: d)
    }

    private final class Box: @unchecked Sendable {
        private let p: Process
        init(_ p: Process) { self.p = p }
        func stop() { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }
}
