import AVFoundation
import CoreAudio
import MixCore
import Synchronization

/// Выход звука: встроенные динамики, USB-карта за хабом, HDMI, наушники.
/// Колонки отвалились посреди песни: музыка сразу идёт дальше из мака, а когда колонки вернулись, сама переходит обратно.
/// Не открылись с первого раза: пробуем снова, пока не выйдет. Всё это не на главном потоке, окно не ждёт.
public final class Speaker: @unchecked Sendable {
    public struct Health: Sendable, Equatable {
        public var name = "", rate = 0.0, buffer = 0
        /// Сколько раз система не успела отдать звук вовремя. В зале это щелчок или дырка.
        public var gaps = 0
        /// Сколько раз выход открывали заново.
        public var restarts = 0
        /// Какую долю отведённого времени занял самый долгий расчёт звука, в процентах.
        public var load = 0
        /// Постоянное имя устройства, через которое играет зал.
        public var uid = ""
        /// Наушники в разъёме мака и все выходы, какие есть.
        public var jack: Out?, outs: [Out] = []
    }

    /// Один выход звука, как его видит мак.
    public struct Out: Sendable, Equatable {
        public enum Kind: Sendable { case mac, jack, usb, outside }
        public var uid: String, name: String, kind: Kind
        var far: Bool { kind == .usb || kind == .outside }
        public init(uid: String, name: String, kind: Kind) { self.uid = uid; self.name = name; self.kind = kind }
    }

    /// Куда играть залу. Когда в мак втыкают наушники, macOS сама переводит на них весь звук. Залу за ней идти нельзя: колонки замолчат.
    struct Route: Equatable {
        /// Вернувшиеся колонки и выбранное в программе.
        var lost: String?, chosen: String?
        /// Через что зал играл до этого, даже если программу с тех пор перезапускали.
        var back: String?
        /// Разъём наушников отдан диджею, зал туда не играет.
        var mine = true
        /// Выход, который macOS выбрала сама, потому что в разъёме что-то поменялось. Человек его не просил.
        var passed: String?
        private var system = "", jack: String?, jackAt = -1e9
        /// Имена карт. Постоянный номер у дешёвой карты зависит от гнезда: в другом порту хаба она вернётся уже под новым.
        private var names: [String: String] = [:]

        /// Это же устройство среди тех, что есть сейчас.
        func now(_ uid: String?, _ outs: [Out]) -> String? {
            guard let uid else { return nil }
            if outs.contains(where: { $0.uid == uid }) { return uid }
            guard let name = names[uid] else { return nil }
            let same = outs.filter { $0.kind == .usb && $0.name == name }
            return same.count == 1 ? same[0].uid : nil
        }
        /// Выбор до перезапуска. Карту помним всегда, а колонки в разъёме мака, только если программу открыли сразу же: завтра там могут быть наушники.
        mutating func recall(_ s: [String: Any]?, at time: Double) {
            guard let s, let uid = s["uid"] as? String else { return }
            if s["jack"] as? Bool == true {
                guard let at = s["at"] as? Double, abs(time - at) < 600 else { return }
                mine = false
            }
            chosen = uid; names[uid] = s["name"] as? String
        }

        /// Что изменилось с прошлого раза.
        mutating func see(_ outs: [Out], system now: String, hall: String, at time: Double, first: Bool = false) {
            for o in outs where o.kind == .usb { names[o.uid] = o.name }
            let plugged = outs.first { $0.kind == .jack }?.uid
            if first, plugged == nil, !mine { mine = true; chosen = nil } // пока программа была закрыта, колонки из разъёма вынули
            if plugged != jack, !first { jackAt = time }
            // Наушники вынули: в следующий раз они снова только для диджея.
            if plugged == nil, let old = jack { mine = true; if chosen == old { chosen = nil } }
            jack = plugged
            if now != system {
                let far = outs.contains { $0.uid == hall && $0.far }
                passed = far && time - jackAt < 4 && outs.contains { $0.uid == now && !$0.far } ? now : nil
                system = now
            }
        }
        /// macOS показывает на выход, куда залу не надо.
        func ignores(_ system: String, _ outs: [Out]) -> Bool { system == passed || mine && outs.contains { $0.uid == system && $0.kind == .jack } }
        func target(_ outs: [Out], system: String, hall: String) -> String? {
            for u in [lost, chosen] { if let u = self.now(u, outs) { return u } }
            guard ignores(system, outs) else { return system }
            let free = outs.filter { !(mine && $0.kind == .jack) }
            let was = self.now(hall, outs), before = self.now(back, outs)
            return (free.first { $0.uid == was } ?? free.first { $0.uid == before } ?? free.first { $0.kind == .usb } ?? free.first { $0.kind == .mac } ?? free.first)?.uid ?? system
        }
    }

