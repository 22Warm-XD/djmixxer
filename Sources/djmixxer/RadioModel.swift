import DJKit
import SwiftUI

/// Радио в программе: собирает свои песни, подкладывает подобранное в общую очередь и помнит, что из очереди поставило оно.
/// Играет, сводит и советует по-прежнему сама программа, второго плеера тут нет.
@MainActor @Observable
final class RadioModel {
    var on = false
    /// Подбирает следующую песню.
    var busy = false
    /// Что сейчас происходит или мешает, для человека.
    var note: String?
    var kinds = Set(Radio.Kind.allCases)
    /// По каким песням крутить. nil = по всем своим.
    var source: Playlist?
    /// Что в очереди и на деках поставило радио и почему.
    private(set) var picks: [String: Radio.Pick] = [:]
    /// Последние песни радио, новые впереди.
    private(set) var log: [Radio.Pick] = []
    /// Сколько своих песен нашлось.
    private(set) var size = 0

    @ObservationIgnored private unowned var app: AppModel! = nil
    @ObservationIgnored private var station: RadioStation! = nil
    @ObservationIgnored private var mine: [Track] = []
    /// Чей это список. nil = ещё не собран.
    @ObservationIgnored private var mineOf: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var gathering: Task<Void, Never>?
    /// После неудачи пробуем не сразу.
    @ObservationIgnored private var pause = Date.distantPast
    /// Музыку должно включить само радио: его только что запустили, а на деках пусто.
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var started = Date.distantPast
    /// Автопилот включило радио, оно его и выключит.
    @ObservationIgnored private var gave = false

    private struct Saved: Codable { var on: Bool, kinds: Set<Radio.Kind>, source: Playlist?, gave: Bool, picks: [Radio.Pick] }
    private func save() { app.store.save(Saved(on: on, kinds: kinds, source: source, gave: gave, picks: Array(picks.values)), "radio") }

