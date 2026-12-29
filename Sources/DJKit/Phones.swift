import AudioToolbox
import CoreAudio
import Foundation
import MixCore
import Synchronization

/// Наушники диджея: будущее сведение слышно заранее и только ему.
/// Это второе звуковое ядро со своей копией нужных кусков песен и своим устройством. С залом у него нет ничего общего, поэтому помешать колонкам оно не может.
/// Наушники выдернули: просто замолкает, на другое устройство не уходит никогда.
public final class Phones: @unchecked Sendable {
    /// Всё, что нужно, чтобы сыграть сведение так же, как его сыграет зал.
    public struct Take: Sendable {
        public var plan: TransitionPlan
        /// Секунда уходящей песни, с которой слушаем.
        public var start: Double
        /// Темп уходящей песни, если его не трогает само сведение.
        public var tempo: Double
        /// Как сейчас стоят ручки уходящей песни.
        public var knobs: [Float]
        /// Для обеих дек по порядку.
        public var trims: [Float], echoes: [Double]
        /// Сколько слушать новую песню после сведения.
        public var tail = 3.0
        /// Длинную середину пропускаем: слышно, как новая песня входит, и сразу подход к самой смене.
        static let first = 3.0, final = 4.0, after = 5.0
        /// С какой секунды сведения и на какую перескочить. Короткое играем целиком.
        var skip: (at: Double, to: Double)? { plan.drop > Self.first + Self.final + 1.6 ? (Self.first, plan.drop - Self.final) : nil }
        /// Сколько слушать от начала сведения до смены песни.
        public static func wait(_ p: TransitionPlan) -> Double { p.drop > first + final + 1.6 ? first + final : p.drop }

        public init(plan: TransitionPlan, start: Double, tempo: Double, knobs: DeckState, trims: [Float], echoes: [Double]) {
            self.plan = plan; self.start = max(0, start); self.tempo = tempo; self.trims = trims; self.echoes = echoes
            self.knobs = withUnsafeBytes(of: knobs.params) { Array($0.bindMemory(to: Float.self)) }
        }
        /// Зал к этому месту уже подъезжает к общему темпу. Начинаем с того же.
        var pace: Double {
            guard plan.lead > 0, start > plan.exit - plan.lead else { return tempo }
            return tempo + (plan.pace - tempo) * (0.5 - 0.5 * cos(.pi * min(1, (start - plan.exit + plan.lead) / plan.lead)))
        }
    }
    public struct Now: Sendable, Equatable {
        public enum Stage: Sendable { case off, getting, on }
        public var stage = Stage.off
        /// Секунд до мига, когда главной становится новая песня. Меньше нуля: уже стала.
        public var left = 0.0
        /// Почему замолчало, если не само доиграло.
        public var trouble: String?
    }

    /// Общее со звуковым потоком наушников, без замков.
    final class Line: @unchecked Sendable {
        /// Выход, миг смены, дека, хвост и предел на случай, если сведение так и не началось. Меняем, только когда ядра на линии нет.
        var exit = 0.0, drop = 0.0, from: Int32 = 0, tail = 0.0, limit = 0.0
        /// На какой секунде сведения перескочить и куда. Второе ядро уже стоит на том месте и ждёт в `spare`, после прыжка там лежит первое.
        var cut = Double.infinity, back = 0.0
        let spare = Atomic<UInt>(0)
        let core = Atomic<UInt>(0), inside = Atomic<Bool>(false), open = Atomic<Bool>(false), gain = Atomic<UInt32>(Float(0.7).bitPattern)
        let left = Atomic<UInt64>(0), done = Atomic<Bool>(false), calls = Atomic<Int>(0)
        // Только для звукового потока.
        private var seen: UInt = 0, level: Float = 0, played = 0, after = 0, leaving = false