    /// Общее со звуковым потоком. Замков тут нет: он не имеет права ждать.
    private final class Pulse: Sendable {
        let turn = Atomic<Int>(0), inside = Atomic<Bool>(false), calls = Atomic<Int>(0), worst = Atomic<Int>(0), frames = Atomic<Int>(0)
    }

    private let core: OpaquePointer, pulse = Pulse()
    private let queue = DispatchQueue(label: "djmixxer.sound", qos: .userInitiated)
    private let running = Atomic<Bool>(false), begun = Atomic<Bool>(false), shown = Mutex(Health())
    // Всё ниже трогает только `queue`.
    private var engine: AVAudioEngine?, watcher: NSObjectProtocol?, dog: DispatchSourceTimer?
    private var device = AudioDeviceID(0), uid = "", route = Route()
    private var closed = false, since = 0.0, own = true, retry = 0, retrying = false, seen = 0, still = 0, quiet = 0, told = 0, beat = 0
    private var state = Health(), overload: AudioObjectPropertyListenerBlock?, changed: AudioObjectPropertyListenerBlock?
    private var log: URL?
    /// Текст для человека: куда переключился звук.
    var onMove: (@Sendable (String) -> Void)?

    init(core: OpaquePointer) {
        self.core = core; route.back = UserDefaults.standard.string(forKey: "hall")
        route.recall(UserDefaults.standard.dictionary(forKey: Self.kept), at: Date.now.timeIntervalSince1970)
    }

    var isRunning: Bool { running.load(ordering: .relaxed) }
    /// Готовый снимок: окно никогда не ждёт, пока открывается карта.
    var health: Health { shown.withLock { $0 } }

    /// Первый запуск ждём, чтобы сразу сказать, если звука нет. Дальше всё чинится само в стороне.
    func start() throws {
        if isRunning { return }
        if begun.exchange(true, ordering: .relaxed) { return queue.async { [self] in if !isRunning { again("звук остановился") } } }
        try queue.sync {
            guard !closed else { return }
            listen()
            do { try open(target()) } catch { again(error.localizedDescription); throw error }
        }
    }

