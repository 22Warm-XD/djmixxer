import AVFoundation

/// Готовые голоса на диске, без потерь. Отделять голос долго, поэтому у каждой песни это делается один раз:
/// дальше он читается за треть секунды. На песню уходит около 10 МБ, самые давние удаляются сами.
final class VoiceShelf: @unchecked Sendable {
    private let dir: URL, limit: Int, lock = NSLock()

    init(_ dir: URL, limit: Int = 4 << 30) {
        self.dir = dir; self.limit = limit
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Программу закрыли посреди записи: обрывок никому не нужен. Свежие не трогаем, их может писать другая копия.
        for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where u.lastPathComponent.hasSuffix(".tmp.caf") {
            if let at = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date.now.timeIntervalSince(at) > 600 { try? FileManager.default.removeItem(at: u) }
        }
    }

    /// Ключ включает размер и время файла: заменили песню другим файлом, старый голос к ней уже не подойдёт.
    private func place(_ key: String) -> URL {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return dir.appending(path: String(h, radix: 16) + ".caf")
    }

    func map(_ key: String) -> VoiceMap? {
        guard has(key), let data = try? Data(contentsOf: place(key).appendingPathExtension("json")),
              let map = try? JSONDecoder().decode(VoiceMap.self, from: data), map.version == VoiceMap.version else { return nil }
        return map
    }

    func saveMap(_ key: String, _ map: VoiceMap) {
        guard has(key) else { return }
        try? JSONEncoder().encode(map).write(to: place(key).appendingPathExtension("json"), options: .atomic)
    }

    func has(_ key: String) -> Bool { FileManager.default.fileExists(atPath: place(key).path) }

    func load(_ key: String) -> VoiceTrack? {
        let url = place(key)
        guard has(key) else { return nil }
        guard let v = read(url) else { if !Task.isCancelled { try? FileManager.default.removeItem(at: url) }; return nil } // файл испорчен, посчитаем заново
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
        return v
    }

    private func read(_ url: URL) -> VoiceTrack? {
        guard let f = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false), f.length > 0, f.processingFormat.channelCount == 2,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1 << 16) else { return nil }
        let v = VoiceTrack(frames: Int(f.length))
        guard let out = v.samples else { return nil }
        var at = 0
        while at < v.frames {
            guard !Task.isCancelled, (try? f.read(into: b)) != nil, b.frameLength > 0, let s = b.int16ChannelData else { return nil }
            let n = min(Int(b.frameLength), v.frames - at)
            for c in 0..<2 { (out + c * v.frames + at).update(from: s[c], count: n) }
            at += n
        }
        return v
    }

    /// Пишем рядом и подменяем целиком: оборванная запись не станет «готовым» голосом.
    func save(_ key: String, _ v: VoiceTrack) {
        guard let s = v.samples, v.frames > 0, !has(key), room else { return }
        let half = dir.appending(path: UUID().uuidString + ".tmp.caf")
        defer { try? FileManager.default.removeItem(at: half) }
        guard write(half, s, v.frames) else { return }
        try? FileManager.default.moveItem(at: half, to: place(key))
        trim()
    }

    private func write(_ url: URL, _ s: UnsafeMutablePointer<Int16>, _ frames: Int) -> Bool {
        let how: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: mixRate, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16]
        guard let f = try? AVAudioFile(forWriting: url, settings: how, commonFormat: .pcmFormatInt16, interleaved: false),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1 << 16) else { return false }
        var at = 0
        while at < frames {
            let n = min(1 << 16, frames - at)
            b.frameLength = AVAudioFrameCount(n)
            for c in 0..<2 { b.int16ChannelData![c].update(from: s + c * frames + at, count: n) }
            guard (try? f.write(from: b)) != nil else { return false }
            at += n
        }
        return true
    }

    /// Последние гигабайты диска не занимаем.
    private var room: Bool { ((try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max) > 5 << 30 }

    private func trim() {
        lock.withLock {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            var all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []).filter { $0.pathExtension == "caf" }.compactMap { u in
                (try? u.resourceValues(forKeys: keys)).map { (url: u, size: $0.fileSize ?? 0, at: $0.contentModificationDate ?? .distantPast) } }
            var sum = all.reduce(0) { $0 + $1.size }
            all.sort { $0.at < $1.at }
            for f in all.dropLast() where sum > limit { try? FileManager.default.removeItem(at: f.url); try? FileManager.default.removeItem(at: f.url.appendingPathExtension("json")); sum -= f.size }
        }
    }
}