        func render(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
            calls.add(1, ordering: .relaxed)
            inside.store(true, ordering: .sequentiallyConsistent)
            defer { inside.store(false, ordering: .sequentiallyConsistent) }
            let raw = core.load(ordering: .sequentiallyConsistent)
            guard let core = OpaquePointer(bitPattern: raw), !done.load(ordering: .relaxed) else {
                l.update(repeating: 0, count: n); r.update(repeating: 0, count: n)
                return
            }
            if raw != seen { seen = raw; level = 0; played = 0; after = 0; leaving = false }
            dj_render(core, l, r, Int32(n))
            played += n
            var mix = dj_mix_state(), deck = dj_deck_state()
            dj_mix_get(core, &mix); dj_deck_get(core, from, &deck)
            let over = mix.finished > 0
            if over { after += n }
            let wait = over ? -Double(after) / mixRate : mix.phase == 2 ? drop - mix.elapsed : (exit - deck.position / mixRate) / Double(max(0.05, deck.params.7)) + drop
            // Второе ядро не успело приготовиться: играем подряд, назад не прыгаем.
            if cut.isFinite, !leaving, over || mix.phase == 2 && mix.elapsed > back - 1.5 { cut = .infinity }
            if cut.isFinite, mix.phase == 2, mix.elapsed >= cut, spare.load(ordering: .acquiring) != 0 { leaving = true }
            left.store((cut.isFinite && !over ? max(0, wait - (back - cut)) : wait).bitPattern, ordering: .relaxed)
            // Доиграли: гаснем и дальше молчим.
            let end = Double(after) / mixRate > tail || mix.phase == 2 && mix.elapsed - drop > Take.after || Double(played) / mixRate > limit
            let want = open.load(ordering: .relaxed) && !end && !leaving ? Float(bitPattern: gain.load(ordering: .relaxed)) : 0
            for i in 0..<n { level += (want - level) * 0.002; l[i] *= level; r[i] *= level }
            if end && level < 0.001 { done.store(true, ordering: .relaxed) }
            if leaving, !end, level < 0.001 {
                leaving = false; cut = .infinity
                // Ядро могли как раз забрать с линии. Тогда не прыгаем, оба уберёт тот, кто забрал.
                let b = spare.load(ordering: .acquiring)
                if b != 0, self.core.compareExchange(expected: raw, desired: b, ordering: .sequentiallyConsistent).exchanged { spare.store(raw, ordering: .sequentiallyConsistent) }
            }
        }
    }

    private let line = Line(), queue = DispatchQueue(label: "djmixxer.phones", qos: .userInitiated)
    private let state = Mutex(Now()), turn = Atomic<Int>(0)
    // Ниже трогает только `queue`.
    private var unit: AudioUnit?, uid = "", dog: DispatchSourceTimer?, heard = 0, still = 0

    public init() {}
    deinit { shut(); for c in [line.core.load(ordering: .relaxed), line.spare.load(ordering: .relaxed)] { if let c = OpaquePointer(bitPattern: c) { dj_destroy(c) } } }

    public var now: Now {
        var s = state.withLock { $0 }
        if s.stage == .on { if line.done.load(ordering: .relaxed) { s.stage = .off } else { s.left = Double(bitPattern: line.left.load(ordering: .relaxed)) } }
        return s
    }
    public var volume: Float {
        get { Float(bitPattern: line.gain.load(ordering: .relaxed)) }
        set { line.gain.store(min(1, max(0, newValue)).bitPattern, ordering: .relaxed) }
    }

    /// Сыграть сведение в устройство `uid`. Звало уже что-то играть: то замолкает, начинается это. Только с главного потока.
    public func play(_ t: Take, from mixer: Mixer, to uid: String) {
        let mine = turn.add(1, ordering: .relaxed).newValue
        state.withLock { $0 = Now(stage: .getting) }
        let held = mixer.hold()
        queue.async { [self] in
            guard turn.load(ordering: .relaxed) == mine else { return mixer.let() }
            let core = Self.rehearse(t, held), later = t.skip.map { _ in Self.rehearse(t, held) }
            mixer.let()
            func drop() { dj_destroy(core); if let later { dj_destroy(later) } }
            hush()
            guard turn.load(ordering: .relaxed) == mine else { return drop() }
            do { try open(uid) } catch {
                drop()
                return fail("Наушники не открылись: \(error.localizedDescription)", mine)
            }
            line.done.store(false, ordering: .relaxed)
            line.left.store(Double(t.plan.exit - t.start + Take.wait(t.plan)).bitPattern, ordering: .relaxed)
            swap(nil)
            line.exit = t.plan.exit; line.drop = t.plan.drop; line.from = Int32(t.plan.from); line.tail = t.tail
            line.cut = t.skip?.at ?? .infinity; line.back = t.skip?.to ?? 0
            line.limit = (t.plan.exit - t.start) * 2 + t.plan.length * 2 + t.tail + 10
            swap(core)
            line.open.store(true, ordering: .sequentiallyConsistent)
            state.withLock { if turn.load(ordering: .relaxed) == mine { $0 = Now(stage: .on) } }
            // Первое уже звучит, а второе тем временем молча доигрывает до своего места. Это доли секунды.
            guard let later, let skip = t.skip else { return }
            if Self.wind(later, to: skip.to, while: { turn.load(ordering: .relaxed) == mine }) { line.spare.store(UInt(bitPattern: later), ordering: .sequentiallyConsistent) } else { dj_destroy(later) }
        }
    }

