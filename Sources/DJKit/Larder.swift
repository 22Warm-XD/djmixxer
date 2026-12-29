import Foundation
import MixCore

/// Кладовая: песни, уже распакованные из mp3, и их отдельные голоса. Копия из памяти готова за сотую долю секунды,
/// а распаковывать заново каждый раз полсекунды, отделять голос секунд шесть.
final class Larder: @unchecked Sendable {
    private struct Jar { var pcm: PCM, voice: VoiceTrack?, used: Int
        var size: Int { pcm.frames * 8 + (voice?.frames ?? 0) * 4 }
    }
    private let lock = NSLock(), limit: Int, alarm = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
    private var jars: [String: Jar] = [:], turn = 0

    /// Четверть памяти мака, но не больше трёх гигабайт: это десятка два песен, дальше запас уже не помогает.
    init(limit: Int = min(3 << 30, Int(ProcessInfo.processInfo.physicalMemory / 4))) {
        self.limit = limit
        // Системе не хватает памяти: отдаём сами, пока она не начала выгружать на диск то, что сейчас играет.
        alarm.setEventHandler { [weak self] in
            guard let self else { return }
            shrink(alarm.data.contains(.critical) ? 0 : self.limit / 4)
        }
        alarm.resume()
    }
    deinit { alarm.cancel() }

    var size: Int { lock.withLock { jars.values.reduce(0) { $0 + $1.size } } }
    var songs: Int { lock.withLock { jars.count } }

    /// Только читать. Деке нужна своя копия, её звуковое ядро забирает насовсем.
    func pcm(_ key: String) -> PCM? { touch(key)?.pcm }
    func voice(_ key: String) -> VoiceTrack? { touch(key)?.voice }

    func put(_ key: String, _ pcm: PCM) {
        guard pcm.samples != nil, pcm.frames * 8 < limit / 6 else { return } // запись вечера на час сюда не влезет
        lock.withLock { turn += 1; jars[key] = Jar(pcm: pcm, voice: jars[key]?.voice, used: turn) }
        shrink(limit)
    }
    func put(_ key: String, voice: VoiceTrack) {
        guard voice.samples != nil else { return }
        lock.withLock { if jars[key] != nil { jars[key]!.voice = voice } }
        shrink(limit)
    }

    private func touch(_ key: String) -> Jar? {
        lock.withLock { guard jars[key] != nil else { return nil }; turn += 1; jars[key]!.used = turn; return jars[key] }
    }

    /// Выбрасываем то, к чему дольше всего не обращались.
    func shrink(_ to: Int) {
        var out: [Jar] = [] // память отдаём уже без замка
        lock.withLock {
            var all = jars.values.reduce(0) { $0 + $1.size }
            while all > to, let old = jars.min(by: { $0.value.used < $1.value.used }) { all -= old.value.size; out.append(old.value); jars[old.key] = nil }
        }
        out.removeAll()
    }
}

extension PCM {
    func copy() -> PCM {
        let c = PCM(frames: frames)
        if let from = samples, let to = c.samples { memcpy(to, from, frames * 2 * MemoryLayout<Float>.size) }
        return c
    }
}

extension VoiceTrack {
    func copy() -> VoiceTrack {
        let c = VoiceTrack(frames: frames)
        if let from = samples, let to = c.samples { memcpy(to, from, frames * 2 * MemoryLayout<Int16>.size) }
        return c
    }
}
