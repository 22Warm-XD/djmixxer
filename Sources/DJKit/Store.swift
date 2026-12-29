import Foundation
import os

/// Подготовленный трек: файл на диске, разбор и текст. После подготовки интернет не нужен.
public struct Prepared: Sendable {
    public var track: Track
    public var file: URL
    public var analysis: TrackAnalysis { didSet { memo = Memo() } }
    public var lyrics: Lyrics? { didSet { memo = Memo() } }
    /// Второе мнение от macOS. nil = ещё не послушали или система не умеет.
    public var ear: Ear? { didSet { memo = Memo() } }
    /// Карта отделённого голоса. Появляется чуть позже остального.
    public var map: VoiceMap? { didSet { memo = Memo() } }
    /// Голос уже загружен в деку отдельно.
    public var stem = false { didSet { memo = Memo() } }
    /// Где поют: по тексту, без него по отделённому голосу, а пока он не готов, по мнению macOS.
    /// Считается один раз: разбирать текст заново на каждый план дорого, от этого дёргалась картинка.
    public var mix: MixTrack { memo.get(make) }

    /// Текст для экрана: с отметками, где играет только мелодия.
    public var sheet: Lyrics? {
        lyrics.map { l in memo.sheet { l.sheet(sung: map?.lines ?? ear.flatMap { $0.voice.isEmpty ? nil : $0.voice.filter { $0.end > $0.start }.map { $0.start...$0.end } }, duration: analysis.duration) } }
    }

    /// Где поют, для дорожек на экране. nil = неизвестно или слов нет.
    public var singing: [ClosedRange<Double>]? { memo.voice(voicePlaces) }

    /// С прошлого взгляда в этой песне ничего не поменяли.
    public func same(_ o: Prepared) -> Bool { memo === o.memo }

    private var memo = Memo()
    private final class Memo: @unchecked Sendable {
        private let lock = NSLock()
        private var value: MixTrack?, page: Lyrics?, places: [ClosedRange<Double>]??
        func voice(_ make: () -> [ClosedRange<Double>]?) -> [ClosedRange<Double>]? {
            lock.lock()
            if let places { lock.unlock(); return places }
            lock.unlock()
            let v = make() // сам берёт `mix` под этим же замком
            lock.lock(); defer { lock.unlock() }
            places = .some(v)
            return v
        }
        func get(_ make: () -> MixTrack) -> MixTrack {
            lock.lock(); defer { lock.unlock() }
            if let value { return value }
            let v = make()
            value = v
            return v
        }
        func sheet(_ make: () -> Lyrics) -> Lyrics {
            lock.lock(); defer { lock.unlock() }
            if let page { return page }
            let v = make()
            page = v
            return v
        }
    }

    public init(track: Track, file: URL, analysis: TrackAnalysis, lyrics: Lyrics? = nil, ear: Ear? = nil, map: VoiceMap? = nil, stem: Bool = false) {
        self.track = track; self.file = file; self.analysis = analysis; self.lyrics = lyrics; self.ear = ear; self.map = map; self.stem = stem
    }

    private func make() -> MixTrack {
        if lyrics?.synced != true, map == nil, let sung = ear?.sung { return MixTrack(analysis: analysis, vocals: sung) }
        var out = MixTrack(analysis: analysis, vocals: lyrics?.vocals ?? [], hooks: lyrics?.hooks ?? [], voiceUnknown: lyrics.map { !$0.synced } ?? false,
                        starts: lyrics.map { l in l.synced ? l.lines.filter { !$0.text.isEmpty && $0.text != "♪" }.map(\.time) : [] } ?? [], map: map, stem: stem)
        out.verifiedBeats = ear?.beats ?? []
        out.sheet = lyrics?.fitted(to: analysis.duration).sungLines(analysis.duration) ?? []
        return out
    }
}

public final class Store: Sendable {
    private let larder = Larder(), voices: VoiceShelf, ears = Listening()
    private struct HTCache: Sendable {
        let shelf: VoiceShelf, vocal: Bool

        func read(_ key: String) -> (VoiceTrack, VoiceMap)? {
            guard let map = shelf.map(key), let track = shelf.load(key) else { return nil }
            return (track, map)
        }

        func save(_ key: String, _ track: VoiceTrack, _ map: VoiceMap) {
            shelf.save(key, track)
            shelf.saveMap(key, map)
        }
    }