    public func stop() {
        turn.add(1, ordering: .relaxed)
        state.withLock { $0 = Now() }
        queue.async { [self] in hush(); swap(nil); shut() }
    }

    // MARK: Второе ядро

    /// Готовое ядро: песни стоят на своих местах, сведение взведено, осталось только читать звук.
    static func rehearse(_ t: Take, _ held: [dj_held]) -> OpaquePointer {
        let c = dj_create(mixRate)!, p = t.plan, stop = p.coreTransition().fromStop, quick = 1.35
        let hits = p.hits.map(\.at)
        let spans = [
            (min(t.start, hits.min() ?? t.start) - 1)...(max(p.exit, hits.max() ?? 0) + stop * quick + 1),
            (p.entry - 1)...(p.entry + (stop + t.tail) * quick + 1),
        ]
        for (k, deck) in [p.from, 1 - p.from].enumerated() {
            let h = held[deck], n = Int(h.frames)
            guard let song = h.song, n > 0 else { continue }
            // Память под всю песню только обещана, занята будет лишь та часть, которую скопируем. Зато все места в песне остаются прежними.
            let a = min(n, max(0, Int(spans[k].lowerBound * mixRate))), count = min(n, max(a, Int(spans[k].upperBound * mixRate))) - a
            let pcm = dj_alloc(h.frames)!
            for ch in 0..<2 { (pcm + ch * n + a).update(from: song + ch * n + a, count: count) }
            dj_load(c, Int32(deck), pcm, h.frames, t.trims[deck])
            if let voice = h.voice, let v = dj_alloc_voice(h.frames) {
                for ch in 0..<2 { (v + ch * n + a).update(from: voice + ch * n + a, count: count) }
                dj_voice(c, Int32(deck), v, h.frames)
            }
            dj_set_echo_time(c, Int32(deck), t.echoes[deck])
        }
        let from = Int32(p.from)
        for (i, v) in t.knobs.enumerated() where i != Int(DJ_TEMPO.rawValue) && i != Int(DJ_VINYL.rawValue) { dj_set(c, from, dj_param(UInt32(i)), v) }
        dj_set(c, from, DJ_TEMPO, Float(t.pace))
        dj_seek(c, from, t.start * mixRate)
        var core = p.coreTransition()
        dj_arm(c, &core)
        dj_play(c, from, true)
        return c
    }

    /// Проиграть ядро в тишине до нужной секунды сведения. Дальше оно звучит точно так же, как если бы слушали с начала.
    static func wind(_ c: OpaquePointer, to second: Double, while go: () -> Bool = { true }) -> Bool {
        var l = [Float](repeating: 0, count: 512), r = l, mix = dj_mix_state()
        for _ in 0..<Int(120 * mixRate / 512) {
            guard go() else { return false }
            dj_render(c, &l, &r, 512)
            dj_mix_get(c, &mix)
            if mix.finished > 0 { return false }
            if mix.phase == 2, mix.elapsed >= second { return true }
        }
        return false
    }

