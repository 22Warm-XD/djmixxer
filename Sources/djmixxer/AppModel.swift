import DJKit
import MixCore
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// Плавное положение трека для анимаций: звук приходит порциями, экран рисует 60 раз в секунду.
final class LiveClock {
    private let mixer: Mixer
    private let deck: Int
    private var shown = 0.0, last = 0.0
    private(set) var state: DeckState
    private(set) var position = 0.0
    /// 1 темп растёт, -1 падает, 0 стоит.
    private(set) var trend = 0
    private var before = (tempo: 0.0, at: 0.0)

    init(_ mixer: Mixer, _ deck: Int) {
        self.mixer = mixer
        self.deck = deck
        state = mixer.deck(deck)
    }

    func update() {
        let now = CACurrentMediaTime()
        let dt = now - last
        guard dt > 0.002 else { return }
        last = now
        state = mixer.deck(deck)
        let real = state.position / mixRate
        if state.playing { shown += min(dt, 0.1) * Double(state.params.7) * Double(state.params.6) }
        let error = real - shown
        shown = abs(error) > 0.06 || !state.playing ? real : shown + error * 0.12
        position = shown
        // Меряем за полсекунды: на мягкой дуге от кадра к кадру разницы почти не видно.
        let tempo = Double(state.params.7), gone = now - before.at
        if gone > 0.5 {
            let speed = (tempo - before.tempo) / gone
            // Скачок это не разгон: на деку встала другая песня.
            trend = !state.playing || gone > 1.5 || abs(speed) < 0.0001 || abs(speed) > 0.03 ? 0 : speed > 0 ? 1 : -1
            before = (tempo, now)
        }
    }
}

/// Где большая дорожка ждущей песни стоит сейчас и откуда она туда едет.
struct Rest {
    var track: String
    var place: Double
    var from: Double
    var at: Double
    var shown: Double
}

@MainActor @Observable
final class DeckModel {
    let index: Int
    var track: Track?
    var prepared: Prepared?
    /// Когда начали загружать песню.
    @ObservationIgnored var since = Date.distantPast
    var loading = false
    var error: String?
    var loopBeats: Int?
    var userTempo = 1.0
    /// Куда сейчас тянут трек мышью: звук ещё не перемотан, а картинка и текст уже там.
    @ObservationIgnored var scrub: Double?
    /// С какого места попросили начать этот трек.
    @ObservationIgnored var enterAt: Double?
    /// Строчка текста, с которой попросили начать: время, когда её поют.
    var line: Double?
    /// Строчка, после которой попросили уйти этот трек: время, когда её поют.
    var last: Double?
    /// При ручной замене начало этой строки отдаём голосу второй песни.
    var replacing = false
    var splitFailed = false
    /// Такт, на котором попросили уйти этот трек: его выбирают на дорожке, когда слов нет.
    var quitAt: Double?
    /// Куда сейчас тянут место ухода мышью. Сама песня при этом играет дальше.
    var quitDrag: Double?
    @ObservationIgnored var rest: Rest?
    /// Когда уйти, решил человек.
    var picked: Bool { last != nil || quitAt != nil }
    /// Места с матом: как было и с вырезанным голосом.
    var patches: [Censor.Patch]?
    var blurring = false
    /// Мат именно в этой песне: да, нет или как у всех. Новая песня на деке начинает с «как у всех».
    var hide: Bool?
    /// В песне есть русский мат. Английский не трогаем.
    var rude = false
    /// Мат в песне есть, а времени строк нет. На слух находится примерно треть, поэтому «вырезан» обещать нельзя.
    var shaky: Bool { rude && prepared?.lyrics?.synced != true && (track?.explicit == true || prepared?.lyrics?.rude == true || patches?.isEmpty == false) }
    /// Строчки, где мат закрыт точками.
    @ObservationIgnored var task: Task<Void, Never>?
    /// Отделяет голос от музыки в фоне.
    @ObservationIgnored var splitter: Task<Void, Never>?
    @ObservationIgnored var splitting = false
    @ObservationIgnored let clock: LiveClock
    init(_ i: Int, _ mixer: Mixer) { index = i; clock = LiveClock(mixer, i) }

    func clear() {
        task?.cancel()
        track = nil; prepared = nil; loading = false; error = nil; loopBeats = nil; userTempo = 1; scrub = nil; enterAt = nil; line = nil; last = nil; quitAt = nil; quitDrag = nil; patches = nil; blurring = false; hide = nil; rude = false
        replacing = false; splitFailed = false
        splitter?.cancel(); splitter = nil
    }
}

@MainActor @Observable
final class AppModel {
    enum AutoMode: String, CaseIterable, Codable {
        case off, hits, full
        var title: String {
            switch self {
            case .off: "Выключен"
            case .hits: "Самое громкое"
            case .full: "Песни целиком"
            }
        }
        var hint: String {
            switch self {
            case .off: "Свожу только по кнопке"
            case .hits: "Сам меняет трек после припева, лучше для танцев"
            case .full: "Сам меняет трек в конце песни"
            }
        }
    }
    enum Shelf: Hashable { case search, files, radio, playlist(Playlist), similar(Track), artist(Artist), chart(Chart) }

    @ObservationIgnored let mixer = Mixer()
    // DJ_ROOT: отдельная папка для проверок, чтобы не трогать настоящую медиатеку.
    @ObservationIgnored let store = Store(root: ProcessInfo.processInfo.environment["DJ_ROOT"].map { URL(filePath: $0) })
    let decks: [DeckModel]
    var active = 0
    var playing = [false, false]

    // Сведение
    var phase = 0
    var plans: [TransitionPlan] = []
    var moment: MixMoment = .soon
    var style: MixStyle?
    var armed: TransitionPlan?
    var auto: AutoMode = .off { didSet { if auto == .off, phase == 1 { cancelMix() } } }

    // Музыка
    var accounts: [Account] = []
    var accountID: String?
    var playlists: [Playlist] = []
    var shelf: Shelf = .search
    var query = ""
    var suggestions: [String] = []
    var results: [Track] = []
    var foundPlaylists: [Playlist] = []
    var foundArtists: [Artist] = []
    var marks: [String: ChartMark] = [:]

    // Что поставить дальше
    var advice: [Advice] = [] { didSet { stock() } }
    var advising = false
    var help = false
    /// Дека, которая сейчас главная для глаз: меняется в момент вступления, а не в конце перехода.
    var lead = 0
    @ObservationIgnored var leadSince = 0.0
    /// Когда на экране последний раз что-то двигалось.
    @ObservationIgnored var stirred = CACurrentMediaTime()
    @ObservationIgnored private var seenTracks: [String?] = []
    private var moving: Bool { playing.contains(true) || phase != 0 || armed != nil || decks.contains { $0.scrub != nil || $0.loading } }
    /// Всё стоит уже три секунды: картинку можно рисовать реже, разницы не видно, а Мак отдыхает.
    var calm: Bool { !moving && CACurrentMediaTime() - stirred > 3 }
    var corrected: String?
    var busy = false
    var cleanOnly = false
    var blur = false
    /// Отделять голос и сводить приёмом «Голос на бит».
    /// Пока человек не послушал его сам, выключено.
    var voiceOn = false
    var files: [Track] = []
    var queue: [Track] = [] { didSet { store.save(queue, "queue"); prefetch() } }
    /// Закреплённые слева внизу плейлисты.
    var pins = Pins()
    @ObservationIgnored let radio = RadioModel()
    /// Будущее сведение в наушниках.
    @ObservationIgnored let ahead = AheadModel()
    var played: Set<String> = []
    @ObservationIgnored private(set) var playedTracks: [Track] = []
    var ready: Set<String> = []
    var download: (done: Int, total: Int)?
    var message: String?

    var master: Float = Loud.edge { didSet { mixer.setMaster(master) } }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastFinished: UInt32 = 0
    @ObservationIgnored private var lastPlan = Date.distantPast
    @ObservationIgnored private var styles: [MixStyle] = []
    /// Не открылись: второй раз автопилот их не берёт.
    @ObservationIgnored var failed: Set<String> = []
    /// Музыка кончилась раньше, чем загрузился следующий трек.
    @ObservationIgnored private var silent = false
    @ObservationIgnored private var wasPlaying = [false, false]
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var browseTask: Task<Void, Never>?
    @ObservationIgnored private var searched = ""
    @ObservationIgnored private var suggestTask: Task<Void, Never>?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var adviceTask: Task<Void, Never>?
    @ObservationIgnored private var adviceFor: String?
    @ObservationIgnored private var openList: [Track] = []
    @ObservationIgnored private var activeSince = Date.now
    /// Место, с которого песня стала главной. По нему автопилот понимает, что она уже отыграла своё.
    @ObservationIgnored private var cameIn = 0.0
    @ObservationIgnored private var movedAt = Date.distantPast
    @ObservationIgnored private var beat = Date.distantPast
    @ObservationIgnored private var kept = Date.distantPast
    /// Место в вечере, 0...1: разогрев, пик, финал.
    var progress = 0.5
    var arranging = false
    @ObservationIgnored private var history: [(Shelf, [Track], [Playlist], [Artist], [String: ChartMark], String)] = []
    @ObservationIgnored private var testPort: TestPort?

    struct Saved: Codable { var accounts: [Account]; var current: String?; var auto: AutoMode; var cleanOnly: Bool; var blur: Bool?; var voice: Bool? }