    typealias HTSeparator = @Sendable (PCM, Bool, @Sendable () -> Bool) async -> VoiceTrack?
    private let separateHT: HTSeparator
    private let htCaches: [HTCache] // Лучшая доступная модель идёт первой.
    public var usesHTDemucs: Bool { !htCaches.isEmpty }
    /// Играет музыка или программа закрывается: нейросеть не запускаем, а начатый расчёт бросаем. Видеокарта и память нужны залу.
    private let noise = OSAllocatedUnfairLock(initialState: false)
    public var loud: Bool { get { noise.withLock { $0 } } set { noise.withLock { $0 = newValue } } }
    public let root: URL
    private let tracks: URL, info: URL
    /// Какие песни сейчас в работе. Если программа упадёт, при следующем запуске они окажутся под подозрением.
    private let work = OSAllocatedUnfairLock(initialState: (busy: [String: Int](), bad: Set<String>(), closing: false))

    public convenience init(root: URL? = nil) {
        let dir = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "djmixxer")
        self.init(root: dir, ht: HTDemucs.available, vocal: HTDemucs.vocalAvailable) {
            await HTDemucs.separate($0, vocal: $1, stop: $2)
        }
    }

    init(root: URL, ht: Bool, vocal: Bool, separate: @escaping HTSeparator) {
        self.root = root
        separateHT = separate
        tracks = self.root.appending(path: "tracks")
        info = self.root.appending(path: "info")
        voices = VoiceShelf(self.root.appending(path: "voices"))
        var caches: [HTCache] = []
        if vocal { caches.append(HTCache(shelf: VoiceShelf(root.appending(path: HTDemucs.vocalFolder), limit: 8 << 30), vocal: true)) }
        if ht { caches.append(HTCache(shelf: VoiceShelf(root.appending(path: HTDemucs.standardFolder), limit: 8 << 30), vocal: false)) }
        htCaches = caches
        for d in [tracks, info] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        // Остались с прошлого раза: на них программа упала. Сутки сами их не берём.
        struct Bad: Codable { var id: String, at: Date }
        let old = (load("bad", as: [Bad].self) ?? []).filter { Date.now.timeIntervalSince($0.at) < 86400 }
        let new = (load("busy", as: [String].self) ?? []).map { Bad(id: $0, at: .now) }
        if !new.isEmpty { save(old + new, "bad"); save([String](), "busy") }
        let bad = Set((old + new).map(\.id))
        work.withLock { $0.bad = bad }
    }

    public func file(for t: Track) -> URL? {
        if case .file(let path) = t.source { return FileManager.default.fileExists(atPath: path) ? URL(filePath: path) : nil }
        return ["mp3", "m4a"].map { tracks.appending(path: "\(t.id).\($0)") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func analysisURL(_ t: Track) -> URL { info.appending(path: "\(t.id).json") }
    private func lyricsURL(_ t: Track) -> URL { info.appending(path: "\(t.id).lyrics.json") }

    public func isReady(_ t: Track) -> Bool {
        file(for: t) != nil && FileManager.default.fileExists(atPath: analysisURL(t).path)
    }

    /// Готовый разбор с припевами, найденными по тексту.
    public func analysis(_ t: Track) -> TrackAnalysis? { { let l = savedLyrics(t), e = ear(t); return raw(t)?.tuned(e, l).shaped(l, parts: e?.parts ?? []) }() }

    /// Всё, что нужно, чтобы примерить песню к той, что играет, вместе со словами. Музыку для этого открывать не надо.
    public func mix(_ t: Track) -> MixTrack? {
        guard let a = analysis(t) else { return nil }
        return Prepared(track: t, file: root, analysis: a, lyrics: savedLyrics(t), ear: ear(t), map: voiceMap(t)).mix
    }

    private func earURL(_ t: Track) -> URL { info.appending(path: "\(t.id).ear.json") }

    /// Второе мнение, если оно уже есть на диске.
    public func ear(_ t: Track) -> Ear? {
        guard let d = try? Data(contentsOf: earURL(t)), let e = try? JSONDecoder().decode(Ear.self, from: d), e.version == Ear.version else { return nil }
        return e
    }

    /// Послушать песню системой и вернуть её мнение. Занимает от нескольких секунд до минуты, поэтому только в фоне.
    public func listen(_ t: Track) async -> Ear? {
        if let e = ear(t) { return e }
        guard !suspicious(t), let mine = raw(t), let file = file(for: t) else { return nil }
        // Если система на этой песне уронит программу, после перезапуска песня будет под подозрением.
        note(t.id, 1)
        defer { note(t.id, -1) }
        let rank = Task.basePriority ?? .utility
        let heard: Ear?
        if EarHelper.program != nil {
            heard = await EarHelper.listen(file, analysis: analysisURL(t), hurry: rank >= .userInitiated)
        } else {
            guard let pcm = try? await Task.detached(priority: rank, operation: { try PCM.decode(file) }).value, !Task.isCancelled else { return nil }
            heard = await Ear.listen(file, pcm, mine)
        }
        guard let e = heard else { return nil }
        try? JSONEncoder().encode(e).write(to: earURL(t), options: .atomic)
        return e
    }

    /// Та же песня, но с уточнённым разбором.
    public func tuned(_ p: Prepared, _ e: Ear) -> Prepared? {
        guard let mine = raw(p.track) else { return nil }
        var q = p
        q.ear = e
        q.analysis = mine.tuned(e, p.lyrics).shaped(p.lyrics, parts: e.parts)
        return q
    }

    private func savedLyrics(_ t: Track) -> Lyrics? {
        guard let d = try? Data(contentsOf: lyricsURL(t)), let l = try? JSONDecoder().decode(Lyrics.self, from: d), !l.lines.isEmpty else { return nil }
        return l
    }

    private func raw(_ t: Track) -> TrackAnalysis? {
        guard let d = try? Data(contentsOf: analysisURL(t)), let a = try? JSONDecoder().decode(TrackAnalysis.self, from: d),
              a.version == TrackAnalysis.version else { return nil }
        return a
    }

    /// Карта голоса с диска, если песню уже разделяли.
    public func voiceMap(_ t: Track) -> VoiceMap? {
        if usesHTDemucs, let file = file(for: t), let map = htMap(Self.key(t, file)) { return map }
        return nativeMap(t)
    }

    private func htMap(_ key: String) -> VoiceMap? {
        for cache in htCaches { if let map = cache.shelf.map(key) { return map } }
        return nil
    }

    private func nativeMap(_ t: Track) -> VoiceMap? {
        guard let d = try? Data(contentsOf: info.appending(path: "\(t.id).voice.json")), let m = try? JSONDecoder().decode(VoiceMap.self, from: d),
              m.version == VoiceMap.version else { return nil }
        return m
    }

    /// Отделить голос от музыки. Песня к этому времени уже загружена и может играть, спешить некуда.
    /// `settled`: вернуться, только когда голос лёг на диск. Нужно для заготовок: после них программу могут сразу закрыть.
    public func split(_ p: Prepared, settled: Bool = false) async -> (VoiceTrack, VoiceMap)? {
        guard !Task.isCancelled else { return nil }
        if usesHTDemucs {
            let key = Self.key(p.track, p.file), rank = Task.basePriority ?? .utility
            let prepare = settled && !loud
            for cache in htCaches {
                // На деке читаем готовые пары. В тишине сперва пробуем улучшить старую запись.
                let saved = await Task.detached(priority: rank) { cache.read(key) }.value
                guard !Task.isCancelled else { return nil }
                if let saved { return saved }
                guard prepare, !loud else { continue }
                let result: (VoiceTrack, VoiceMap)? = await HTDemucs.serial(stop: { self.loud }) { [self] in
                    // За время ожидания эту же песню могла подготовить другая задача.
                    if let saved = cache.read(key) { return saved }
                    guard !loud, !Task.isCancelled, let pcm = await sound(p), !loud, !Task.isCancelled,
                          let v = await separateHT(pcm, cache.vocal, { self.loud }), !loud, !Task.isCancelled else { return nil }
                    let map = Voice.map(v, pcm)
                    guard !loud, !Task.isCancelled else { return nil }
                    cache.save(key, v, map)
                    return (v, map)
                }
                guard !Task.isCancelled else { return nil }
                if let result { return result }
            }
        }
        guard let (v, map) = await separated(p, settled: settled), !Task.isCancelled else { return nil }
        // В кэше остаётся исходная дорожка. Повторное открытие не накапливает коррекцию.
        if !settled, let pcm = await sound(p) {
            await Task.detached(priority: Task.basePriority ?? .utility) { Voice.refine(v, from: pcm) }.value
        }
        return Task.isCancelled ? nil : (v, map)
    }

    /// Пакетное разделение сохраняет голос и карту на полку той же модели.
    func keepHT(_ p: Prepared, _ v: VoiceTrack, _ map: VoiceMap, vocal: Bool = false) {
        htCaches.first { $0.vocal == vocal }?.save(Self.key(p.track, p.file), v, map)
    }

    private func separated(_ p: Prepared, settled: Bool) async -> (VoiceTrack, VoiceMap)? {
        guard Voice.available else { return nil }
        let rank = Task.basePriority ?? .utility
        note(p.track.id, 1)
        defer { note(p.track.id, -1) }
        let key = Self.key(p.track, p.file)
        if let v = larder.voice(key), let m = nativeMap(p.track) { return (await Task.detached(priority: rank) { v.copy() }.value, m) }
        // Этой песне голос уже отделяли, хоть месяц назад: берём с диска.
        if let m = nativeMap(p.track), let v = await Task.detached(priority: rank, operation: { [voices] in voices.load(key) }).value {
            if larder.pcm(key) != nil { await Task.detached(priority: rank) { [larder] in larder.put(key, voice: v.copy()) }.value }
            return (v, m)
        }
        let kept = larder.pcm(key)
        guard let pcm = try? await Task.detached(priority: rank, operation: { try kept ?? PCM.decode(p.file) }).value, !Task.isCancelled,
              let v = await Voice.split(pcm) else { return nil }
        // Свою копию забирает дека, вторая ложится в память и на диск. Дека запись не ждёт.
        let spare = await Task.detached(priority: rank) { v.copy() }.value
        if kept != nil { larder.put(key, voice: spare) }
        let saving = Task.detached(priority: settled ? rank : .utility) { [voices] in voices.save(key, spare) }
        var map = nativeMap(p.track)
        if map == nil {
            map = await Task.detached(priority: rank) { Voice.map(v, pcm) }.value
            try? JSONEncoder().encode(map!).write(to: info.appending(path: "\(p.track.id).voice.json"), options: .atomic)
        }
        if settled { await saving.value }
        return (v, map!)
    }

    /// Песню на диске могли заменить другим файлом, тогда это уже другая песня.
    private static func key(_ t: Track, _ file: URL) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: file.path)
        return "\(t.id)|\(a?[.size] as? Int ?? 0)|\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }

    /// Распаковать скачанную песню заранее, чтобы на деку она встала сразу.
    public func warm(_ t: Track) async {
        guard let file = file(for: t), !suspicious(t) else { return }
        let key = Self.key(t, file)
        guard larder.pcm(key) == nil else { return }
        note(t.id, 1)
        defer { note(t.id, -1) }
        let rank = Task.basePriority ?? .utility
        if let pcm = try? await Task.detached(priority: rank, operation: { try PCM.decode(file) }).value { larder.put(key, pcm) }
    }

    /// Голос этой песни уже отделён и лежит на диске.
    public func voiceReady(_ t: Track) -> Bool {
        guard let file = file(for: t) else { return false }
        let key = Self.key(t, file)
        // Во время музыки годится любой готовый голос. В тишине ждём лучшую доступную версию.
        if let best = htCaches.first, !loud { return best.shelf.map(key) != nil }
        return htMap(key) != nil || (voices.has(key) && nativeMap(t) != nil)
    }

    /// Только для фоновой подготовки целого списка. Очередь воспроизведения
    /// не меняем. Пока нет музыки, вначале уточняем плохо отделённые строки.
    public func voicePrepOrder(_ tracks: [Track]) -> [Track] {
        guard tracks.count > 1, let best = htCaches.first, !loud else { return tracks }
        var first: [Track] = [], rest: [Track] = []
        for t in tracks {
            guard !loud, !Task.isCancelled else { return tracks }
            guard let file = file(for: t) else { rest.append(t); continue }
            let key = Self.key(t, file)
            if best.shelf.map(key) == nil, let lyrics = savedLyrics(t), lyrics.synced,
               let map = htMap(key) ?? nativeMap(t), Self.missingOpening(lyrics, map) {
                first.append(t)
            } else { rest.append(t) }
        }
        return first + rest
    }

    /// Пропущен первый слог или слово, но дальше в этой же строке поют.
    static func missingOpening(_ lyrics: Lyrics, _ map: VoiceMap) -> Bool {
        guard lyrics.synced else { return false }
        let words = map.words, lines = lyrics.lines
        var j = 0
        for i in lines.indices where !lines[i].silent {
            let at = lines[i].time
            while j < words.count && words[j].upperBound <= at + 0.04 { j += 1 }
            guard j < words.count else { break }
            let next = i + 1 < lines.count ? lines[i + 1].time : .infinity
            if words[j].lowerBound >= at + 0.50 && words[j].lowerBound < min(at + 2, next - 0.15) { return true }
        }
        return false
    }

    /// То же с голосом: отделить заранее и держать готовым.
    public func warmVoice(_ t: Track) async {
        guard let file = file(for: t), !suspicious(t), let a = raw(t) else { return }
        let key = Self.key(t, file)
        if let best = htCaches.first, !loud {
            if best.shelf.map(key) == nil { _ = await split(Prepared(track: t, file: file, analysis: a), settled: true) }
            return
        }
        if htMap(key) != nil { return }
        // Песня не лежит в памяти: хватит и того, что голос есть на диске.
        guard larder.voice(key) == nil, larder.pcm(key) != nil || !voiceReady(t) else { return }
        _ = await split(Prepared(track: t, file: file, analysis: a), settled: true)
    }

    public func save(_ a: TrackAnalysis, for t: Track) { try? JSONEncoder().encode(a).write(to: analysisURL(t), options: .atomic) }

    /// Программа закрывается сама, а не падает.
    public func settle() { loud = true; work.withLock { w in w.closing = true; save([String](), "busy") } }

    private func note(_ id: String, _ step: Int) {
        work.withLock { w in
            guard !w.closing else { return }
            let n = (w.busy[id] ?? 0) + step
            w.busy[id] = n > 0 ? n : nil
            save(Array(w.busy.keys), "busy")
        }
    }

    /// Программа падала на этой песне.
    public func suspicious(_ t: Track) -> Bool { work.withLock { $0.bad.contains(t.id) } }

    /// Скачать, разобрать, найти текст. Всё, что уже есть на диске, берётся оттуда.
    /// `force`: песню выбрал человек, поэтому пробуем, даже если раньше на ней падали.
    /// `keep`: песня скорее всего понадобится ещё, держим её в памяти распакованной.
    public func prepare(_ t: Track, account: String?, force: Bool = false, keep: Bool = false) async throws -> (Prepared, PCM) {
        if !force, suspicious(t) { throw DJError("на этой песне программа падала, пропускаю") }
        note(t.id, 1)
        defer { note(t.id, -1) }
        var url = file(for: t)
        if url == nil {
            guard case .yandex(let id, _) = t.source else { throw DJError("Файл пропал: \(t.title)") }
            let temp = try await Yandex.shared.download(id, as: account)
            let kept = tracks.appending(path: "\(t.id).\(temp.pathExtension)")
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.moveItem(at: temp, to: kept)
            url = kept
        }
        let file = url!
        async let words = lyrics(t, account: account)
        // Заготовка на потом не должна отбирать процессор у звука и картинки.
        let rank = Task.basePriority ?? .userInitiated
        let key = Self.key(t, file), kept = larder.pcm(key)
        let pcm = try await Task.detached(priority: rank) { if let kept { kept.copy() } else { try PCM.decode(file) } }.value
        // Без подписки Яндекс отдаёт 30 секунд и не говорит об этом.
        if case .yandex = t.source, t.duration > 45, Double(pcm.frames) / mixRate < t.duration * 0.8 {
            try? FileManager.default.removeItem(at: file)
            throw DJError("Яндекс отдал только отрывок. Проверь подписку на аккаунте")
        }
        var a = raw(t)
        if a == nil {
            a = await Task.detached(priority: rank) { Analyzer.analyze(pcm) }.value
            save(a!, for: t)
            // Разбор брал сотни мегабайт на время. Просим вернуть их системе сразу, а не держать про запас.
            malloc_zone_pressure_relief(nil, 0)
        }
        if keep, kept == nil { await Task.detached(priority: rank) { [larder] in larder.put(key, pcm.copy()) }.value }
        let text = await words?.fitted(to: a!.duration)
        // Разбор старый, а текста нет: досчитываем то, по чему ищутся повторы.
        if a!.beats == nil, text?.hooks.isEmpty != false {
            let old = a!
            a!.beats = await Task.detached(priority: rank) { Analyzer.beats(pcm, old) }.value
            save(a!, for: t)
        }
        let ready = a!
        let heard = ear(t)
        return (Prepared(track: t, file: file, analysis: await Task.detached(priority: rank) { ready.tuned(heard, text).shaped(text, parts: heard?.parts ?? []) }.value, lyrics: text?.marked(), ear: heard, map: voiceMap(t)), pcm)
    }

    private func lyrics(_ t: Track, account: String?) async -> Lyrics? {
        if let d = try? Data(contentsOf: lyricsURL(t)), var l = try? JSONDecoder().decode(Lyrics.self, from: d) {
            // Словарь мог пополниться с тех пор, как текст сохранили.
            l.rude = l.lines.contains { Lyrics.isRude($0.text) }
            if !l.lines.isEmpty { return l }
            // Текста не было. Пару дней не переспрашиваем, потом вдруг появился.
            let made = (try? FileManager.default.attributesOfItem(atPath: lyricsURL(t).path))?[.modificationDate] as? Date
            if let made, Date.now.timeIntervalSince(made) < 2 * 86400 { return nil }
        }
        // При плохом интернете трек важнее текста: ждём не больше шести секунд.
        return await withTaskGroup(of: Lyrics?.self) { g in
            g.addTask { await self.askLyrics(t, account: account) }
            g.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
            defer { g.cancelAll() }
            return await g.next() ?? nil
        }
    }

    private func askLyrics(_ t: Track, account: String?) async -> Lyrics? {
        var found: Lyrics?
        if case .yandex(let id, _) = t.source { found = await Yandex.shared.lyrics(id, as: account) }
        // Текст от другой, более длинной версии не годится: поищем подходящий в другой базе.
        if t.duration > 30 { found = found?.fitted(to: t.duration) }
        if found?.synced != true, let open = await Yandex.shared.openLyrics(t) { if open.synced || (found == nil && !open.lines.isEmpty) { found = open } else if found == nil { save(open, t) } }
        if let found { save(found, t) }
        return found
    }

    private func save(_ l: Lyrics, _ t: Track) { try? JSONEncoder().encode(l).write(to: lyricsURL(t), options: .atomic) }

    /// Где в песне русский мат. Слушаем один раз и храним услышанное, а места считаем каждый раз заново, это мгновенно.
    public func spots(_ t: Track, _ lyrics: Lyrics?, _ pcm: PCM, early: (@Sendable ([Censor.Patch]) async -> Void)? = nil) async -> [Censor.Spot] {
        let map = voiceMap(t), length = Double(pcm.frames) / mixRate, known = listened(t)
        if let known, Censor.enough(known, lyrics) { return Censor.decide(known, lyrics, map, length) }
        let url = wordsURL(t)
        let h = await ears.listen(t.id, half: { h in if let early { await early(Censor.patches(pcm, Censor.decide(h, lyrics, map, length))) } }) { half in
            let h = await Censor.listen(pcm, lyrics, known: known, half: half)
            try? JSONEncoder().encode(h).write(to: url, options: .atomic)
            return h
        }
        // Пока слушали, мог отделиться голос: по его карте места точнее.
        return Censor.decide(h, lyrics, voiceMap(t) ?? map, length)
    }

    private func wordsURL(_ t: Track) -> URL { info.appending(path: "\(t.id).words.json") }
    private func listened(_ t: Track) -> Censor.Listened? { (try? Data(contentsOf: wordsURL(t))).flatMap { try? JSONDecoder().decode(Censor.Listened.self, from: $0) } }

    /// Эту песню уже слушали: места посчитаются сразу.
    public func heard(_ p: Prepared) async -> Bool { listened(p.track).map { Censor.enough($0, p.lyrics) } ?? false }

    /// Мат в этой песне искать больше не нужно: её уже слушали или искать в ней нечего.
    public func wordsReady(_ t: Track) async -> Bool {
        guard let a = raw(t) else { return false }
        let l = savedLyrics(t)?.fitted(to: a.duration).marked()
        return !Censor.worth(t, l) || listened(t).map { Censor.enough($0, l) } ?? false
    }

    /// Найти мат заранее, пока песня нигде не играет.
    public func warmWords(_ t: Track, account: String?) async {
        guard isReady(t), !suspicious(t), await !wordsReady(t), let (p, pcm) = try? await prepare(t, account: account), Censor.worth(t, p.lyrics) else { return }
        note(t.id, 1)
        defer { note(t.id, -1) }
        _ = await spots(t, p.lyrics, pcm)
    }

    /// Первый вырез, только по тексту: он готов сразу, пока песню ещё никто не слушал.
    public func draft(_ p: Prepared) async -> [Censor.Patch] {
        guard p.lyrics?.synced == true, let pcm = await sound(p) else { return [] }
        let map = voiceMap(p.track)
        return await Task.detached(priority: Task.basePriority ?? .userInitiated) { Censor.patches(pcm, Censor.draft(p.lyrics, map, Double(pcm.frames) / mixRate)) }.value
    }

    /// Песня для чтения: из запаса, если она там есть, иначе с диска.
    private func sound(_ p: Prepared) async -> PCM? {
        if let kept = larder.pcm(Self.key(p.track, p.file)) { return kept }
        return try? await Task.detached(priority: Task.basePriority ?? .userInitiated) { try PCM.decode(p.file) }.value
    }

    public func blur(_ p: Prepared, early: (@Sendable ([Censor.Patch]) async -> Void)? = nil) async -> [Censor.Patch] {
        let rank = Task.basePriority ?? .userInitiated
        note(p.track.id, 1)
        defer { note(p.track.id, -1) }
        guard let pcm = await sound(p) else { return [] }
        let s = await spots(p.track, p.lyrics, pcm, early: early)
        return await Task.detached(priority: rank) { Censor.patches(pcm, s) }.value
    }

    /// После обновления программы старые разборы не подходят. Пересчитываем их заранее, а не когда трек уже нужен.
    public func refresh() async -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: tracks, includingPropertiesForKeys: nil)) ?? []
        var done = 0
        for f in files where !Task.isCancelled {
            let at = info.appending(path: "\(f.deletingPathExtension().lastPathComponent).json")
            guard let d = try? Data(contentsOf: at) else { continue }
            if let a = try? JSONDecoder().decode(TrackAnalysis.self, from: d), a.version == TrackAnalysis.version { continue }
            guard let pcm = try? PCM.decode(f) else { continue }
            if (try? JSONEncoder().encode(Analyzer.analyze(pcm)).write(to: at, options: .atomic)) != nil { done += 1 }
        }
        return done
    }

    // MARK: Мелочи, которые помним между запусками

    public func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
        (try? Data(contentsOf: root.appending(path: "\(name).json"))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    public func save<T: Encodable>(_ value: T, _ name: String) {
        try? JSONEncoder().encode(value).write(to: root.appending(path: "\(name).json"), options: .atomic)
    }

    public var cacheSize: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: tracks, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }
}

/// Песню слушаем один раз, даже если она понадобилась сразу в двух местах: второй ждёт первого, а не начинает заново.
/// Начатое доводится до конца, даже если спросивший передумал: очередь меняется часто, и бросать полпути жалко.
actor Listening {
    typealias Half = @Sendable (Censor.Listened) async -> Void
    private var tasks: [String: Task<Censor.Listened, Never>] = [:], halves: [String: Censor.Listened] = [:], waiting: [String: [Half]] = [:]

    func listen(_ id: String, half: @escaping Half, _ work: @escaping @Sendable (@escaping Half) async -> Censor.Listened) async -> Censor.Listened {
        if let task = tasks[id] {
            if let h = halves[id] { await half(h) } else { waiting[id, default: []].append(half) }
            return await task.value
        }
        waiting[id] = [half]
        let task = Task(priority: Task.basePriority) { await work { await self.tell(id, $0) } }
        tasks[id] = task
        let h = await task.value
        tasks[id] = nil; halves[id] = nil; waiting[id] = nil
        return h
    }

    private func tell(_ id: String, _ h: Censor.Listened) async {
        halves[id] = h
        for f in waiting.removeValue(forKey: id) ?? [] { await f(h) }
    }
}