    /// `again`: программа упала и продолжает вечер, значит, и радио продолжается. При обычном запуске оно выключено, а его песни остаются в очереди обычными.
    func begin(_ app: AppModel, again: Bool) {
        self.app = app
        let store = app.store
        station = RadioStation(.init(
            remixes: { [weak app] t in try await Yandex.shared.remixes(of: t, as: await app?.accountID) },
            similar: { [weak app] t in try await Yandex.shared.alike(t, as: await app?.accountID) },
            // Файл лежит на маке: интернет не нужен, даже если песню ещё не разбирали.
            ready: { store.file(for: $0) != nil && !store.suspicious($0) },
            known: { store.analysis($0) },
            prepare: { [weak app] t in
                // Песня, которая грузится на деку, важнее.
                while await app?.decks.contains(where: \.loading) == true { try await Task.sleep(for: .milliseconds(200)) }
                guard let app else { throw CancellationError() }
                if await !app.cleanOnly, store.isReady(t), !store.suspicious(t), let a = store.analysis(t) { return (a, false) }
                let p = try await store.prepare(t, account: await app.accountID).0
                return (p.analysis, p.lyrics?.rude == true)
            }), finds: store.load("radio-finds", as: RadioStation.Finds.self) ?? .init())
        guard let s = store.load("radio", as: Saved.self) else { return }
        if !s.kinds.isEmpty { kinds = s.kinds }
        source = s.source
        if again, s.on { on = true; gave = s.gave; picks = Dictionary(s.picks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        else if s.on { if s.gave, app.auto == .hits { app.auto = .off }; save() }
    }

    // MARK: Кнопки

    func toggle() { on ? stop("Радио выключено, эта песня доиграет") : start() }

    func start() {
        guard !on else { return }
        on = true; opening = true; started = .now; note = nil; pause = .distantPast; log = []
        // Поток должен идти сам, без нажатий на каждой песне.
        if app.auto == .off { app.auto = .hits; gave = true } else { gave = false }
        save()
        app.message = "Радио включено, дальше свожу сам"
        Task { await station.restart(); look() }
    }

    func stop(_ why: String? = nil) {
        guard on else { return }
        on = false; opening = false; busy = false; note = nil
        task?.cancel(); task = nil
        gathering?.cancel(); gathering = nil
        let theirs = Set(picks.keys)
        app.queue.removeAll { theirs.contains($0.id) }
        if gave, app.auto == .hits { app.auto = .off }
        gave = false; picks = [:]
        save()
        if let why { app.message = why }
    }

    func set(_ k: Radio.Kind, _ value: Bool) {
        if value { kinds.insert(k) } else if kinds.count > 1 { kinds.remove(k) } else { app.message = "Хотя бы одно должно остаться"; return }
        again()
    }
    func use(_ p: Playlist?) {
        guard source?.id != p?.id else { return }
        source = p; mine = []; mineOf = nil; size = 0
        gathering?.cancel(); gathering = nil
        again()
    }

    /// Настройки поменялись: то, что радио уже положило в очередь, подбираем заново. Песню на деке и свои песни не трогаем.
    private func again() {
        save()
        guard on else { return }
        task?.cancel(); task = nil; busy = false; pause = .distantPast
        let theirs = Set(picks.keys)
        app.queue.removeAll { theirs.contains($0.id) }
        look()
    }

    /// Сменили аккаунт: песни теперь другие, а то, что уже в очереди, пусть играет.
    func accountChanged() {
        gathering?.cancel(); gathering = nil
        mine = []; mineOf = nil; size = 0; pause = .distantPast
        task?.cancel(); task = nil; busy = false
        Task { await station.restart() }
    }

    // MARK: Общая очередь

    /// Эту песню поставило радио.
    func pick(_ t: Track) -> Radio.Pick? { on ? picks[t.id] : nil }
    /// Человек поставил песню сам: её версии из того, что подложило радио, убираем, иначе они пойдут почти подряд.
    func claim(_ list: [Track]) {
        guard on else { return }
        let extra = Set(app.queue.filter { t in picks[t.id] != nil && list.contains { Radio.same($0, t) } }.map(\.id))
        if !extra.isEmpty { app.queue.removeAll { extra.contains($0.id) } }
        for t in list { picks[t.id] = nil }
    }
    /// Куда встаёт песня, выбранная руками: после своих, но раньше тех, что подобрало радио.
    var place: Int { on ? (app.queue.lastIndex { picks[$0.id] == nil }.map { $0 + 1 } ?? 0) : app.queue.count }

    /// Раз в секунду: не пора ли подложить песню.
    func look() {
        guard on else { return }
        // Помним только то, что ещё в деле.
        let here = Set(app.decks.compactMap { $0.track?.id } + app.queue.map(\.id))
        if picks.keys.contains(where: { !here.contains($0) }) { picks = picks.filter { here.contains($0.key) }; save() }
        if opening { open() }
        guard task == nil, app.queue.count < Radio.ahead, Date.now > pause else { return }
        busy = true
        // Пока музыки нет, спешим. Потом подбор идёт тихо, в стороне от звука и картинки.
        task = Task(priority: app.playing.contains(true) ? .utility : .userInitiated) {
            await feed()
            if !Task.isCancelled { task = nil; busy = false }
        }
    }

    /// Радио только что включили, а музыки ещё нет: запускаем первое, что готово. Как только заиграло, больше не вмешиваемся.
    private func open() {
        guard !app.playing.contains(true), Date.now.timeIntervalSince(started) < 60 else { opening = false; return }
        guard !app.decks.contains(where: \.loading) else { return }
        if let d = [app.current, app.next].first(where: { $0.prepared != nil }) { opening = false; app.togglePlay(d.index); app.fillNext(); return }
        guard app.decks.allSatisfy({ $0.track == nil }), let t = app.queue.first(where: { app.store.isReady($0) }) ?? app.queue.first else { return }
        app.queue.remove(at: app.queue.firstIndex(of: t)!)
        app.load(t, on: app.active, force: false, play: true)
    }

    private func feed() async {
        await gather()
        while on, !Task.isCancelled, app.queue.count < Radio.ahead {
            let list = mine + (source == nil ? app.files : [])
            guard !list.isEmpty else { return empty() }
            let decks = [app.current.track, app.next.track].compactMap { $0 }
            let past = Radio.Past(recent: app.playedTracks + decks + app.queue, skip: app.failed, clean: app.cleanOnly, tired: { [habits = app.habits] in habits.tired($0) })
            let a = await station.next(.init(mine: list, past: past, kinds: kinds, online: app.accountID != nil && !Rescue.careful, progress: app.progress))
            guard on, !Task.isCancelled else { return }
            app.failed.formUnion(a.failed)
            note = a.offline ? "Нет интернета, ставлю только скачанное" : app.accountID == nil ? "Входа в Яндекс Музыку нет, ставлю только скачанное" : a.refused ? a.trouble : nil
            guard let p = a.pick else { return dry(a) }
            put(p)
            let finds = await station.finds
            Task.detached(priority: .utility) { [store = app.store] in store.save(finds, "radio-finds") }
        }
    }

    private func put(_ p: Radio.Pick) {
        // Пока подбирали, эту же песню могли поставить последней руками. Тогда подбираем дальше.
        if let last = app.queue.last ?? app.next.track ?? app.current.track, Radio.same(last, p.track) { return }
        picks[p.id] = p
        log.insert(p, at: 0)
        if log.count > 12 { log.removeLast() }
        save()
        app.queue.append(p.track)
        if opening { open() } else if app.current.track != nil, app.phase != 2 { app.fillNext() }
    }

    /// Своих песен нет совсем.
    private func empty() {
        if app.accountID == nil { return stop("Войди в Яндекс Музыку или добавь свои файлы, и радио заиграет") }
        if note == nil { return stop(source == nil ? "Своих песен пока нет: поставь лайки в Яндекс Музыке или добавь файлы" : "В этом плейлисте пусто, выбери другой") }
        stuck(note!)
    }
    /// Песни есть, а поставить нечего.
    private func dry(_ a: RadioStation.Answer) {
        stuck(a.offline ? "Нет интернета, а скачанных песен для радио не хватило" : a.trouble ?? (app.accountID == nil ? "Скачанных песен нет. Войди в Яндекс Музыку, и радио заиграет" : "Подходящих песен больше нет, добавь ещё"))
    }
    /// Музыка идёт: её подхватят советы, а радио попробует позже. Музыки нет: выключаемся и говорим почему.
    private func stuck(_ why: String) {
        note = why; pause = .now + 20
        if !app.playing.contains(true), !app.decks.contains(where: { $0.loading || $0.prepared != nil }) { stop(why) }
    }

    // MARK: Свои песни

    /// Список хранится на диске, поэтому второй раз радио стартует сразу и без интернета. Старше двенадцати часов обновляем в стороне.
    private struct Mine: Codable { var at: Date, tracks: [Track] }

    private func gather() async {
        guard let uid = app.accountID else { mine = []; mineOf = nil; size = app.files.count; return }
        let from = source, name = "radio-" + (from.map { String(Pins.file($0).dropFirst(4)) } ?? uid.filter(\.isNumber)), store = app.store
        guard mineOf != name || mine.isEmpty else { return }
        if let old = await Task.detached(priority: .userInitiated, operation: { store.load(name, as: Mine.self) }).value, !old.tracks.isEmpty {
            take(old.tracks, name)
            if Date.now.timeIntervalSince(old.at) > 12 * 3600 { collect(name, from, uid, first: nil) }
            return
        }
        // Первый раз: ждём первый непустой список, остальные придут следом.
        await withCheckedContinuation { c in collect(name, from, uid, first: c) }
    }
    private func take(_ list: [Track], _ name: String) { mine = list; mineOf = name; size = list.count + (source == nil ? app.files.count : 0) }

    private func collect(_ name: String, _ from: Playlist?, _ uid: String, first: CheckedContinuation<Void, Never>?) {
        var first = first
        gathering?.cancel()
        gathering = Task(priority: first == nil ? .utility : .userInitiated) {
            defer { first?.resume(); first = nil }
            var all: [Track] = [], ids: Set<String> = [], whole = true
            do {
                let lists: [Playlist] = if let from { [from] } else if app.playlists.isEmpty { try await Yandex.shared.playlists(of: uid) } else { app.playlists }
                for p in lists.prefix(30) {
                    do {
                        for t in try await Yandex.shared.tracks(in: p, as: app.reader(p)) where ids.insert(t.id).inserted { all.append(t) }
                    } catch { whole = false; if error is URLError || from != nil { throw error } }
                    guard !Task.isCancelled else { return }
                    if first != nil, !all.isEmpty { take(all, name); first?.resume(); first = nil }
                    if all.count > 6000 { break }
                }
            } catch {
                whole = false
                guard !Task.isCancelled else { return }
                note = error is URLError ? "Нет интернета, список твоих песен не открылся" : error.localizedDescription
            }
            guard !all.isEmpty, whole || mine.count < all.count else { return }
            take(all, name)
            // Собралось не всё: в следующий раз соберём снова.
            let kept = Mine(at: whole ? .now : .distantPast, tracks: all)
            Task.detached(priority: .utility) { [store = app.store] in store.save(kept, name) }
        }
    }
}
