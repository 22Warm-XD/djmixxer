import AVFoundation
import Testing
@testable import DJKit

/// Пишет папку с демо-треками для ручной проверки: DEMO=/путь swift test --filter writesDemo
@Test(.enabled(if: ProcessInfo.processInfo.environment["DEMO"] != nil)) func writesDemo() throws {
    let root = URL(filePath: ProcessInfo.processInfo.environment["DEMO"]!)
    let store = Store(root: root)
    let music = root.appending(path: "music")
    try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
    var list: [Track] = []
    for (name, color, bpm, note) in [("Северный ветер", "#e0533d", 124.0, 220.0), ("Снежный дроп", "#3d8ef4", 121, 247), ("Огни", "#8f5be8", 126, 196), ("Медленный снег", "#3fa66b", 98, 233)] {
        let pcm = makeTrack(bpm: bpm, offset: 0.25, bars: 56, root: note)
        let url = music.appending(path: "\(name).wav")
        let f = AVAudioFormat(standardFormatWithSampleRate: mixRate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: f.settings)
        let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(pcm.frames))!
        b.frameLength = b.frameCapacity
        for c in 0..<2 { b.floatChannelData![c].update(from: pcm.samples! + c * pcm.frames, count: pcm.frames) }
        try file.write(from: b)
        let t = Track(source: .file(path: url.path), title: name, artist: "Демо", duration: Double(pcm.frames) / mixRate, color: color)
        list.append(t)
        let bar = 240 / bpm
        let words = (8..<56).filter { $0 % 2 == 0 && !(40..<48).contains($0) }.map { b in
            let s = 0.25 + Double(b) * bar
            return String(format: "[%02d:%05.2f]", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) + (b >= 24 ? "Это припев, поют все вместе" : "Строчка куплета номер \(b)")
        }.joined(separator: "\n")
        try JSONEncoder().encode(Lyrics(lrc: words)).write(to: root.appending(path: "info/\(t.id).lyrics.json"))
    }
    store.save(list, "files")
}
