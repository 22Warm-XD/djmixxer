import AppKit
import DJKit

/// Страховка на вечер: если программа упала, она сама открывается и продолжает с того же места.
/// Рядом живёт крошечный помощник. Он ждёт, пока программа исчезнет, и если это был не обычный выход, запускает её снова.
@MainActor enum Rescue {
    struct Session: Codable {
        var tracks: [Track?], positions: [Double], playing: Bool, active: Int, at: Date, master: Float, auto: AppModel.AutoMode
        var played: [Track], seen: [String]
    }

    private static let env = ProcessInfo.processInfo.environment
    /// В проверочных копиях страховка выключена, чтобы их можно было спокойно закрывать.
    private static let on = env["DJ_ROOT"] == nil || env["DJ_RESCUE"] != nil
    private static let disk = DispatchQueue(label: "djmixxer.rescue", qos: .utility)
    private static var mark: URL?, term: DispatchSourceSignal?
    /// Падали много раз подряд: включаемся осторожно, без фоновой работы.
    static private(set) var careful = false
    /// Сколько раз упали за последние три минуты.
    static private(set) var falls = 0
    private static var store: Store?

    /// Вызывается при запуске. Возвращает, что играло, если прошлый раз программа упала.
    static func start(_ store: Store) -> Session? {
        guard on else { return nil }
        let m = store.root.appending(path: "running"), crashed = FileManager.default.fileExists(atPath: m.path)
        mark = m
        self.store = store
        var times = (store.load("falls", as: [Date].self) ?? []).filter { Date.now.timeIntervalSince($0) < 180 }
        if crashed { times.append(.now) }
        store.save(times, "falls")
        falls = times.count
        careful = falls >= 3
        try? Data().write(to: m)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { bye() } }
        signal(SIGTERM, SIG_IGN)
        let t = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        t.setEventHandler { MainActor.assumeIsolated { bye() }; exit(0) }
        t.resume()
        term = t
        watch(m, store.root)
        guard crashed, let s = store.load("session", as: Session.self), Date.now.timeIntervalSince(s.at) < 600 else { return nil }
        return s
    }

    /// Обычный выход: помощник ничего не запускает, а песни в работе ни в чём не виноваты.
    private static func bye() {
        if let mark { try? FileManager.default.removeItem(at: mark) }
        store?.settle()
    }

    private static func watch(_ mark: URL, _ root: URL) {
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        let extra = env["DJ_ROOT"] == nil ? "" : "-n -g --env DJ_ROOT=\"$4\" --env DJ_RESCUE=1"
        p.arguments = ["-c", "trap '' HUP INT TERM; while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; [ -f \"$2\" ] || exit 0; for i in 1 2 3 4 5; do /usr/bin/open \(extra) \"$3\" && exit 0; sleep 0.5; done", "djmixxer-rescue",
                       String(ProcessInfo.processInfo.processIdentifier), mark.path, Bundle.main.bundlePath, root.path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    static func save(_ s: Session, _ store: Store) {
        guard on else { return }
        disk.async { store.save(s, "session") }
    }
}