    /// Мягко замолчать, без щелчка.
    private func hush() {
        guard line.open.exchange(false, ordering: .sequentiallyConsistent), unit != nil else { return }
        usleep(60_000)
    }
    /// Сменить ядро. Старое убираем, только когда звуковой поток из него точно вышел.
    private func swap(_ new: OpaquePointer?) {
        let old = line.core.exchange(UInt(bitPattern: new), ordering: .sequentiallyConsistent)
        while line.inside.load(ordering: .sequentiallyConsistent) { usleep(100) }
        for c in [old, line.spare.exchange(0, ordering: .sequentiallyConsistent)] { if let c = OpaquePointer(bitPattern: c) { dj_destroy(c) } }
    }
    private func fail(_ text: String, _ mine: Int) {
        state.withLock { if turn.load(ordering: .relaxed) == mine { $0 = Now(trouble: text) } }
    }

    // MARK: Устройство

    /// Обычный движок Apple тут не годится: вынули наушники, а он молча продолжает через динамики мака. Этот выход привязан к одному устройству и без него просто молчит.
    private func open(_ id: String) throws {
        if unit != nil, uid == id, alive { return }
        shut()
        guard var device = Speaker.find(id) else { throw DJError("мак их не видит") }
        var what = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        func check(_ e: OSStatus) throws { if e != noErr { throw DJError("ошибка \(e)") } }
        guard let kind = AudioComponentFindNext(nil, &what) else { throw DJError("нет выхода") }
        try check(AudioComponentInstanceNew(kind, &unit))
        guard let u = unit else { throw DJError("нет выхода") }
        uid = id
        do {
            func set<T: BitwiseCopyable>(_ p: AudioUnitPropertyID, _ scope: AudioUnitScope, _ v: inout T) throws { try check(AudioUnitSetProperty(u, p, scope, 0, &v, UInt32(MemoryLayout<T>.size))) }
            try set(kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, &device)
            let rate = Speaker.number(device, kAudioDevicePropertyNominalSampleRate) ?? 48000.0
            var most = UInt32(max(4096, Speaker.buffer(device, 1024 * (rate > 100_000 ? 4 : rate > 50_000 ? 2 : 1)) * 2))
            try set(kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, &most)
            var format = AudioStreamBasicDescription(mSampleRate: mixRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
                                                     mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, &format)
            var back = AURenderCallbackStruct(inputProc: { ref, _, _, _, count, list in
                guard let list else { return noErr }
                let b = UnsafeMutableAudioBufferListPointer(list)
                guard b.count == 2, let l = b[0].mData, let r = b[1].mData else { return noErr }
                Unmanaged<Line>.fromOpaque(ref).takeUnretainedValue().render(l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), Int(count))
                return noErr
            }, inputProcRefCon: Unmanaged.passUnretained(line).toOpaque())
            try set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, &back)
            try check(AudioUnitInitialize(u))
            try check(AudioOutputUnitStart(u))
        } catch { shut(); throw error }
        // Пока звучит, четыре раза в секунду смотрим, на месте ли наушники.
        heard = line.calls.load(ordering: .relaxed); still = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in self?.guardSound() }
        t.resume()
        dog = t
    }

    /// Устройство на месте, и играем мы именно в него.
    private var alive: Bool {
        guard let unit, let want = Speaker.find(uid) else { return false }
        var now = AudioDeviceID(0), n = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &now, &n) == noErr && now == want
    }

    private func guardSound() {
        let n = line.calls.load(ordering: .relaxed)
        still = n == heard ? still + 1 : 0; heard = n
        if alive, still < 4 { return }
        let playing = state.withLock { $0.stage != .off } && !line.done.load(ordering: .relaxed)
        line.open.store(false, ordering: .relaxed)
        shut(); swap(nil)
        if playing { fail("Наушники отключились", turn.load(ordering: .relaxed)) }
    }

    /// Для проверок: играет ли что-нибудь прямо сейчас.
    var sounding: Bool { let a = line.calls.load(ordering: .relaxed); usleep(200_000); return line.calls.load(ordering: .relaxed) != a }

    private func shut() {
        dog?.cancel(); dog = nil
        if let unit { AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) }
        unit = nil; uid = ""
    }
}

extension Mixer {
    /// Песни с обеих дек для копии. После копии обязательно `let()`.
    func hold() -> [dj_held] {
        var h = [dj_held](repeating: dj_held(), count: Int(DJ_DECKS))
        dj_hold(core, &h)
        return h
    }
    func `let`() { dj_let(core) }
}