    init() {
        decks = [DeckModel(0, mixer), DeckModel(1, mixer)]
        if let s = store.load("settings", as: Saved.self) {
            accounts = s.accounts; accountID = s.current; auto = s.auto; cleanOnly = s.cleanOnly; blur = s.blur ?? false; voiceOn = s.voice ?? false
        }
        // Входы хранятся отдельно, поэтому не теряются ни при новой сборке, ни в проверочной копии.
        for a in TokenVault.accounts where !accounts.contains(where: { $0.id == a.id }) { accounts.append(a) }
        accounts.removeAll { a in !TokenVault.accounts.contains { $0.id == a.id } }
        if account == nil { accountID = accounts.first?.id }
        files = store.load("files", as: [Track].self) ?? []
        queue = store.load("queue", as: [Track].self) ?? []
        pins = store.load("pins", as: Pins.self) ?? Pins()
        mixer.setMaster(master)
        mixer.journal(store.root.appending(path: "sound.log"))
        do { try mixer.start() } catch { message = "Звук не запустился: \(error.localizedDescription)" }
        mixer.onDeviceChange = { [weak self] text in Task { @MainActor in self?.message = text } }
        // Мак не заснёт посреди сета.
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical], reason: "Играет музыка")
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { timed("пульс") { self?.tick() } } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if accountID != nil { loadPlaylists() }
        habits = store.load("habits", as: Habits.self) ?? Habits()
        if let known = store.load("fans", as: [String: Int].self) { fansKept = known.count; Task { await Yandex.shared.remember(known) } }
        let fell = Rescue.start(store)
        radio.begin(self, again: fell != nil)
        ahead.begin(self)
        if let fell { resume(fell) }
        prefetch()
        if !Rescue.careful { Task.detached(priority: .background) { [store] in _ = await store.refresh() } }
        testPort = TestPort(self)
    }

    /// Программа упала посреди вечера: ставим ту же песню с того же места.
    private func resume(_ s: Rescue.Session) {
        playedTracks = s.played; played = Set(s.seen); master = s.master; auto = s.auto
        active = min(1, max(0, s.active))
        let now = s.tracks[active], after = s.tracks[1 - active]
        message = "Программа перезапустилась и продолжает"
        // Один раз пробуем ту же песню. Упали снова, значит, дело в ней: берём другую.
        if let now, Rescue.falls < 2 || !store.suspicious(now) { load(now, on: active, from: s.positions[active], play: s.playing) } else if s.playing { resumeOther(); return }
        if let after, !Rescue.careful { load(after, on: 1 - active, force: false) }
    }

    /// Песню, которая играла, открыть нельзя: музыка всё равно должна идти.
    private func resumeOther() {
        if let t = queue.first(where: { !store.suspicious($0) && store.isReady($0) }) { queue.removeAll { $0.id == t.id }; load(t, on: active, force: false, from: 0, play: true) }
        else if let t = playedTracks.last(where: { !store.suspicious($0) && store.isReady($0) }) { load(t, on: active, force: false, from: 0, play: true) }
    }

    /// Раз в секунду запоминаем, что играет, и поднимаем звук, если он остановился.
    @ObservationIgnored private var hearing: Task<Void, Never>?
    /// Уже слушали в этот раз: второй раз не пробуем, даже если не вышло.
    @ObservationIgnored private var deaf: Set<String> = []

    private func heartbeat() {
        guard Date.now.timeIntervalSince(beat) > 1 else { return }
        beat = .now
        hear()
        radio.look()
        if playing.contains(true), !mixer.isRunning { try? mixer.start() }
        guard decks.contains(where: { $0.prepared != nil }) else { return }
        Rescue.save(.init(tracks: decks.map { $0.track }, positions: decks.map { $0.clock.position }, playing: playing.contains(true), active: lead, at: .now, master: master, auto: auto,
                          played: Array(playedTracks.suffix(60)), seen: Array(played)), store)
    }

    func persist() { store.save(Saved(accounts: accounts, current: accountID, auto: auto, cleanOnly: cleanOnly, blur: blur, voice: voiceOn), "settings") }

    var current: DeckModel { decks[active] }
    var next: DeckModel { decks[1 - active] }
    var plan: TransitionPlan? { armed ?? plans.first { $0.moment == moment } ?? plans.first }
    var account: Account? { accounts.first { $0.id == accountID } }

    // MARK: Пульс

    private func tick() {
        heartbeat()
        let mix = mixer.mix
        for d in decks {
            d.clock.update()
            let on = d.clock.state.playing
            if playing[d.index] != on { playing[d.index] = on }
        }
        if phase != Int(mix.phase) { phase = Int(mix.phase) }
        ahead.look()
        let here = decks.map { $0.track?.id }
        if moving || here != seenTracks { seenTracks = here; stirred = CACurrentMediaTime() }

        if mix.finished != lastFinished {
            lastFinished = mix.finished
            finishedMix(from: Int(mix.from), to: Int(mix.to))
            return
        }
        if playing.contains(true) { silent = false }
        if phase != 2 {
            if playing[0] != playing[1] { let a = playing[0] ? 0 : 1; if a != active { active = a; replan() } }
            // Трек доиграл сам.
            for i in 0..<2 where wasPlaying[i] && !playing[i] && mixer.deck(i).ended && i == active { trackEnded(i) }
            // Подстраховка: песня кончилась, а конец мы почему-то не заметили.
            if !playing[0], !playing[1], !silent, current.prepared != nil, mixer.deck(active).ended { trackEnded(active) }
            // Переход ждёт, а сводить уже нечего: снимаем его, иначе он не пустит следующую песню.
            if phase == 1 || (armed != nil && phase == 0), current.prepared == nil || next.prepared == nil || (phase == 1 && armed == nil) { cancelMix(); phase = 0 }
        }
        wasPlaying = playing
        store.loud = playing.contains(true)
        giveBack()
        freshen()
        keepAlive()

        let front = phase == 2 && mix.elapsed >= (armed?.drop ?? 0) ? 1 - active : active
        if lead != front { lead = front; leadSince = CACurrentMediaTime() }
        if current.track?.id != adviceFor, current.prepared != nil { refreshAdvice() }
        // Музыка не должна кончиться: очередь пуста, берём лучший совет.
        // Сначала даём советам время провериться, иначе возьмётся первый попавшийся, а не лучший.
        if auto != .off, phase == 0, playing[active], next.track == nil, queue.isEmpty, let now = current.prepared {
            let left = now.analysis.duration - current.clock.position
            // Радио как раз подбирает песню: ждём его, а не берём совет.
            if radio.busy, left > 45 {} else if !advising || left < 70 || Date.now.timeIntervalSince(activeSince) > 25 {
                let last = !advising || left < 60
                let safe = advice.filter { !store.suspicious($0.track) }
                if let t = safe.first(where: \.fits)?.track ?? (last ? (safe.first(where: \.checked) ?? safe.first)?.track ?? spare() : nil) { load(t, on: 1 - active, force: false) }
            }
        }

        guard let a = current.prepared, next.prepared != nil else { return }
        let pos = current.clock.position
        if let armed, phase == 1, pos > armed.exit + 0.2 { cancelMix() } // перемотали мимо точки
        if armed == nil, phase == 0, playing[active], Date.now.timeIntervalSince(lastPlan) > 1,
           let p = plan, p.exit - p.leadLeast < pos + 1 { replan() }
        // «Вместо» ждёт, пока человек выберет строчки. Но с автопилотом песня не должна доиграть до обрыва: ближе к концу решает программа.
        if current.replacing, auto != .off, armed == nil, phase == 0, playing[active], plan == nil, pos > a.analysis.duration - 60,
           current.last == nil || next.line == nil || (current.last ?? 0) <= pos {
            quitAnywhere(current)
            message = "Для замены не осталось времени, дальше свожу сам"
        }
        if current.picked, armed == nil, phase == 0, playing[active] {
            // Человек выбрал место: песня уйдёт на нём сама, даже без автопилота. Заранее не взводим, вдруг ещё отделяется голос и найдётся приём лучше.
            if let p = plan, p.exit - p.lead - pos < 20, current.quitDrag == nil { arm(p) }
        } else if auto != .off, armed == nil, phase == 0, playing[active] {
            let late = pos > a.analysis.duration - 40
            let want: MixMoment = auto == .full || late ? .ending : .afterChorus
            // Пока у следующей песни ищется мат, не спешим её выпускать.
            if (Date.now.timeIntervalSince(activeSince) > 35 && !(hides(next) && next.blurring)) || late || auto == .full, let p = plans.first(where: { $0.moment == want }) ?? plans.first(where: { $0.moment == .ending }) ?? (late ? plans.last : nil) { arm(p) }
        }
    }

    private func finishedMix(from: Int, to: Int) {
        if let t = decks[from].track { remember(t) }
        if let s = armed?.style { styles.append(s) }
        cameIn = armed?.arrive ?? 0
        armed = nil
        phase = 0
        active = to
        playing = [to == 0, to == 1]
        activeSince = .now
        wasPlaying = playing
        decks[to].userTempo = 1
        decks[to].loopBeats = nil
        decks[from].clear()
        moment = .soon; detour = nil
        plans = []
        // Сначала экран показывает новую главную песню, через миг встаёт следующая. Всё в одном кадре давало рывок.
        Task { try? await Task.sleep(for: .milliseconds(100)); fillNext() }
    }

    private func trackEnded(_ i: Int) {
        // Песня кончилась раньше, чем начался переход: он больше не нужен.
        if armed != nil || phase == 1 { mixer.disarm(); armed = nil; phase = 0 }
        if let t = decks[i].track { remember(t) }
        guard next.prepared != nil else { silent = true; keepAlive(); return }
        // Не успели свести: музыка всё равно не должна замолчать.
        let other = 1 - i
        cameIn = decks[other].clock.position
        mixer.set(other, DJ_FADER, 1)
        mixer.play(other, true)
        active = other
        activeSince = .now
        decks[i].clear()
        plans = []
        fillNext()
    }

    // MARK: Деки

    func load(_ track: Track, on i: Int, force: Bool = true, from: Double = 0, play: Bool = false) {
        if playing[i] { message = "На этой деке сейчас играет трек. Останови его или выбери другую деку"; return }
        if phase == 1 || (armed != nil && phase != 2) { cancelMix() }
        if force { radio.claim([track]) }
        let d = decks[i]
        d.clear()
        d.track = track
        d.loading = true
        d.since = .now
        plans = []
        let uid = accountID
        // Трек, который ты выбрал, идёт вне очереди: разбор короткий и картинке не мешает. Долгий поиск мата идёт отдельно, в фоне.
        d.task = Task(priority: .userInitiated) {
            do {
                let (p, pcm) = try await store.prepare(track, account: uid, force: force, keep: true)
                // Слова и карту песни для плана и экрана тоже считаем тут, в стороне от картинки.
                await Task.detached(priority: .userInitiated) { pcm.pin(); _ = p.mix; _ = p.sheet; _ = p.singing }.value
                guard !Task.isCancelled, d.track == track else { return }
                timed("загрузка") { mixer.load(pcm, deck: i, trim: p.analysis.trim) }
                mixer.setEchoTime(i, p.analysis.main.beat * 0.75)
                d.rude = Censor.worth(track, p.lyrics)
                d.prepared = p
                d.loading = false
                mark(track)
                if !playing[0], !playing[1] { active = decks[1 - i].prepared != nil ? active : i }
                if from > 0 { mixer.seek(i, seconds: from) }
                if play, !playing[i] { active = i; togglePlay(i); cameIn = from; fillNext() }
                // План считаем в следующем кадре: этот занят тем, что рисует саму песню.
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled, d.track == track else { return }
                replan()
                if silent, !playing[0], !playing[1] { active = i; decks[1 - i].clear(); togglePlay(i) }
                silent = false
                if hides(d) { applyBlur(d) }
                splitVoice(d)
            } catch {
                guard !Task.isCancelled, d.track == track else { return }
                failed.insert(track.id)
                advice.removeAll { $0.id == track.id }
                d.loading = false
                d.error = error.localizedDescription
                message = "\(track.title): \(error.localizedDescription)"
                // В автопилоте не застреваем на сломанном треке.
                if auto != .off { try? await Task.sleep(for: .seconds(2)); if d.error != nil { d.clear(); fillNext() } }
            }
        }
    }

    /// Выключатель приёма «Голос на бит». Без него всё сводится обычными приёмами.
    func setVoice(_ on: Bool) {
        voiceOn = on
        persist()
        if on { splitVoice(next); splitVoice(current) }
        if current.replacing, phase != 2 { retake { replan() } }
        else if armed != nil { improve() } else if phase == 0 { replan() }
    }

    /// Отделяет голос от музыки для перехода «Голос на бит». Песня уже загружена и может играть, всё идёт в фоне.
    private func splitVoice(_ d: DeckModel) {
        guard voiceOn, !Rescue.careful, let p = d.prepared, !p.stem else { return }
        d.splitFailed = false
        d.splitter?.cancel()
        // Первым считается голос следующей песни, сразу за ним той, что играет: её певцу нужно допеть, а слово из неё может пойти по кругу.
        let first = d.index != active
        d.splitting = first
        d.splitter = Task(priority: first ? .userInitiated : .medium) {
            // Второе мнение её не задерживает: оно само уступает голосу.
            if !first { for _ in 0..<60 where next.splitting || decks.contains(where: \.blurring) { try? await Task.sleep(for: .seconds(1)); if Task.isCancelled { return } } }
            d.splitting = true
            defer { d.splitting = false }
            let result = await store.split(p)
            guard !Task.isCancelled, d.track == p.track else { return }
            guard let (voice, map) = result else { d.splitFailed = true; return }
            mixer.voice(d.index, voice, hush: hides(d) ? d.patches ?? [] : [])
            guard await refine(d, p.track, { $0.map = map; $0.stem = true }) else { return }
            // Текст с картой голоса уже на экране, план считаем в следующем кадре.
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, d.track == p.track else { return }
            if armed != nil { improve() } else if phase == 0 { replan() }
            if hides(d), d.patches != nil { applyBlur(d, again: true) }
        }
    }

    /// Дополнить песню на деке. Слова, такты и подсветку голоса считаем в стороне, на экран всё приходит уже готовым.
    /// Раньше первым их считал тот, кто рисует дорожку, и картинка замирала. Нет = песню уже сняли или стало не до того.
    private func refine(_ d: DeckModel, _ t: Track, while calm: () -> Bool = { true }, _ change: (inout Prepared) -> Void) async -> Bool {
        while !Task.isCancelled, d.track == t, calm(), let was = d.prepared {
            var q = was
            change(&q)
            let made = q
            await Task.detached(priority: .userInitiated) { _ = made.mix; _ = made.sheet; _ = made.singing }.value
            guard !Task.isCancelled, d.track == t, calm(), let now = d.prepared else { return false }
            // Пока считали, песню дополнил кто-то ещё: добавляем своё уже к новому.
            if now.same(was) { d.prepared = q; return true }
        }
        return false
    }

    /// Двойной щелчок по треку: на свободную деку, а если занято, в очередь.
    func add(_ track: Track) {
        if current.track == nil { load(track, on: active) }
        else if next.track == nil, phase != 2 { load(track, on: 1 - active) }
        else { enqueue([track]); message = "В очереди: \(track.title)" }
    }

    /// В очередь руками. Свои песни идут раньше тех, что подобрало радио.
    func enqueue(_ list: [Track]) {
        radio.claim(list)
        queue.insert(contentsOf: list, at: radio.place)
    }

    /// Расставить очередь так, чтобы соседние песни сводились, а энергия шла волнами.
    func arrangeQueue() {
        let list = queue, store = store, place = progress, uid = accountID
        guard list.count > 2, !arranging else { return }
        // Трек на второй деке уже выбран, очередь идёт после него.
        let before = [current.track, next.track].compactMap { $0 }
        arranging = true
        Task(priority: .utility) {
            defer { arranging = false }
            // Чтобы сравнить песни, их нужно разобрать.
            for t in list where store.analysis(t) == nil {
                guard queue == list else { break }
                message = "Разбираю перед расстановкой: \(t.title)"
                if (try? await store.prepare(t, account: uid)) != nil { mark(t) }
            }
            let sorted = await Task.detached(priority: .userInitiated) { () -> [Track] in
                func item(_ t: Track) -> SetItem? { store.analysis(t).map { SetItem(track: t, analysis: $0) } }
                let items = list.compactMap(item), known = Set(items.map(\.id))
                return SetPlanner.order(items, after: before.compactMap(item), from: place, to: 1).map(\.track) + list.filter { !known.contains($0.id) }
            }.value
            // Пока считали, очередь могли поменять руками. Тогда ничего не трогаем.
            guard queue == list else { message = "Очередь поменялась, нажми «Расставить» ещё раз"; return }
            queue = sorted
            message = "Очередь расставлена"
        }
    }

    /// Второе мнение о песнях: по одной за раз и тихо, на экономных ядрах. Спешим, только если песне скоро вступать.
    private func hear() {
        // Голос следующей песни важнее: пока он отделяется, второе мнение ждёт.
        guard hearing == nil, !decks.contains(where: \.splitting), Ear.able, !Rescue.careful, phase == 0, armed == nil else { return }
        let waiting = [next, current].compactMap { d in d.prepared?.ear == nil ? d.prepared?.track : nil } + queue.prefix(5)
        guard let t = waiting.first(where: { !deaf.contains($0.id) && store.isReady($0) }) else { return }
        deaf.insert(t.id)
        let left = current.prepared.map { $0.analysis.duration - current.clock.position } ?? .infinity
        let hurry = next.track == t && playing[active] && left < 100
        hearing = Task(priority: hurry ? .userInitiated : .utility) {
            defer { hearing = nil }
            guard let e = await store.listen(t) else { return }
            // Посреди сведения план не трогаем: подождём, пока оно закончится.
            while phase != 0 || armed != nil { try? await Task.sleep(for: .seconds(1)) }
            for d in decks {
                guard d.track == t, let p = d.prepared, p.ear == nil,
                      let q = await Task.detached(priority: .utility, operation: { [store] in store.tuned(p, e) }).value,
                      await refine(d, t, while: { phase == 0 && armed == nil }, { $0.ear = e; $0.analysis = q.analysis }), let now = d.prepared else { continue }
                // Строчку уже выбрали, а такты сдвинулись: считаем вход заново.
                if let l = d.line, d.enterAt != nil { d.enterAt = now.analysis.door(line: l).bar }
                mixer.setEchoTime(d.index, now.analysis.main.beat * 0.75)
                replan()
            }
        }
    }

    /// Музыка не должна замолчать ни при каких условиях, даже без автопилота и без интернета.
    /// Если песня кончается, а следующей нет или она застряла на загрузке, ставим то, что точно есть на диске.
    private func keepAlive() {
        guard phase != 2, Date.now.timeIntervalSince(kept) > 0.5 else { return }
        let quiet = silent && !playing[0] && !playing[1]
        guard quiet || (playing[active] && current.loopBeats == nil) else { return }
        let left = quiet ? 0 : (current.prepared.map { $0.analysis.duration - current.clock.position } ?? .infinity)
        let n = next
        guard left < 60, n.prepared == nil else { return }
        let waited = Date.now.timeIntervalSince(n.since)
        if n.loading, left > 15 || waited < (quiet ? 5 : 10) { return }
        if n.error != nil, waited < 2 { return }
        kept = .now
        if n.track == nil, left > 15 {
            if !queue.isEmpty { fillNext(); return }
            if let t = (advice.first(where: \.fits) ?? advice.first)?.track { load(t, on: 1 - active, force: false); return }
        }
        let here = Set(decks.compactMap { $0.track?.id })
        func safe(_ t: Track) -> Bool { !here.contains(t.id) && !failed.contains(t.id) && !store.suspicious(t) && store.isReady(t) }
        let late = n.loading ? n.track : nil
        if let i = queue.firstIndex(where: safe) { let t = queue.remove(at: i); load(t, on: 1 - active, force: false) }
        else if let t = advice.first(where: { safe($0.track) })?.track ?? spare() { load(t, on: 1 - active, force: false) }
        else { if n.track == nil || n.error != nil { if !queue.isEmpty { n.clear(); fillNext() } else if let t = advice.first?.track { load(t, on: 1 - active, force: false) } }; return }
        // Песня, которая не успела загрузиться, встаёт обратно в очередь.
        if let late { queue.insert(late, at: 0); message = "«\(late.title)» грузится слишком долго, пока поставил другую" }
    }

    func fillNext() {
        guard next.track == nil, !queue.isEmpty else { return }
        load(queue.removeFirst(), on: 1 - active, force: false)
    }

    /// Запас на случай, если интернет пропал: что-нибудь уже скачанное и ещё не игравшее.
    private func spare() -> Track? {
        let busy = played.union(failed).union(decks.compactMap { $0.track?.id }), playedSongs = playedSongs
        func good(_ t: Track) -> Bool { store.isReady(t) && !store.suspicious(t) && !(cleanOnly && t.explicit) }
        if let t = (openList + files).first(where: { !busy.contains($0.id) && !playedSongs.contains(Advisor.songKey($0)) && good($0) }) { return t }
        // Всё уже сыграно, а интернета нет: лучше повторить то, что играло давно, чем тишина.
        let here = failed.union(decks.compactMap { $0.track?.id })
        return playedTracks.first { t in !here.contains(t.id) && good(t) && playedTracks.last { $0.id == t.id } == t && !playedTracks.suffix(3).contains { $0.id == t.id } }
            ?? playedTracks.first { !here.contains($0.id) && good($0) }
    }

    // MARK: Вырезание мата

    /// Прячем ли мат в песне на этой деке: сначала решает кнопка на деке, без неё общая.
    func hides(_ d: DeckModel) -> Bool { d.hide ?? blur }

    /// Прятать мат только в одной песне. Общая кнопка и вторая дека остаются как были.
    func setBlur(_ on: Bool, only d: DeckModel) {
        d.hide = on
        if d.prepared != nil { applyBlur(d) }
        guard let t = d.track else { return }
        message = on ? "Вырезаю мат только в «\(t.title)»" : "В «\(t.title)» мат останется"
    }

    /// Прятать русский мат во всех песнях. Сам трек не меняется, портится только голос на этих словах.
    func setBlur(_ on: Bool) {
        blur = on
        persist()
        for d in decks { d.hide = nil }
        for d in decks where d.prepared != nil { applyBlur(d) }
        if on { stocked = []; prefetch() }
    }

    /// Ставит вырезы. Прежние, которые не подтвердились, возвращает как было. То, что звучит прямо сейчас, не трогает, чтобы не щёлкнуло.
    private func cut(_ some: [Censor.Patch], _ d: DeckModel, _ p: Prepared, draft: Bool) {
        guard d.track == p.track, d.blurring else { return }
        let old = d.patches ?? [], now = d.clock.position
        func same(_ a: Censor.Patch, _ b: Censor.Patch) -> Bool { a.start == b.start && a.frames == b.frames }
        func here(_ x: Censor.Patch) -> Bool { playing[d.index] && Double(x.start) / mixRate < now + 0.4 && Double(x.start + x.frames) / mixRate > now - 0.4 }
        let stay = old.filter { x in here(x) && !some.contains { same($0, x) } }
        d.patches = some + stay
        guard hides(d) else { return }
        mixer.patch(d.index, old.filter { x in !here(x) && !some.contains { same($0, x) } }, blurred: false)
        // Соседний возвращённый кусок мог задеть край старого выреза, поэтому нужные ставим все заново.
        mixer.patch(d.index, some, blurred: true, draft: draft)
        // Мат нашёлся позже, чем выбрали слово для повтора: вдруг это оно.
        if plan?.style == .loop, phase != 2 { if armed != nil { improve() } else { replan() } }
    }

    /// `again`: песню уже слушали, но появилась карта голоса, по ней места точнее.
    private func applyBlur(_ d: DeckModel, again: Bool = false) {
        guard let p = d.prepared, d.rude else { return }
        if !again, let ready = d.patches { mixer.patch(d.index, ready, blurred: hides(d)); return }
        guard hides(d), !d.blurring else { return }
        d.blurring = true
        // Песня играет или сейчас заиграет: спешим. Следующей хватает среднего, а с самым низким она под нагрузкой не успевала.
        Task(priority: playing[d.index] || d.index == active ? .userInitiated : .medium) {
            // Места из текста закрываем сразу: песню могут включить раньше, чем мы её дослушаем.
            let fast = again ? [] : await store.draft(p)
            if !fast.isEmpty { cut(fast, d, p, draft: true) }
            // Сначала отделяется голос, это несколько секунд. Дольше десяти не ждём, а если песня вот-вот зазвучит или её уже слушали, не ждём совсем.
            let known = await store.heard(p)
            for _ in 0..<40 where !known && !playing[d.index] && phase == 0 && armed == nil && decks.contains(where: \.splitting) { try? await Task.sleep(for: .milliseconds(250)) }
            guard d.track == p.track else { return }
            // Найденное сразу убираем, второй проход только добавит пропущенное.
            let found = await store.blur(p, early: { [weak self] some in await self?.cut(some, d, p, draft: true) })
            guard d.track == p.track else { return }
            timed("блюр") { cut(found, d, p, draft: false) }
            d.blurring = false
        }
    }

    func togglePlay(_ i: Int) {
        guard decks[i].prepared != nil else { return }
        try? mixer.start()
        if playing[i] { mixer.play(i, false) } else {
            mixer.play(i, true)
            if !playing[1 - i] { active = i; activeSince = .now; cameIn = decks[i].clock.position; replan() }
        }
    }

    /// Отпустили волну: переходим туда по-настоящему.
    func drop(_ d: DeckModel) {
        guard let t = d.scrub else { return }
        seek(d.index, t)
        let to = waiting(d) ? plan!.arrive : t
        // Картинка ждёт, пока звук окажется на новом месте, и мягко доезжает до ближайшего такта.
        Task {
            var last = t
            for k in 1...12 {
                try? await Task.sleep(for: .milliseconds(16))
                guard d.scrub == last else { return } // уже тянут снова
                let e = Double(k) / 12
                last = t + (to - t) * e * e * (3 - 2 * e)
                d.scrub = last
            }
            d.scrub = nil
        }
    }

    /// Следующий трек ещё не играет и ждёт своего вступления.
    func waiting(_ d: DeckModel) -> Bool { d.index != active && !playing[d.index] && !d.clock.state.playing && plan != nil }

    /// При замене можно выбрать вторую строку ещё до появления плана.
    func canPickEntry(_ d: DeckModel) -> Bool {
        phase != 2 && d.index != active && !playing[d.index] && !d.clock.state.playing && (plan != nil || current.replacing)
    }

    /// Место, о котором сейчас речь: у играющего трека игла, у ждущего момент вступления.
    func point(_ d: DeckModel) -> Double { d.scrub ?? (waiting(d) ? plan!.arrive : d.clock.position) }

    /// Через сколько секунд играющая песня дойдёт до этого места. Перед сведением она меняет темп, и это тоже считаем.
    func wait(_ t: Double) -> Double {
        let at = current.clock.position, now = max(0.05, Double(current.clock.state.params.7))
        guard let p = plan, p.pace > 0, t > at, phase != 2 else { return (t - at) / now }
        let start = max(at, min(t, p.exit - p.lead)), there = max(start, min(t, p.exit))
        return (start - at) / now + (there - start) / ((now + p.pace) / 2) + (t - there) / p.pace
    }

    /// Сведение решено: новая песня точно начнётся сама.
    var decided: Bool { armed != nil || phase != 0 }

    /// Через сколько секунд новая песня зазвучит.
    func starts(_ p: TransitionPlan) -> Double { p.entryDelay + (phase == 2 ? -mixer.mix.elapsed : wait(p.exit)) }

    /// Где игла у ждущей песни. Сведение решено: на месте, с которого она зазвучит. Нет: там, где она станет главной.
    func needle(_ d: DeckModel) -> Double {
        guard waiting(d), d.scrub == nil, let p = plan else { return point(d) }
        if p.replacesLine && !decided { return p.enters }
        return decided ? p.entry : point(d)
    }

    /// Что показать под иглой на большой дорожке. Ждущая песня стоит чуть раньше своего места, чтобы оно было видно справа.
    /// Трогается она за четыре секунды до первого звука и приезжает ровно к нему: дорожка едет только вместе со звуком.
    func shown(_ d: DeckModel) -> Double {
        guard waiting(d), let p = plan else { d.rest = nil; return point(d) }
        let place = needle(d) - 4 * p.tempo, now = CACurrentMediaTime()
        let goal = place + (decided && d.scrub == nil ? 4 - max(0, min(4, starts(p))) : 0) * p.tempo
        // Место поменялось: дорожка доезжает до него за полсекунды, а не прыгает.
        if d.rest == nil || d.rest!.track != d.track?.id ?? "" { d.rest = .init(track: d.track?.id ?? "", place: place, from: goal, at: 0, shown: goal) }
        if abs(d.rest!.place - place) > 0.02 { d.rest!.from = d.scrub == nil ? d.rest!.shown : goal; d.rest!.at = now; d.rest!.place = place }
        let k = min(1, (now - d.rest!.at) / 0.5), left = 1 - k * k * (3 - 2 * k)
        d.rest!.shown = goal + (d.rest!.from - goal) * left
        return d.rest!.shown
    }

    /// Откуда человек попросил начать следующую песню: со строчки или с места на волне.
    private var door: Door? {
        guard let a = next.prepared?.analysis else { return nil }
        return next.line.map { a.door(line: $0) } ?? next.enterAt.map { a.door(near: min($0, a.lastDoor)) }
    }

    /// Нажали на строчку следующей песни: она вступит с такта, где эта строчка начинается.
    func enter(_ d: DeckModel, line t: Double) {
        guard canPickEntry(d), let a = d.prepared?.analysis else { return }
        guard t < a.lastDoor else { message = "Это почти конец песни, выбери строчку пораньше"; return }
        d.line = t
        enter(d.index, at: a.door(line: t).bar)
    }

    /// Строчка, после которой человек попросил уйти играющую песню.
    private var leave: Leave? {
        if let bar = current.quitAt { return Leave(bar: bar) }
        guard let t = current.last, let l = current.prepared?.sheet, l.synced, let k = l.row(t) else { return nil }
        let end = k + 1 < l.lines.count ? l.lines[k + 1].time : .infinity
        if current.replacing {
            guard !l.lines[k].silent else { return nil }
            return Leave(line: l.lines[k].time, next: end, replace: true)
        }
        return Leave(line: l.lines[k].time, next: end, melody: l.lines[k].silent)
    }

    /// Когда играющая песня уйдёт. Строчку уже выбрали, а следующей песни ещё нет: примерно, по концу строчки.
    var leaveAt: Double? {
        if let t = current.quitDrag { return t }
        if let p = plan { return p.leave }
        if let t = current.quitAt { return t }
        guard let l = leave, let a = current.prepared?.analysis else { return nil }
        if current.replacing { return l.line }
        return min(l.next.isFinite ? l.next : l.line + 4, a.duration - 1)
    }
    /// Песня уйдёт сама, а не просто «тут было бы хорошо».
    var leaving: Bool { armed != nil || phase != 0 || current.picked || auto != .off }

    /// Идёт сведение, и голос этой песни сейчас убран: слова на экране были бы неправдой. Голос вступает негромко и растёт, тихий голос уже слышен.
    func hushed(_ d: DeckModel) -> Bool { phase == 2 && d.prepared?.stem == true && d.clock.state.params.8 < 0.15 }

    /// Стиль, который был до «Вместо». Внешнее «ничего» значит, что возвращать нечего.
    @ObservationIgnored private var lent: MixStyle??
    private func giveBack() {
        guard let was = lent, phase != 2, !current.replacing else { return }
        lent = nil
        style = was
        if armed == nil { replan() }
    }

    /// «Вместо» требует обеих строк. Даже при включённом автопилоте до их
    /// выбора нельзя проиграть старый план или случайно поставить другой стиль.
    func setReplacement(_ on: Bool) {
        guard phase != 2, current.replacing != on else { return }
        // За пределами двух вокальных стилей временно включаем «Голос на бит».
        if on, style != .voice, style != .over { lent = .some(style); style = .voice }
        current.replacing = on
        current.quitAt = nil
        if on, let t = current.last, let sheet = current.prepared?.sheet,
           let k = sheet.row(t), sheet.lines[k].silent { current.last = nil }
        if on && !voiceOn { voiceOn = true; persist(); splitVoice(next); splitVoice(current) }
        cancelMix()
    }

    /// До выбора строк смотрим темп в текущем месте, затем у самих меток.
    private(set) var replacementIssue: String?
    private(set) var cleanerLine: Double?
    private var preparingVoices: Bool {
        replacementIssue == nil && voiceOn && !Rescue.careful && !decks.contains(where: { $0.splitFailed }) &&
            decks.contains(where: { $0.prepared?.stem == false })
    }

    var replacementHint: String? {
        guard current.replacing, plan == nil else { return nil }
        guard next.prepared != nil else { return "Загрузи вторую песню" }
        guard next.prepared?.sheet?.synced == true else { return "У второй песни нет времени строк" }
        if let t = current.last, t < current.clock.position + 0.5 { return "Эта строка уже близко или прошла. Выбери дальше" }
        if let issue = replacementIssue {
            if current.last == nil { return issue + ". Для эха выбери строку первой песни" }
            if next.line == nil { return issue + ". Для эха выбери строку второй песни" }
            return issue + ". Для эха выбери строку дальше"
        }
        guard let t = current.last else { return style == .over ? "Выбери строку для пения на новом бите" : "Выбери строку, которую заменит новый голос" }
        guard let line = next.line else { return "Выбери первые слова второй песни" }
        if let sheet = next.prepared?.sheet, let k = sheet.row(line), sheet.lines[k].silent { return "Во второй песне выбери слова, а не проигрыш" }
        if !voiceOn { return "Включи «Отделять голос» в меню «Стиль»" }
        if Rescue.careful { return "В безопасном режиме голоса не отделяются" }
        if decks.contains(where: { $0.splitFailed }) { return "Не удалось отделить голос. Выбери «После»" }
        if preparingVoices { return "Готовлю голоса" }
        if t < current.clock.position + 1.5 { return "Слишком поздно. Выбери строку дальше" }
        if style == .over { return "Нужен запас музыки перед второй строкой. Попробуй её следующий повтор" }
        return "Не получается совместить. Выбери другие строки"
    }

    /// Обе деки говорят об одном плане. Пока он не готов, не обещаем замену.
    func replacementLabel(_ d: DeckModel) -> String? {
        guard current.replacing else { return nil }
        let first = d.index == active
        guard let p = plan else {
            if (first ? d.last : d.line) == nil { return first ? "Выбери строку" : "Выбери первые слова" }
            return preparingVoices ? "Готовлю голоса" : "Строка выбрана"
        }
        if p.style == .echo { return first ? "Допоёт строку, затем эхо" : "После эха с твоей строки" }
        if let cleanerLine, first == (p.style == .over) { return "Чище на " + clockText(cleanerLine) }
        if !first { return "Вступит с твоей строчки" }
        return p.style == .over ? "Споёт на новом бите" : "Вместо этой строчки"
    }

    /// Показываем фактический общий темп и пересчёт второй песни в его долях.
    func replacementTempo(_ p: TransitionPlan) -> String? {
        guard p.replacesLine, p.style != .echo, p.beat > 0, p.tempo > 0,
              let bpm = next.prepared?.analysis.grid(at: p.enters).bpm else { return nil }
        let target = 60 / p.beat, ratio = target / (bpm * p.tempo)
        guard ratio > 1.5 || ratio < 0.75 else { return nil }
        let verb = p.pace > current.userTempo + 0.002 ? "Разгон до" : p.pace < current.userTempo - 0.002 ? "Замедление до" : "Общий темп"
        let count = ratio > 1.5 ? "× 2" : "÷ 2"
        func number(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(0...1))) }
        return "\(verb) \(Int(target.rounded())). Вторая \(number(bpm)) \(count) ≈ \(number(bpm * (ratio > 1.5 ? 2 : 0.5)))"
    }

    /// Нажали на строчку играющей песни: она допоёт её или уступит место другой.
    func quit(_ d: DeckModel, after t: Double) {
        guard d.index == active, phase != 2, d.prepared?.lyrics?.synced == true else { return }
        leaving(d, "К этой строчке уже не успеть, выбери чуть дальше") { d.last = t; d.quitAt = nil }
    }

    /// Показали место на дорожке играющей песни: на этом такте она и уйдёт. Сама песня никуда не прыгает.
    func quit(_ d: DeckModel, at t: Double) {
        guard d.index == active, phase != 2, let a = d.prepared?.analysis else { return }
        guard !d.replacing else { message = "Выбери строку в тексте песни"; return }
        leaving(d, "Сюда уже не успеть, выбери чуть дальше") { d.quitAt = a.exitBar(near: t); d.last = nil }
    }

    /// Уйти раньше или позже на столько тактов.
    func quit(_ d: DeckModel, shift bars: Int) {
        guard let a = d.prepared?.analysis, let t = d.quitAt ?? leaveAt else { return }
        quit(d, at: t + Double(bars) * a.grid(at: t).bar)
    }

    private func leaving(_ d: DeckModel, _ late: String, _ choose: () -> Void) {
        let old = (d.last, d.quitAt)
        choose()
        retake { replan() }
        guard !d.picked else { return }
        // Не успеваем: оставляем как было и объясняем.
        message = late
        if old.0 != nil || old.1 != nil { (d.last, d.quitAt) = old; retake { replan() } }
    }

    /// Пусть программа сама выберет, когда уйти.
    func quitAnywhere(_ d: DeckModel) {
        guard phase != 2 else { return }
        d.last = nil; d.quitAt = nil; d.replacing = false
        if armed != nil { cancelMix() } else { replan() }
    }

    /// Вернуть выбор программе.
    func enterAnywhere(_ d: DeckModel) {
        guard phase != 2 else { return }
        d.line = nil; d.enterAt = nil
        retake { replan() }
    }

    private func enter(_ i: Int, at t: Double) {
        decks[i].enterAt = t
        mixer.seek(i, seconds: t)
        retake { replan() }
    }

    /// Меняет план, а если сведение уже ждало своей точки, запускает ожидание заново.
    private func retake(_ change: () -> Void) {
        let again = armed != nil
        if again { mixer.disarm(); armed = nil }
        change()
        if again, let p = plan { arm(p) }
    }

    /// Приём возможен не везде и мог сдвинуть место смены. Тут помним, какое было до него, чтобы следующий приём не застрял там же.
    @ObservationIgnored private var detour: MixMoment?
    /// Сколько раз место выбирал человек. Само `moment` меняет и программа, когда время идёт.
    @ObservationIgnored private(set) var momentPicks = 0

    /// Другой приём. Пока сведение только ждёт своего места, его можно менять сколько угодно, отсчёт пойдёт уже к новому.
    func setStyle(_ s: MixStyle?) {
        guard phase != 2 else { return }
        lent = nil // стиль выбрал человек
        if current.replacing, s != .voice, s != .over {
            current.replacing = false
            current.last = nil
            if armed != nil { mixer.disarm(); armed = nil }
        }
        let was = style, place = (current.last, current.quitAt), wish = detour ?? moment
        style = s
        moment = wish
        if s?.needsVoice == true, !voiceOn { voiceOn = true; persist(); splitVoice(next); splitVoice(current) }
        retake { replan() }
        if place.0 != nil || place.1 != nil, !current.picked {
            // Человек выбрал, где песня уйдёт, и это место важнее приёма.
            style = was; (current.last, current.quitAt) = place
            retake { replan() }
            message = "К твоему месту с этим стилем уже не успеть, оставил как было"
        } else if !current.replacing, s?.needsVoice == true, preparingVoices {
            message = "Готовлю голоса"
        }
        detour = moment == wish ? nil : wish
    }

    /// «Скоро», «После припева», «В конце». Работает и во время отсчёта.
    func setMoment(_ m: MixMoment) {
        guard phase != 2, !current.picked, !current.replacing else { return }
        moment = m; detour = nil; momentPicks += 1
        guard armed != nil else { return }
        retake { replan() }
        if plan?.moment != m { message = "Это место уже прошло, взял ближайшее" }
    }

    func seek(_ i: Int, _ t: Double) {
        guard decks[i].prepared != nil, phase != 2 else { return }
        if i != active, !playing[i] {
            // Следующий трек ещё не играет: перемотка выбирает, с какого места он вступит.
            decks[i].line = nil
            enter(i, at: t)
            return
        }
        mixer.seek(i, seconds: t)
        if i == active {
            movedAt = .now
            if current.replacing { mixer.disarm(); armed = nil; plans = [] }
            Task { try? await Task.sleep(for: .milliseconds(80)); if phase == 0 { replan() } }
        }
    }

    func toggleLoop(_ i: Int, beats: Int) {
        let d = decks[i]
        guard let a = d.prepared?.analysis.grid(at: d.clock.position) else { return }
        if d.loopBeats == beats { d.loopBeats = nil; mixer.loop(i, nil); return }
        let k = ((d.clock.position - a.firstDownbeat) / a.beat + 0.1).rounded(.down)
        let start = max(0, a.firstDownbeat + k * a.beat)
        mixer.loop(i, start...(start + Double(beats) * a.beat))
        d.loopBeats = beats
    }

    func setTempo(_ i: Int, _ v: Double) {
        decks[i].userTempo = v
        mixer.set(i, DJ_TEMPO, Float(v))
        if current.replacing, phase != 2 { retake { replan() } }
        else if phase == 0 { replan() }
    }

    // MARK: Сведение

    /// Песня для планировщика. Если голос отделять не просили, про отделённый голос он не знает.
    private func mixed(_ p: Prepared) -> MixTrack {
        var m = p.mix
        if !voiceOn { m.stem = false }
        // Где вырезан мат, в голосе тишина: это место нельзя пускать по кругу.
        if let d = decks.first(where: { $0.track == p.track }), hides(d), let cut = d.patches { m.cuts = cut.map { Double($0.start) / mixRate...Double($0.start + $0.frames) / mixRate } }
        return m
    }

    func replan() {
        lastPlan = .now
        guard armed == nil else { return }
        replacementIssue = nil
        cleanerLine = nil
        guard let a = current.prepared, let b = next.prepared else { plans = []; return }
        let now = Double(current.clock.state.params.7)
        let from = mixed(a), to = mixed(b)
        func find(_ leave: Leave?) -> [TransitionPlan] {
            timed("план") { Planner.plans(from: from, deck: active, position: current.clock.position, rate: current.userTempo,
                              to: to, style: style, recent: styles, whole: auto == .full,
                              since: auto == .off ? nil : min(cameIn, current.clock.position),
                              dwell: SetPlanner.dwell(known: 0.5, level: from.profile.level, progress: progress), door: door, leave: leave, now: now) }
        }
        replacementIssue = Planner.replacementIssue(from, to, at: current.last ?? current.clock.position,
                                                    into: next.line ?? next.clock.position, rate: current.userTempo)
        if current.replacing {
            guard style == .voice || style == .over, let request = leave, request.replace, door?.line == true,
                  let line = next.line, let sheet = b.sheet, let k = sheet.row(line), !sheet.lines[k].silent else { plans = []; return }
            // Эхо работает с полными треками, даже пока отделяются голоса.
            plans = find(request).filter { $0.replacesLine && ($0.style == .echo || (from.stem && to.stem)) }
            if let first = plans.first {
                moment = first.moment
                if first.style == .voice { cleanerLine = to.cleanerRepeat(for: line) }
                if first.style == .over { cleanerLine = from.cleanerRepeat(for: request.line) }
            }
            return
        }
        plans = find(leave)
        // Выбранное место уже прошло: дальше снова решает программа.
        if plans.isEmpty, current.picked { current.last = nil; current.quitAt = nil; plans = find(nil) }
        if !plans.contains(where: { $0.moment == moment }), let f = plans.first { moment = f.moment }
    }

    func arm(_ p: TransitionPlan) {
        armed = p
        moment = p.moment
        current.loopBeats = nil
        mixer.loop(active, nil)
        mixer.arm(p)
    }

    /// Голос отделился, когда сведение уже ждало своей точки. Пока оно не началось, берём вариант с голосом, если уходить не сильно позже.
    private func improve() {
        guard let old = armed, !old.replacesLine, phase != 2, old.exit - current.clock.position > 1, old.reasons.first != "Быстрая смена" else { return }
        mixer.disarm()
        armed = nil
        replan()
        let new = plans.first { $0.moment == old.moment } ?? plans.first
        arm(new.map { $0.leave < old.leave + 15 } == true ? new! : old)
    }

    func mixButton() {
        if phase == 1 || (armed != nil && phase == 0) { current.last = nil; current.quitAt = nil; current.replacing = false; if auto != .off { auto = .off; message = "Отменено. Автопилот выключен, вернуть его: клавиша A" }; cancelMix(); return }
        guard phase == 0 else { return }
        // Сразу после перемотки план ещё старый. Ждём новый, чтобы нажатие не пропало.
        if Date.now.timeIntervalSince(movedAt) < 0.2 { Task { try? await Task.sleep(for: .milliseconds(200)); if armed == nil { mixButton() } }; return }
        if !playing[active] {
            if current.prepared != nil { togglePlay(active) }
            return
        }
        // План посчитан чуть раньше, и его точка могла уже пройти: такое сведение тут же отменилось бы само.
        if let p = plan, p.exit - p.leadLeast < current.clock.position + 0.4 { replan() }
        if let p = plan { arm(p) }
        else if let hint = replacementHint { message = hint }
    }

    func cancelMix() {
        mixer.disarm()
        armed = nil
        replan()
    }

    /// Сразу и коротко, без красоты.
    func panic() {
        guard phase != 2, next.prepared != nil else {
            message = next.prepared == nil ? "Второго трека пока нет: сначала выбери его" : "Переход уже идёт"
            return
        }
        if current.replacing { current.replacing = false; current.last = nil }
        if !playing[active] { togglePlay(1 - active); return }
        mixer.disarm()
        arm(Planner.quick(from: current.prepared.map(mixed), deck: active, position: current.clock.position + 0.1, rate: current.userTempo, to: next.prepared.map(mixed), door: door))
    }

    /// Сдвиг точек перехода по тактам.
    func nudge(exit: Int = 0, entry: Int = 0) {
        guard phase != 2, !current.replacing, current.last == nil, let p = plan, let a = current.prepared?.analysis, let b = next.prepared?.analysis,
              let i = plans.firstIndex(where: { $0.id == p.id }) ?? plans.firstIndex(where: { $0.moment == p.moment }) else { return }
        var q = p
        q.exit += Double(exit) * a.grid(at: p.exit).bar
        q.entry += Double(entry) * b.grid(at: p.entry).bar
        guard q.exit > current.clock.position + 0.5, q.exit + q.length < a.duration, q.entry >= 0, q.entry < b.duration - 20 else { return }
        plans[i] = q
        if armed != nil { mixer.disarm(); arm(q) }
    }

    // MARK: Яндекс

    func loggedIn(_ a: Account) {
        accounts.removeAll { $0.id == a.id }
        accounts.append(a)
        use(a)
        if !a.hasPlus { message = "На аккаунте \(a.name) нет Плюса: Яндекс отдаст только отрывки" }
    }

    func use(_ a: Account) {
        accountID = a.id
        persist()
        playlists = []
        if case .playlist = shelf { shelf = .search }
        loadPlaylists()
        radio.accountChanged()
        retry()
    }

    /// Аккаунт сменился: то, что не скачалось на прежнем, пробуем снова. Играющую песню это не трогает.
    private func retry() {
        failed = []
        if let t = next.track, next.error != nil, !playing[next.index] { load(t, on: next.index) }
        prefetch()
    }

    func logout(_ a: Account) {
        Task { await Yandex.shared.logout(a.id) }
        accounts.removeAll { $0.id == a.id }
        if accountID == a.id { accountID = accounts.first?.id; playlists = []; radio.accountChanged(); if accountID != nil { loadPlaylists(); retry() } }
        persist()
    }

    func loadPlaylists() { Task { await freshShelf(quiet: false) } }

    /// Полка плейлистов: новые, переименованные, с сердечком.
    private func freshShelf(quiet: Bool) async {
        guard let uid = accountID else { return }
        do {
            let p = try await Yandex.shared.playlists(of: uid)
            if uid == accountID, playlists != p { playlists = p; if pins.refresh(p) { store.save(pins, "pins") } }
        } catch { if !quiet { message = "Плейлисты не загрузились: \(error.localizedDescription)" } }
    }

    /// Идёт обновление по кнопке.
    var renewing = false
    @ObservationIgnored private var renewedAt = Date.distantPast
    @ObservationIgnored private var shelfAt = Date.now
    @ObservationIgnored private var renewTask: Task<Void, Never>?

    /// Кнопка «Обновить» и клавиша R: спросить у Яндекса полку и открытый плейлист заново.
    func renew() {
        guard !renewing else { return }
        guard accountID != nil else { message = "Сначала войди в Яндекс Музыку"; return }
        renewing = true
        Task {
            async let shelf: Void = freshShelf(quiet: false)
            await freshList(quiet: false)
            await shelf
            renewing = false
        }
    }

    /// Друг добавил песню с телефона: открытый плейлист сам подхватит её за минуту. Во время сведения и поиска не лезем.
    private func freshen() {
        guard phase != 2, !busy, !renewing, renewTask == nil, accountID != nil else { return }
        let now = Date.now
        if case .playlist(let p) = shelf, now.timeIntervalSince(renewedAt) > (p.isLikes ? 300 : 60) {
            renewTask = Task { await freshList(quiet: true); renewTask = nil }
        } else if now.timeIntervalSince(shelfAt) > 180 {
            shelfAt = now
            renewTask = Task { await freshShelf(quiet: true); renewTask = nil }
        }
    }

    /// Список открытого плейлиста меняется на месте: прокрутка, музыка и очередь остаются как были.
    private func freshList(quiet: Bool) async {
        guard case .playlist(let p) = shelf else { if !quiet { message = "Плейлисты обновлены" }; return }
        renewedAt = .now
        do {
            let t = try await Yandex.shared.tracks(in: p, as: reader(p))
            // Пока ждали ответ, открыли другое.
            guard case .playlist(let q) = shelf, q.id == p.id, !busy else { return }
            guard let n = Playlist.news(results, t), !(quiet && t.isEmpty) else { if !quiet { message = "Новых песен в «\(p.title)» нет" }; return }
            results = t; openList = t
            checkReady()
            if pins.has(p), !t.isEmpty { let store = store; Task.detached(priority: .utility) { store.save(t, Pins.file(p)) } }
            if n.added > 0 { message = "«\(p.title)»: \(n.added) \(plural(n.added, "новая песня", "новые песни", "новых песен"))" }
            else if !quiet { message = n.gone > 0 ? "«\(p.title)»: убрали \(n.gone) \(plural(n.gone, "песню", "песни", "песен"))" : "«\(p.title)»: поменялся порядок" }
        } catch { if !quiet { message = error is URLError ? "Нет связи с Яндексом, список прежний" : "Не обновилось: \(error.localizedDescription)" } }
    }

    func typing() {
        suggestTask?.cancel()
        let q = query
        guard q.count > 1, !q.contains("://"), q != searched else { suggestions = []; return }
        suggestTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let s = await Yandex.shared.suggest(q)
            if !Task.isCancelled, q == query { suggestions = s }
        }
    }

    func search() {
        suggestTask?.cancel()
        suggestions = []
        searched = query
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        go(.search)
        browse {
            if let tracks = try await Yandex.shared.open(link: q, as: self.accountID) { return .init(tracks: tracks) }
            var r = try await Yandex.shared.search(q, as: self.accountID)
            let words = q.lowercased().split(separator: " ")
            let mine = self.files.filter { t in let s = "\(t.artist) \(t.title)".lowercased(); return words.allSatisfy { s.contains($0) } }
            r.tracks = mine + r.tracks
            return r
        }
    }

    func open(_ p: Playlist) {
        go(.playlist(p))
        renewedAt = .now
        let uid = reader(p), file = pins.has(p) ? Pins.file(p) : nil, store = store
        browse {
            // Закреплённый показываем сразу из запаса, а свежий список приходит следом.
            var old: [Track] = []
            if let file {
                old = await Task.detached(priority: .userInitiated) { store.load(file, as: [Track].self) ?? [] }.value
                if !old.isEmpty, !Task.isCancelled { self.results = old; self.openList = old; self.checkReady() }
            }
            do {
                let t = try await Yandex.shared.tracks(in: p, as: uid)
                guard !Task.isCancelled else { return .init() }
                self.openList = t
                if let file, !t.isEmpty { Task.detached(priority: .utility) { store.save(t, file) } }
                return .init(tracks: t)
            } catch {
                guard !old.isEmpty, !Task.isCancelled else { throw error }
                self.message = error is URLError ? "Нет связи с Яндексом, показываю сохранённый список" : "\(error.localizedDescription). Показываю сохранённый список"
                return .init(tracks: old)
            }
        }
    }

    func openRadio() { browseTask?.cancel(); busy = false; if shelf != .radio { go(.radio) } }

    func open(_ a: Artist) {
        go(.artist(a))
        browse {
            async let alike = Yandex.shared.similarArtists(a.id, as: self.accountID)
            let t = try await Yandex.shared.artist(a.id, as: self.accountID)
            return .init(tracks: t, artists: Array(await alike.prefix(10)))
        }
    }

    /// Имя артиста в строке трека: открыть его карточку.
    func openArtist(of t: Track) {
        let name = t.artist.components(separatedBy: ", ")[0]
        if let id = t.artistID { open(Artist(id: id, name: name, cover: nil, count: 0)) } else { query = name; search() }
    }

    func open(_ c: Chart) {
        go(.chart(c))
        browseTask?.cancel()
        let name = "hits-\(c.rawValue)", old = store.load(name, as: ChartList.self)
        func show(_ l: ChartList) { results = l.tracks; marks = l.marks; checkReady() }
        if let old { show(old); if old.whole, Date.now.timeIntervalSince(old.at) < 12 * 3600 { busy = false; return } }
        busy = true
        browseTask = Task {
            do {
                let l = try await Yandex.shared.fullChart(c, as: accountID) { part in
                    await MainActor.run { if old == nil, self.shelf == .chart(c) { show(part) } }
                }
                guard !Task.isCancelled else { return }
                if l.tracks.count >= (old?.tracks.count ?? 0) / 2 { store.save(l, name); show(l) }
            } catch {
                guard !Task.isCancelled else { return }
                // Deezer не открылся: для чарта мира есть запасной вариант у самого Яндекса.
                if old == nil, c == .world, let r = try? await Yandex.shared.chart(c, as: accountID), !Task.isCancelled { results = r.tracks; marks = r.marks; checkReady() }
                else if old == nil { message = (error as? URLError) != nil ? "Чарт не открылся: нет связи" : error.localizedDescription }
            }
            busy = false
        }
    }

    private func go(_ s: Shelf) {
        if shelf != s { history.append((shelf, results, foundPlaylists, foundArtists, marks, query)); if history.count > 20 { history.removeFirst() } }
        shelf = s
        results = []; foundPlaylists = []; foundArtists = []; marks = [:]; corrected = nil; suggestions = []
    }

    var canGoBack: Bool { !history.isEmpty }
    func back() {
        guard let h = history.popLast() else { return }
        browseTask?.cancel(); busy = false
        (shelf, results, foundPlaylists, foundArtists, marks, query) = h
        checkReady()
    }

    func similar(to t: Track) {
        guard case .yandex(let id, _) = t.source else { return }
        go(.similar(t))
        browse { .init(tracks: try await Yandex.shared.similar(id, as: self.accountID)) }
    }

    func showFiles() { browseTask?.cancel(); busy = false; go(.files); results = files; checkReady() }

    private func browse(_ work: @escaping () async throws -> Yandex.SearchResult) {
        browseTask?.cancel()
        busy = true
        browseTask = Task {
            do {
                let r = try await work()
                guard !Task.isCancelled else { return }
                results = r.tracks; foundPlaylists = r.playlists; foundArtists = r.artists; marks = r.marks; corrected = r.corrected
                checkReady()
            } catch {
                guard !Task.isCancelled else { return }
                results = []; foundPlaylists = []; foundArtists = []
                message = (error as? URLError) != nil ? "Нет связи с Яндексом. Скачанные треки всё равно играют" : error.localizedDescription
            }
            busy = false
        }
    }

    /// Что из списка уже скачано. Диск спрашиваем в стороне: длинный плейлист подвешивал картинку.
    private func checkReady() {
        let list = results
        guard !list.isEmpty else { return }
        Task {
            let here = await Task.detached(priority: .userInitiated) { [store] in Set(list.filter { store.isReady($0) }.map(\.id)) }.value
            if !here.isSubset(of: ready) { ready.formUnion(here) }
        }
    }

    var visible: [Track] { cleanOnly ? results.filter { !$0.explicit } : results }

    // MARK: Совет

    /// Собираем кандидатов, показываем сразу, потом слушаем лучших и пересчитываем.
    func refreshAdvice(force: Bool = false) {
        guard let track = current.track, let now = current.prepared else { return }
        if !force, adviceFor == track.id { return }
        // Что висело наверху и не пригодилось, в следующий раз уступит место другим.
        if let old = adviceFor, old != track.id { habits.pass(advice.prefix(4).map(\.track).filter { $0.id != track.id }); store.save(habits, "habits") }
        adviceFor = track.id
        adviceTask?.cancel()
        advising = true
        advice = []
        let uid = accountID, list = openList + files, clean = cleanOnly
        adviceTask = Task(priority: .utility) {
            var lists: [(Advisor.Source, [Track])] = [(.playlist, list)]
            if case .yandex(let id, _) = track.source {
                async let alike = try? Yandex.shared.similar(id, as: uid)
                async let wave = Yandex.shared.wave(id, as: uid)
                async let kin = Yandex.shared.kin(track.artistID, as: uid)
                lists += [(.similar, await alike ?? []), (.wave, await wave), (.kin, await kin)]
            }
            // Чарты уже почищены и лежат на диске. Каждый идёт своим списком, а подходящие по жанру и языку сами выйдут вперёд.
            let hits = Chart.allCases.compactMap { store.load("hits-\($0.rawValue)", as: ChartList.self)?.tracks }
            lists += hits.map { (.chart, $0) }
            if hits.isEmpty, let raw = try? await Yandex.shared.chart(.russia, as: uid) { lists.append((.chart, raw.tracks)) }
            guard !Task.isCancelled else { return }
            // Сколько людей знают артистов из советов Яндекса.
            let stars = lists.filter { [.similar, .wave, .kin].contains($0.0) }.flatMap { $0.1.prefix(30) }.compactMap { $0.artistIDs?.first ?? $0.artistID }
            let fans = await Yandex.shared.fans(of: stars, as: uid)
            guard !Task.isCancelled else { return }
            if fans.count > fansKept { fansKept = fans.count; store.save(fans, "fans") }
            let habits = habits
            let skip = played.union(failed).union(queue.map(\.id)).union(decks.compactMap { $0.track?.id })
            // Песен тут сотни, и окно на это время замирало бы: считаем в стороне.
            let pool = lists, songs = playedSongs, heard = playedTracks
            var all = await Task.detached(priority: .utility) { Advisor.candidates(pool, after: track, skip: skip, skipSongs: songs, cleanOnly: clean, recent: heard, fans: fans, tired: { habits.tired($0) }) }.value
            guard !Task.isCancelled else { return }
            let mix = now.mix, place = progress, before = playedTracks.suffix(5) + [track]
            // Что уже скачано, оцениваем сразу и бесплатно.
            let store = store, raw = all
            // Что уже звучало сегодня: по этому видно, пора поднимать зал или дать передышку.
            let past = await Task.detached(priority: .utility) { before.compactMap { t in store.analysis(t).map { SetItem(track: t, analysis: $0) } } }.value
            all = await Task.detached(priority: .utility) { raw.map { a in store.mix(a.track).map { Advisor.judge(a, current: mix, next: $0, past: past, progress: place) } ?? a } }.value
            guard !Task.isCancelled else { return }
            for a in all where a.checked { mark(a.track) }
            all = Advisor.short(all)
            @MainActor func show() {
                let gone = failed.union(queue.map(\.id)).union(decks.compactMap { $0.track?.id })
                advice = timed("советы") { Advisor.tidy(all.filter { !gone.contains($0.id) }) }
            }
            show()
            // Остальных скачиваем и считаем темп, пока играет музыка. Советы Яндекса и свои по очереди.
            let wait = all.filter { !$0.checked }, theirs = wait.filter(\.yandex), ours = wait.filter { !$0.yandex }
            let line = (0..<max(theirs.count, ours.count)).flatMap { i in [theirs, ours].compactMap { $0.indices.contains(i) ? $0[i].track : nil } }
            var left = line[...]
            @MainActor func work() async {
                while let t = left.popFirst() {
                    // Трек, который грузится на деку, важнее.
                    while decks.contains(where: \.loading), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                    guard !Task.isCancelled else { return }
                    guard advice.contains(where: { $0.id == t.id }) else { continue }
                    let p = try? await store.prepare(t, account: uid).0
                    guard !Task.isCancelled else { return }
                    guard let p, !(clean && p.lyrics?.rude == true) else { all.removeAll { $0.id == t.id }; show(); continue }
                    mark(t)
                    guard let a = all.first(where: { $0.id == t.id }) else { continue }
                    let judged = await Task.detached(priority: .utility) { Advisor.judge(a, current: mix, next: p.mix, past: past, progress: place) }.value
                    guard !Task.isCancelled else { return }
                    if let i = all.firstIndex(where: { $0.id == t.id }) { all[i] = judged }
                    show()
                }
            }
            // По два сразу: пока один качается, второй разбирается.
            async let one: Void = work()
            async let two: Void = work()
            _ = await (one, two)
            guard !Task.isCancelled else { return }
            advising = false
            await stockCharts()
        }
    }

    /// Чарты собираются из сотни запросов, поэтому готовим их заранее, раз в сутки и когда больше делать нечего.
    private func stockCharts() async {
        for c in Chart.allCases {
            let name = "hits-\(c.rawValue)", old = store.load(name, as: ChartList.self)
            if let old, old.whole, Date.now.timeIntervalSince(old.at) < 24 * 3600 { continue }
            guard !Task.isCancelled, let l = try? await Yandex.shared.fullChart(c, as: accountID, step: { _ in }), !Task.isCancelled else { return }
            if l.tracks.count >= (old?.tracks.count ?? 0) / 2 { store.save(l, name) }
        }
    }
    @ObservationIgnored private(set) var habits = Habits()
    @ObservationIgnored private var fansKept = 0

    /// Песня скачана. Об одной и той же говорим один раз: каждая запись заставляет весь список песен собираться заново.
    private func mark(_ t: Track) { if !ready.contains(t.id) { ready.insert(t.id) } }

    private func remember(_ t: Track) {
        played.insert(t.id); playedTracks.append(t)
        habits.play(t); store.save(habits, "habits")
    }

    private var playedSongs: Set<String> { Set(playedTracks.map(Advisor.songKey)) }

    func take(_ a: Advice) { advice.removeAll { $0.id == a.id }; add(a.track) }

    // MARK: Файлы и заготовка

    func addFiles(_ urls: [URL], toDeck deck: Int? = nil) {
        Task {
            let found = await Track.scan(urls)
            guard !found.isEmpty else { message = "Тут нет музыки, которую я умею открывать"; return }
            for t in found where !files.contains(where: { $0.id == t.id }) { files.append(t) }
            store.save(files, "files")
            if let deck { load(found[0], on: deck) } else { showFiles() }
        }
    }

    func forget(_ t: Track) { files.removeAll { $0.id == t.id }; store.save(files, "files"); results.removeAll { $0.id == t.id } }

    @ObservationIgnored private var stockTask: Task<Void, Never>?
    @ObservationIgnored private var stocked: [String] = []
    /// Очередь и верхние советы держим в памяти уже распакованными: на деку песня встаёт сразу, а не через полсекунды.
    /// Следом по одной ищем в них мат и отделяем голос. Это остаётся на диске, второй раз считать не нужно.
    private func stock() {
        guard !Rescue.careful else { return }
        let list = (queue.prefix(6) + advice.prefix(4).map(\.track)).map(\.id)
        guard list != stocked else { return }
        stocked = list
        stockTask?.cancel()
        stockTask = Task(priority: .utility) {
            try? await Task.sleep(for: .seconds(2)) // советы приходят пачками, ждём, пока устоятся
            let songs = (queue.prefix(6) + advice.prefix(4).map(\.track)).filter { store.isReady($0) }
            // Ближайшую слушаем сразу, не дожидаясь тишины: к загрузке на деку мат в ней должен быть уже найден.
            if blur, let t = songs.first { let uid = accountID; Task(priority: .medium) { await store.warmWords(t, account: uid) } }
            for t in songs { if Task.isCancelled { return }; await store.warm(t) }
            for t in songs { guard await ahead(t) else { return } }
        }
    }

    /// Найти мат и отделить голос заранее, но только когда это никому не мешает: песня на деке важнее, и во время сведения тоже ждём.
    private func ahead(_ t: Track) async -> Bool {
        if blur { guard await quiet() else { return false }; await store.warmWords(t, account: accountID) }
        if voiceOn { guard await quiet() else { return false }; await store.warmVoice(t) }
        return !Task.isCancelled
    }
    private func quiet() async -> Bool {
        while phase != 0 || decks.contains(where: { $0.loading || $0.splitting || $0.blurring }) {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return false }
        }
        return !Rescue.careful && !Task.isCancelled
    }

    /// Очередь готовим заранее, пока играет музыка.
    private func prefetch() {
        prefetchTask?.cancel()
        stock()
        let todo = queue.prefix(5)
        let uid = accountID
        prefetchTask = Task(priority: .utility) {
            for t in todo {
                if Task.isCancelled { return }
                if store.isReady(t) { mark(t); continue }
                guard (try? await store.prepare(t, account: uid, keep: true)) != nil else { continue }
                mark(t)
                stocked = []; stock()
            }
        }
    }

    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    func downloadAll() {
        if download != nil { downloadTask?.cancel(); download = nil; return }
        let all = visible, list = all.filter { !ready.contains($0.id) }
        guard !list.isEmpty else { message = "Всё уже скачано"; make(all, missed: 0); return }
        download = (0, list.count)
        let uid = accountID
        downloadTask = Task(priority: .utility) {
            var failed = 0
            for (i, t) in list.enumerated() {
                if Task.isCancelled { return }
                if store.isReady(t) { mark(t); download = (i + 1, list.count); continue } // скачана раньше
                let quick = Task(priority: playing.contains(true) ? .utility : .medium) { _ = try await store.prepare(t, account: uid) }
                do { try await quick.value; mark(t) } catch { failed += 1 }
                if Task.isCancelled { return }
                download = (i + 1, list.count)
                try? await Task.sleep(for: .milliseconds(300))
            }
            download = nil
            message = failed == 0 ? "Готово: \(list.count) можно играть без интернета" : "Скачано \(list.count - failed), не вышло \(failed)"
            make(all, missed: failed)
        }
    }

    /// Сколько песен из скачанных списков уже готово целиком: голос отделён, мат найден.
    var making: (done: Int, total: Int)?
    @ObservationIgnored private var makeList: [Track] = []
    /// Список скачан. По одной готовим песни к вечеру, каждая считается один раз и остаётся на диске.
    /// `missed`: сколько песен не скачалось, об этом скажем и в конце.
    private func make(_ list: [Track], missed: Int) {
        let known = Set(makeList.map(\.id)), fresh = list.filter { store.isReady($0) && !known.contains($0.id) }
        guard voiceOn || blur, !Rescue.careful, !fresh.isEmpty else { return }
        makeList += fresh
        if making != nil { making!.total = makeList.count; return } // уже идёт, новые песни встали в конец
        making = (0, makeList.count)
        Task(priority: .utility) {
            var worked = false
            if voiceOn, store.usesHTDemucs, !store.loud {
                let batch = makeList
                let order = await Task.detached(priority: .utility) { [store] in store.voicePrepOrder(batch) }.value
                // Во время чтения карт в конец могли добавить ещё один список.
                if voiceOn, !store.loud { makeList.replaceSubrange(batch.indices, with: order) }
            }
            while let m = making, m.done < makeList.count {
                let t = makeList[m.done], voice = !voiceOn || store.voiceReady(t), words = blur ? await store.wordsReady(t) : true
                if !voice || !words {
                    if !worked, missed == 0 { message = "Скачано. Теперь готовлю песни к вечеру, программу не закрывай" }
                    worked = true
                    // Музыка молчит, значит, мешать нечему: считаем в полную силу. Иначе тихо, в фоне.
                    guard await Task(priority: playing.contains(true) ? .utility : .medium, operation: { await ahead(t) }).value else { break }
                }
                making?.done += 1
            }
            if making?.done == makeList.count { message = missed == 0 ? "Песни готовы к вечеру, можно играть без интернета" : "Песни готовы к вечеру, кроме тех, что не скачались: \(missed)" }
            making = nil; makeList = []
        }
    }
}

extension Track: Transferable {
    public static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .json) }
}