    func close() {
        queue.sync {
            closed = true
            dog?.cancel(); dog = nil
            if let changed { for s in Self.watched { var a = Self.address(s); AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, changed) } }
            changed = nil
            drop(wait: true)
        }
        while pulse.inside.load(ordering: .acquiring) { usleep(200) } // старый движок мог ещё досчитывать
    }

    /// Играть через это устройство, а не через выбранное в системе. `nil` = снова как в системе.
    public func use(_ uid: String?) { queue.async { [self] in route.chosen = uid; route.lost = nil; keep(); look() } }
    /// Разъём наушников только для диджея или вся музыка идёт туда.
    public func jack(mine: Bool) { queue.async { [self] in
        guard let j = state.jack else { return }
        route.mine = mine; route.lost = nil
        if !mine { route.chosen = j.uid } else if route.chosen == j.uid { route.chosen = nil }
        keep()
        if mine, uid == j.uid { again("наушники теперь отдельно") } else { look() }
    } }
    /// Записать выбор, чтобы после перезапуска посреди вечера музыка сразу пошла туда же.
    private static let kept = "hallPick"
    private func keep() {
        let d = UserDefaults.standard
        guard let o = Self.outs().first(where: { $0.uid == route.chosen }), o.far || o.kind == .jack else { return d.removeObject(forKey: Self.kept) }
        d.set(["uid": o.uid, "name": o.name, "jack": o.kind == .jack, "at": Date.now.timeIntervalSince1970], forKey: Self.kept)
    }
    func journal(_ url: URL) { queue.async { [self] in log = url } }

    // MARK: Открыть и закрыть

    private func open(_ id: AudioDeviceID) throws {
        drop(wait: false)
        guard id != 0 else { throw DJError("мак не видит ни одного выхода звука") }
        let e = AVAudioEngine(), format = AVAudioFormat(standardFormatWithSampleRate: mixRate, channels: 2)!
        try e.outputNode.auAudioUnit.setDeviceID(id)
        // Встроенным динамикам хватает 23 мс запаса. Звук через хаб делит провод с диском и экраном, ему даём вдвое больше: на слух кнопки не отстают.
        let rate = Self.number(id, kAudioDevicePropertyNominalSampleRate) ?? 48000.0, home = Self.inside(id)
        let buffer = Self.buffer(id, (home ? 1024 : 2048) * (rate > 100_000 ? 4 : rate > 50_000 ? 2 : 1))
        e.outputNode.auAudioUnit.maximumFramesToRender = AUAudioFrameCount(max(4096, buffer))
        let mine = pulse.turn.add(1, ordering: .acquiringAndReleasing).newValue
        let core = core, pulse = pulse, tick = Self.tick, soft = Int(mixRate * 0.04)
        var gone = 0
        let source = AVAudioSourceNode(format: format) { silent, _, count, list in
            let b = UnsafeMutableAudioBufferListPointer(list), n = Int(count)
            let l = b[0].mData!.assumingMemoryBound(to: Float.self), r = b[1].mData!.assumingMemoryBound(to: Float.self)
            // Прежний движок ещё может разок позвать нас во время переезда: двигать музыку имеет право только новый.
            guard pulse.turn.load(ordering: .acquiring) == mine, !pulse.inside.exchange(true, ordering: .acquiringAndReleasing) else {
                l.update(repeating: 0, count: n); r.update(repeating: 0, count: n); silent.pointee = true
                return noErr
            }
            let began = mach_absolute_time()
            dj_render(core, l, r, Int32(n))
            // Открылись посреди песни: громкость набираем за сотую долю секунды, без щелчка.
            if gone < soft { for i in 0..<n { let g = min(1, Float(gone + i) / Float(soft)); l[i] *= g; r[i] *= g }; gone += n }
            let spent = Double(mach_absolute_time() - began) * tick, share = Int(spent * mixRate / Double(max(1, n)) * 100)
            if share > pulse.worst.load(ordering: .relaxed) { pulse.worst.store(share, ordering: .relaxed) }
            pulse.frames.store(n, ordering: .relaxed)
            pulse.calls.add(1, ordering: .relaxed)
            pulse.inside.store(false, ordering: .releasing)
            return noErr
        }
        e.attach(source)
        e.connect(source, to: e.mainMixerNode, format: format)
        watcher = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self, weak e] _ in
            self?.queue.async { guard let self, let e, self.engine === e, !e.isRunning else { return }; self.again("устройство изменилось") }
        }
        engine = e; device = id; own = home; since = ProcessInfo.processInfo.systemUptime; uid = Self.text(id, kAudioDevicePropertyDeviceUID) ?? ""
        do { e.prepare(); try e.start() } catch { drop(wait: false); throw error }
        let heard: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, ProcessInfo.processInfo.systemUptime - since > 1 else { return } // при открытии заминка не слышна: громкость ещё набирается
            state.gaps += 1; publish()
        }
        var a = Self.address(kAudioDeviceProcessorOverload)
        if AudioObjectAddPropertyListenerBlock(id, &a, queue, heard) == noErr { overload = heard }
        state.name = Self.text(id, kAudioObjectPropertyName) ?? "звук"; state.rate = rate; state.buffer = buffer; state.uid = uid
        // Программу перезапустили посреди вечера, а в мак воткнуты наушники: по этой записи зал вернётся в свои колонки.
        if let o = state.outs.first(where: { $0.uid == uid }), o.kind != .jack { route.back = uid; UserDefaults.standard.set(uid, forKey: "hall") }
        retry = 0; still = 0; seen = pulse.calls.load(ordering: .relaxed)
        running.store(true, ordering: .relaxed)
        publish()
        note("открыт выход «\(state.name)», \(Int(rate)) Гц, запас \(buffer) отсчётов")
    }

    private func publish() { state.load = pulse.worst.load(ordering: .relaxed); shown.withLock { $0 = state } }

    private func drop(wait: Bool) {
        running.store(false, ordering: .relaxed)
        pulse.turn.add(1, ordering: .acquiringAndReleasing) // с этого мига прежний движок молчит
        if let watcher { NotificationCenter.default.removeObserver(watcher) }
        watcher = nil
        if let overload { var a = Self.address(kAudioDeviceProcessorOverload); AudioObjectRemovePropertyListenerBlock(device, &a, queue, overload) }
        overload = nil
        guard let old = engine else { return }
        engine = nil
        // Выдернутая карта иногда отвечает не сразу. Ждать её, пока зал стоит в тишине, нельзя.
        if wait { old.stop() } else { DispatchQueue.global(qos: .utility).async { old.stop() } }
    }

    /// Открыть заново. Не вышло: ещё раз чуть позже, и так, пока не получится.
    private func again(_ why: String) {
        guard !closed, !retrying else { return }
        running.store(false, ordering: .relaxed)
        if retry == 0 { state.restarts += 1; note("открываю заново: \(why)") }
        let was = uid, name = state.name
        do {
            try open(target())
            if uid != was, !was.isEmpty { move(from: name, wasLost: route.lost == was) }
            if uid == route.now(route.lost, state.outs) { route.lost = nil }
        } catch {
            retry += 1
            if retry == 1 || retry % 20 == 0 { note("не открылся (\(error.localizedDescription)), пробую дальше") }
            retrying = true
            queue.asyncAfter(deadline: .now() + min(1, 0.1 * Double(retry))) { [weak self] in guard let self else { return }; retrying = false; again(why) }
        }
    }

    private func move(from name: String, wasLost: Bool) {
        let text = wasLost ? "«\(name)» отключились, играю через «\(state.name)»" : "Звук идёт через «\(state.name)»"
        note(text); onMove?(text)
    }

    // MARK: Куда играть

    /// Вернувшиеся колонки важнее всего, потом выбранное в программе, потом то, что выбрано в системе. Наушники диджея не трогаем.
    private func target() -> AudioDeviceID {
        let outs = Self.outs(), system = Self.system()
        let first = uid.isEmpty
        route.see(outs, system: Self.text(system, kAudioDevicePropertyDeviceUID) ?? "", hall: uid, at: ProcessInfo.processInfo.systemUptime, first: first)
        state.jack = outs.first { $0.kind == .jack }; state.outs = outs
        return route.target(outs, system: Self.text(system, kAudioDevicePropertyDeviceUID) ?? "", hall: uid).flatMap(Self.find) ?? system
    }
    private static func system() -> AudioDeviceID { number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) ?? 0 }

    private static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]
    private func listen() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Хаб при подключении присылает пачку событий, пусть уляжется.
            self?.queue.asyncAfter(deadline: .now() + 0.15) { self?.look() }
        }
        changed = block
        for s in Self.watched { var a = Self.address(s); AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, block) }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.guardSound() }
        t.resume()
        dog = t
    }

    /// Список устройств или выбор в системе изменился.
    private func look() {
        guard begun.load(ordering: .relaxed), !closed, !retrying else { return }
        let id = Self.system(), now = Self.text(id, kAudioDevicePropertyDeviceUID) ?? "", outs = Self.outs()
        route.see(outs, system: now, hall: uid, at: ProcessInfo.processInfo.systemUptime)
        let j = outs.first { $0.kind == .jack }
        if state.jack != j, UserDefaults.standard.dictionary(forKey: Self.kept)?["jack"] as? Bool == true, route.mine { keep() } // колонки из разъёма вынули
        if state.jack != j { note(j == nil ? "наушники вынули" : "воткнули наушники «\(j!.name)»") }
        if state.jack != j || state.outs != outs { state.jack = j; state.outs = outs; publish() }
        if !uid.isEmpty, Self.find(uid) == nil {
            if !own { route.lost = uid }
            return again("выход «\(state.name)» пропал")
        }
        if route.now(route.lost, outs) != nil { return again("колонки вернулись") }
        if let chosen = route.now(route.chosen, outs) { if chosen != uid { again("выбран другой выход") }; return }
        // Наушники диджея и то, что macOS переключила сама, не в счёт.
        if route.ignores(now, outs) { return }
        // Человек сам выбрал в системе другое: слушаемся и про пропавшие колонки забываем.
        if id != 0, id != device { route.lost = nil; again("в системе выбран другой выход") }
    }

    /// Раз в секунду: идёт ли звук на самом деле.
    private func guardSound() {
        guard !closed, !retrying else { return }
        let n = pulse.calls.load(ordering: .relaxed)
        still = n == seen ? still + 1 : 0
        seen = n; beat += 1
        if beat % 60 == 0, !route.mine { keep() }
        if engine?.isRunning != true { again("звук остановился") } else if still >= 2 { still = 0; again("звук замер") }
        if state.gaps != told { note("провалов звука: \(state.gaps) (+\(state.gaps - told)), расчёт занимает до \(pulse.worst.load(ordering: .relaxed))% времени"); told = state.gaps; quiet = 0; publish() } else { quiet += 1 }
        if quiet >= 600 { quiet = 0; note("10 минут без провалов, расчёт занимает до \(pulse.worst.load(ordering: .relaxed))% времени") }
    }

    private static let pen = DispatchQueue(label: "djmixxer.sound.log", qos: .utility), clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm:ss"; return f }()
    private func note(_ text: String) {
        guard let log else { return }
        let now = Date.now
        Self.pen.async {
            let line = Data("\(Self.clock.string(from: now)) \(text)\n".utf8)
            guard let h = try? FileHandle(forWritingTo: log) else { try? line.write(to: log); return }
            defer { try? h.close() }
            if let size = try? h.seekToEnd(), size > 200_000 { try? h.truncate(atOffset: 0) }
            try? h.write(contentsOf: line)
        }
    }

    // MARK: Вопросы к системе

    private static let tick: Double = { var t = mach_timebase_info(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) / 1e9 }()
    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func number<T: Numeric & BitwiseCopyable>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> T? {
        var a = address(s), v: T = 0, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0.baseAddress!) } == noErr ? v : nil
    }
    private static func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v?.takeRetainedValue() as String? : nil
    }
    /// Живое устройство с таким постоянным именем.
    static func find(_ uid: String) -> AudioDeviceID? {
        var a = address(kAudioHardwarePropertyTranslateUIDToDevice), id = AudioDeviceID(0), n = UInt32(MemoryLayout<AudioDeviceID>.size)
        var key = uid as CFString
        let e = withUnsafeMutablePointer(to: &key) { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<CFString>.size), $0, &n, &id) }
        guard e == noErr, id != 0, (number(id, kAudioDevicePropertyDeviceIsAlive) as UInt32?) != 0 else { return nil }
        return id
    }
    /// Все выходы, которые мак видит сейчас.
    static func outs() -> [Out] {
        var a = address(kAudioHardwarePropertyDevices), n = UInt32(0)
        let all = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(all, &a, 0, nil, &n) == noErr, n > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(n) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(all, &a, 0, nil, &n, &ids) == noErr else { return [] }
        return ids.prefix(Int(n) / MemoryLayout<AudioDeviceID>.size).compactMap { id in
            var s = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), size = UInt32(0)
            guard id != 0, AudioObjectGetPropertyDataSize(id, &s, 0, nil, &size) == noErr, size > 0, let uid = text(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("CADefaultDeviceAggregate"), // служебное, его заводит сама macOS
                  (number(id, kAudioDevicePropertyDeviceIsAlive) as UInt32?) != 0 else { return nil }
            return Out(uid: uid, name: text(id, kAudioObjectPropertyName) ?? "звук", kind: !inside(id) ? (number(id, kAudioDevicePropertyTransportType) as UInt32?) == kAudioDeviceTransportTypeUSB ? .usb : .outside : uid.contains("Headphone") ? .jack : .mac)
        }
    }
    private static func inside(_ id: AudioDeviceID) -> Bool { (number(id, kAudioDevicePropertyTransportType) as UInt32?) == kAudioDeviceTransportTypeBuiltIn }
    /// Сколько отсчётов система просит за раз. Запас у каждой программы свой, другим он не мешает.
    static func buffer(_ id: AudioDeviceID, _ want: Int) -> Int {
        var a = address(kAudioDevicePropertyBufferFrameSizeRange), r = AudioValueRange(), n = UInt32(MemoryLayout<AudioValueRange>.size)
        var v = UInt32(want)
        if AudioObjectGetPropertyData(id, &a, 0, nil, &n, &r) == noErr { v = UInt32(min(max(Double(want), r.mMinimum), r.mMaximum)) }
        a = address(kAudioDevicePropertyBufferFrameSize)
        _ = AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
        return Int((number(id, kAudioDevicePropertyBufferFrameSize) as UInt32?) ?? v)
    }
}
