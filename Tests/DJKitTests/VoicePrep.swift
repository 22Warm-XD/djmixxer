import Foundation
import Testing
@testable import DJKit
/// Карты голоса для библиотеки: VOICE=/папка PART=0 OF=2 ONLY=сколько
@Test(.enabled(if: ProcessInfo.processInfo.environment["VOICE"] != nil)) func makeVoice() async throws {
    let e = ProcessInfo.processInfo.environment, root = URL(filePath: e["VOICE"]!), store = Store(root: root)
    let list = Array((store.load("files", as: [Track].self) ?? []).prefix(Int(e["ONLY"] ?? "") ?? 999)), part = Int(e["PART"] ?? "0")!, of = Int(e["OF"] ?? "1")!
    let start = Date.now
    for i in list.indices where i % of == part && Date.now.timeIntervalSince(start) < Double(e["LIMIT"] ?? "") ?? 1e9 {
        let at = root.appending(path: "info/\(list[i].id).voice.json")
        let keep = root.appending(path: "stems/\(list[i].id).s16")
        guard !FileManager.default.fileExists(atPath: keep.path), let f = store.file(for: list[i]) else { continue }
        let t0 = Date.now, pcm = try PCM.decode(f), t1 = Date.now
        guard let v = await Voice.split(pcm, workers: Int(e["WORKERS"] ?? "1")!) else { print("нет голоса", list[i].title); continue }
        let t2 = Date.now, m = Voice.map(v, pcm)
        try JSONEncoder().encode(m).write(to: at)
        try? FileManager.default.createDirectory(at: root.appending(path: "stems"), withIntermediateDirectories: true)
        try Data(bytes: v.samples!, count: v.frames * 4).write(to: keep)
        print(String(format: "голос %@: песня %.0f с, чтение %.1f, отделение %.1f, карта %.1f, громкость %.1f (песня %.1f) поют %.2f, кусков %d, доля %.2f", list[i].title, Double(pcm.frames) / mixRate, t1.timeIntervalSince(t0), t2.timeIntervalSince(t1), Date.now.timeIntervalSince(t2), m.loud, Analyzer.loudness(pcm), m.sung, m.lines.count, m.lines.reduce(0) { $0 + $1.upperBound - $1.lowerBound } / (Double(pcm.frames) / mixRate)))
    }
}

/// Готовый голос с диска, чтобы не отделять его в каждой проверке.
func savedVoice(_ store: Store, _ t: Track, frames: Int) -> VoiceTrack? {
    guard let d = try? Data(contentsOf: store.root.appending(path: "stems/\(t.id).s16")), d.count == frames * 4 else { return nil }
    let v = VoiceTrack(frames: frames)
    d.withUnsafeBytes { v.samples!.update(from: $0.bindMemory(to: Int16.self).baseAddress!, count: frames * 2) }
    return v
}
