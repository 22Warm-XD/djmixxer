import Accelerate
import AVFoundation
import Speech
import os

/// Прячет русский мат: находит точное место слова и портит на нём только голос. Бас, ритм и остальная песня не меняются.
public enum Censor {
    // MARK: Слова

    /// Одно грубое русское слово. Обычные слова вроде «употреблять», «себе», «хлеб», «кошмар», «сразу» сюда не попадают.
    public static func rude(_ word: String) -> Bool {
        let w = plain(word)
        if let known = memory.withLock({ $0[w] }) { return known }
        let yes = judge(w)
        // Слова в песнях повторяются, второй раз правила не гоняем.
        memory.withLock { if $0.count > 20_000 { $0.removeAll(keepingCapacity: true) }; $0[w] = yes }
        return yes
    }
    private static let memory = OSAllocatedUnfairLock(initialState: [String: Bool]())

    private static func judge(_ w: String) -> Bool {
        guard w.contains("-") else { return bad(w) }
        let parts = w.split(separator: "-").map(String.init)
        // «За-е-бал», «пи-здец», «ху-й»: слово тянут или заикаются.
        return parts.contains(where: bad) || parts.count > 1 && parts.dropLast().allSatisfy { $0.count < 4 } && bad(parts.joined())
    }

    /// Русские буквы, вместо которых в текстах иногда ставят похожие латинские.
    private static let twins: [Character: Character] = ["a": "а", "c": "с", "e": "е", "o": "о", "p": "р", "x": "х", "y": "у", "k": "к", "m": "м", "t": "т", "h": "н", "b": "в", "ё": "е", "0": "о", "3": "з", "6": "б"]
    /// Знаки, которыми закрывают буквы: «х*й», «п#здец», «бл@ть».
    private static let masks: Set<Character> = ["*", "#", "@", "$", "•"]

    /// Маленькие буквы без знаков ударения.
    private static func plain(_ word: String) -> String {
        let w = word.lowercased()
        guard w.unicodeScalars.contains(where: { $0 == "\u{301}" || $0 == "\u{300}" }) else { return w }
        return String(String.UnicodeScalarView(w.unicodeScalars.filter { $0 != "\u{301}" && $0 != "\u{300}" }))
    }
    private static func russian(_ c: Character) -> Bool { ("а"..."я").contains(c) || c == "ё" }

    /// Без этих кусочков грубых слов не бывает. Проверка быстрая и отсеивает почти все обычные слова до медленных правил.
    private static let seeds: [[UInt16]] = ["еб", "иб", "ху", "бл", "мля", "пизд", "пизж", "пезд", "песд", "пзд", "муд", "мудо", "зал", "ндон", "пид", "пох", "нах", "сук", "суч", "сцу", "епт", "шлю", "шал", "тут", "потаск", "дроч", "жоп", "дерьм", "сис", "тить", "педе", "педр", "педи", "маст", "шмар", "курв", "лярв", "манд", "елд", "сперм", "говн", "гавн", "гомик", "чмо", "чмы", "ублю", "ниг", "трах", "сра", "сри", "сре", "сру", "сс", "хер", "отсос", "сос", "порн", "давалк", "минет", "кунил"].map { Array($0.utf16) }
    private static func maybe(_ w: String) -> Bool {
        let u = Array(w.utf16)
        return seeds.contains { s in u.count >= s.count && (0...(u.count - s.count)).contains { i in s.indices.allSatisfy { u[i + $0] == s[$0] } } }
    }

    private static func bad(_ word: String) -> Bool {
        guard word.contains(where: russian) else { return false }
        if word.contains(where: masks.contains) { return word.count > 2 }
        let w = String(word.filter { $0.isLetter || $0.isNumber }.map { twins[$0] ?? $0 })
        if maybe(w), root(w) { return true }
        // «Сукаааа», «бляяя», «хууууй», «йобаный»: то же слово, только растянутое или записанное на слух.
        guard w != "блеет" else { return false }
        let short = squeeze(w).replacing("йо", with: "е")
        return short != w && maybe(short) && root(short)
    }

    /// Убирает растянутые гласные и тройные согласные.
    private static func squeeze(_ w: String) -> String {
        var out: [Character] = []
        for c in w {
            if let l = out.last, l == c, "аеиоуыэюя".contains(c) || out.count > 1 && out[out.count - 2] == c { continue }
            out.append(c)
        }
        return String(out)
    }

    private static func root(_ w: String) -> Bool {
        // Мат
        if w.contains(/пизд|пизж|пезд[аыуе]|песд[аыуе]|пзд|мудак|мудач|мудил|мудоз|мудень|мудох|залуп|г[ао]ндон|(^|[^ис])пид[оа]р|(^|[^с])пидр/)
            || w.contains(/^(вы|про|раз|рас|от|по|за|на|из|под|при|недо)?бля(т|д|ц|ха$|$)|^(бл|блеать|блэт|блэд|блет|блэа|мля|млять)$/)
            || w.contains(/^(по|на|ни|о|а|до|да|за|от|при|об|вы|рас|раз|не|ис|из|с|одно|пере|под|недо)*ху(й|я|е|ю|и)|^ху(ли|ле|ль)$|^(нах|пох)$/)
            || w.contains(/^(за|вы|на|по|у|про|до|д[оа]лб[оа]|раз|рас|пере|при|об|о|от|под|не|из|объ|отъ|съ|подъ|разъ|въ|взъ|изъ|сь|оть|обь|подь|разь|вь|взь|изь|недо|осто|мозго|зло|ското|косо|худо)*еб(а|у|л|и|е|н|ы|о|с|т|ш|к|$)/)
            || w.contains(/^(за|вы|на|у|про|до|раз|пере|при|отъ|съ|разъ)?иба(л|ть|ну|на)/)
            || w.contains(/^епт(а|ы|ь)?$|^ептв/)
            || w.contains(/^(с?сук(а|и|у|е|ой|ою|ам|ами|ах|)|сцук(а|и|у|е)|сукин(а|ы|у|о|ого|ому|ой|ых|)|сучар.*|с?суч(к(а|и|у|е|ой|ам|ами|ах|ин.*)|ь(я|е|и|ю|его|ей|их|им)|ен(ок|ыш.*)|ий|ек)|ссуч(ить|ил).*)$/) { return true }
        // Другие грубые слова, которым не место на школьном вечере
        return w.contains(/шлюх|шлюш|шалав|проститут|простетут|потаскух|дроч|жоп|дерьм|сиськ|сисек|титьк|педераст|педрил|мастурб|давалк|порнух|порнуш|кунилин/)
            || w.contains(/^(шмар|курв|лярв|манд|елд|сперм)(а|ы|у|е|ой|ам|ами|ах)$|^мандавош|^елдак/)
            || w.contains(/^(за|об|при)?г[оа]вн/)
            || w.contains(/^порно|^минет(а|у|ом|ы|чи.*)$/)
            || w.contains(/^(педик|гомик)(а|у|ом|и|ов|ам|ами)?$|^чмо(ш.*|$)|^чмыр|^ублюд|^нигг(а|ы|у|е|ер)|^ниг(а|у|ы|еры|еров)$/)
            || w.contains(/^(за|по|от|вы|на|пере|рас|от)?трах(а(л|т|ю|е|й)|ну|н[ие])/)
            || w.contains(/^(на|за|об|обо|по|про|вы|до|у|о)?(сра(ть|л|н($|ы|о|ь|е)|ч|т$|ка$)|сс(ать|ал|ан|ышь|ыт$|ут$|у$|ык))|^(на|за|обо|про|вы|до|у)?(ср(и|ите|ет|ешь|ут))$/)
            || w.contains(/^(на|по|ни|не|о|до|а|за|от)?хер(а|у|ом|ы|)$|^(на|по|ни|не|о|до|а|за|от)?хер(н|ов|ач|ея|ет|ел|ен|ил|ит(ь|е|)$)/)
            || w.contains(/^отсос|^(по)?сос(ать|ет|ешь|ут|ал|ала|али|у|и|ите)$/)
    }

    static func words(_ s: String) -> [String] {
        let all = Array(s)
        // Строчка из одних звёздочек это не слово, а черта между куплетами.
        // А слово «***» внутри строки у Яндекса обычно про наркотики, это не мат.
        guard all.contains(where: \.isLetter) else { return [] }
        return all.indices.split { i in
            let c = all[i]
            if c.isLetter || c.isNumber || c == "*" || c == "-" { return false }
            return !(masks.contains(c) && i > 0 && i + 1 < all.count && all[i - 1].isLetter && (all[i + 1].isLetter || masks.contains(all[i + 1])))
        }.map { String(all[$0.first!...$0.last!]) }
    }
    public static func rudeLine(_ s: String) -> Bool { words(s).contains(where: rude) }
    /// Стоит ли искать мат: он есть в тексте, Яндекс ставит метку на русскую песню, или текста нет и проверить можно только на слух.
    public static func worth(_ t: Track, _ l: Lyrics?) -> Bool {
        guard let l, !l.lines.isEmpty else { return t.explicit || maybeRussian(t) }
        if l.lines.contains(where: { rudeLine($0.text) }) { return true }
        guard t.explicit else { return false }
        let all = l.lines.map(\.text).joined().lowercased()
        return all.count(where: russian) * 3 > all.count(where: \.isLetter)
    }
    /// Текста нет. Русскую песню узнаём по жанру Яндекса или по названию, про свои файлы без букв кириллицы не знаем ничего и не трогаем.
    static func maybeRussian(_ t: Track) -> Bool {
        t.genre?.hasPrefix("rus") == true || t.genre == "local-indie" || (t.title + t.artist).lowercased().contains(where: russian)
    }

    // MARK: Слух

    /// Можно не спешить: песня ещё не играет.
    static var calm: Bool { (Task.basePriority ?? .userInitiated) <= .utility }

    struct Heard: Codable, Sendable {
        var text: String, start: Double, end: Double
        /// После паузы распознавание часто ставит начало слова слишком рано, иногда на секунды, а конец верно. Лишнее отрезаем.
        var tidy: Heard { Heard(text: text, start: max(start, end - 0.25 - 0.45 * Double(syllables(text))), end: end) }
        /// Можно ли по этому слову мерить время соседних.
        var firm: Bool { end - start > 0.02 }
    }

    /// Всё, что удалось расслышать в песне. Слушать долго, а решать по услышанному быстро, поэтому хранится именно это:
    /// обновился словарь или появилась карта голоса, и места пересчитываются без нового прослушивания.
    public struct Listened: Codable, Sendable {
        static let version = 1
        var version = Listened.version
        /// Песня целиком и она же кусками по десять секунд: распознавание в них ошибается по-разному.
        var whole: [Heard] = [], pieces: [Heard] = []
        /// Песня без времени строк, прослушанная ещё раз с уже закрытым матом: пока громкие слова молчат, слышны пропущенные.
        var after: [Heard] = []
        /// Строчки с матом, прослушанные отдельно. Ключ: время строчки в сотых долях секунды.
        var lines: [Int: [Heard]] = [:]
        var all: [[Heard]] { [whole, pieces].map { $0.map(\.tidy) } }
    }
    static func key(_ l: LyricLine) -> Int { Int((min(1e6, max(0, l.time)) * 100).rounded()) }

    /// Распознаёт русскую речь прямо на Маке. Подсказки помогают расслышать слова из текста песни.
    static func hear(_ audio: AVAudioPCMBuffer, from: Double, hints: [String]) async throws -> [Heard] {
        let t = DictationTranscriber(locale: Locale(identifier: "ru_RU"), contentHints: [], transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw DJError("Нет русского распознавания речи") }
        guard let conv = AVAudioConverter(from: audio.format, to: format),
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(audio.frameLength) * format.sampleRate / audio.format.sampleRate) + 4096) else { return [] }
        pour(audio, into: buf, conv)
        let analyzer = SpeechAnalyzer(modules: [t], options: .init(priority: calm ? .utility : .userInitiated, modelRetention: .lingering))
        if !hints.isEmpty {
            let c = AnalysisContext()
            c.contextualStrings[.general] = hints
            try await analyzer.setContext(c)
        }
        let collect = Task {
            var out: [Heard] = []
            for try await r in t.results {
                for run in r.text.runs {
                    guard let at = run.audioTimeRange else { continue }
                    for w in words(String(r.text[run.range].characters)) { out.append(.init(text: w, start: from + at.start.seconds, end: from + at.end.seconds)) }
                }
            }
            return out
        }
        let (stream, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        feed.yield(AnalyzerInput(buffer: buf)); feed.finish()
        if let last = try await analyzer.analyzeSequence(stream) { try await analyzer.finalizeAndFinish(through: last) } else { await analyzer.cancelAndFinishNow() }
        return try await collect.value
    }

    /// Песня для распознавания: середина стерео без баса и верхов, 16 кГц. Готовится один раз, куски потом просто вырезаются.
    struct Ears: @unchecked Sendable {
        static let rate = 16_000.0
        private let voice: AVAudioPCMBuffer
        var length: Double { Double(voice.frameLength) / Self.rate }

        init?(_ pcm: PCM) {
            guard let s = pcm.samples, pcm.frames > 1000, let from = AVAudioFormat(standardFormatWithSampleRate: mixRate, channels: 1), let to = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1),
                  let raw = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(pcm.frames)), let conv = AVAudioConverter(from: from, to: to),
                  let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(Double(pcm.frames) * Self.rate / mixRate) + 4096),
                  let filter = vDSP_biquad_CreateSetup(Censor.pass(160, high: true) + Censor.pass(6000, high: false), 2) else { return nil }
            defer { vDSP_biquad_DestroySetup(filter) }
            let n = vDSP_Length(pcm.frames), x = raw.floatChannelData![0]
            raw.frameLength = AVAudioFrameCount(pcm.frames)
            var half: Float = 0.5, memory = [Float](repeating: 0, count: 6)
            vDSP_vasm(s, 1, s + pcm.frames, 1, &half, x, 1, n)
            vDSP_biquad(filter, &memory, x, 1, x, 1, n)
            Censor.pour(raw, into: out, conv)
            voice = out
        }

        /// Кусок песни, выровненный по громкости.
        func clip(_ from: Double, _ to: Double) -> AVAudioPCMBuffer? {
            let a = max(0, Int(from * Self.rate)), b = min(Int(voice.frameLength), Int(to * Self.rate))
            guard b - a > 400, let buf = AVAudioPCMBuffer(pcmFormat: voice.format, frameCapacity: AVAudioFrameCount(b - a)) else { return nil }
            buf.frameLength = AVAudioFrameCount(b - a)
            let x = voice.floatChannelData![0] + a, n = vDSP_Length(b - a)
            var top: Float = 0
            vDSP_maxmgv(x, 1, &top, n)
            var gain = 0.8 / max(0.05, top)
            vDSP_vsmul(x, 1, &gain, buf.floatChannelData![0], 1, n)
            return buf
        }
    }

    private static func pour(_ from: AVAudioPCMBuffer, into to: AVAudioPCMBuffer, _ conv: AVAudioConverter) {
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let source = from
        conv.convert(to: to, error: nil) { _, state in
            if given { state.pointee = .endOfStream; return nil }
            given = true; state.pointee = .haveData; return source
        }
    }

    /// Что слышно в песне целиком, для проверок.
    static func ear(_ pcm: PCM) async -> [Heard] {
        guard let ears = Ears(pcm), let v = ears.clip(0, ears.length) else { return [] }
        return (try? await hear(v, from: 0, hints: [])) ?? []
    }

    // MARK: Поиск места

    public struct Spot: Codable, Sendable { public var start: Double, end: Double, sure: Bool }

    /// Где именно в песне звучит мат. Текст говорит, какое слово, слух говорит, когда.
    /// `early` получает найденное, не дожидаясь конца прослушивания: дальше места только уточняются.
    public static func find(_ pcm: PCM, _ lyrics: Lyrics?, map: VoiceMap? = nil, early: (@Sendable ([Patch]) async -> Void)? = nil) async -> [Spot] {
        let length = Double(pcm.frames) / mixRate
        let heard = await listen(pcm, lyrics) { h in if let early { await early(patches(pcm, decide(h, lyrics, map, length))) } }
        return decide(heard, lyrics, map, length)
    }

    /// Всё ли уже прослушано для этого текста. Со временем в текст могли попасть новые строчки с матом.
    static func enough(_ h: Listened, _ l: Lyrics?) -> Bool {
        h.version == Listened.version && (l?.synced == true ? l!.lines.allSatisfy { !rudeLine($0.text) || h.lines[key($0)] != nil } : true)
    }

    /// Слушает песню. Распознавание идёт на нейроядре: четыре куска сразу на M5 вдвое с лишним быстрее, чем по одному, а шесть уже не быстрее четырёх.
    static func listen(_ pcm: PCM, _ lyrics: Lyrics?, known: Listened? = nil, half: (@Sendable (Listened) async -> Void)? = nil) async -> Listened {
        guard let ears = Ears(pcm) else { return Listened() }
        let length = ears.length, wide = calm ? 2 : 4
        var out = known?.version == Listened.version ? known! : Listened()
        if known == nil || out.whole.isEmpty && out.pieces.isEmpty {
            let step = 8.5, size = 10.0, seam = (size - step) / 2
            let starts = Array(stride(from: 0, to: max(0.1, length - (size - step)), by: step))
            out.pieces = await crowd(starts, wide) { a in
                guard let clip = ears.clip(a, a + size), let r = try? await hear(clip, from: a, hints: []) else { return [] }
                // Слово на стыке берём из того куска, где оно дальше от края.
                return r.filter { let m = ($0.start + $0.end) / 2; return (a == 0 || m >= a + seam) && (a + size >= length || m < a + size - seam) }
            }.flatMap(\.1).sorted { $0.start < $1.start }
            await half?(out)
            if !Task.isCancelled, let all = ears.clip(0, length) { out.whole = ((try? await hear(all, from: 0, hints: [])) ?? []).sorted { $0.start < $1.start } }
        }
        guard let lyrics, lyrics.synced else {
            guard !Task.isCancelled, out.after.isEmpty else { return out }
            let quiet = pcm.copy()
            put(patches(pcm, decide(out, lyrics, nil, length)), into: quiet, blurred: true)
            if let ears = Ears(quiet), let all = ears.clip(0, length) { out.after = (try? await hear(all, from: 0, hints: [])) ?? [] }
            return out
        }
        let lines = lyrics.lines, have = out.lines
        let jobs = lines.indices.filter { have[key(lines[$0])] == nil && rudeLine(lines[$0].text) }
        for (i, r) in await crowd(jobs, wide, { i in
            let from = lines[i].time, to = min(length, i + 1 < lines.count ? lines[i + 1].time : from + 6)
            guard to - from > 0.3, let clip = ears.clip(max(0, from - 0.5), min(length, to + 0.5)) else { return [] }
            return ((try? await hear(clip, from: max(0, from - 0.5), hints: words(lines[i].text) + [lines[i].text])) ?? []).sorted { $0.start < $1.start }
        }) { out.lines[key(lines[i])] = r }
        return out
    }

    /// Делает дела по нескольку сразу.
    private static func crowd<T: Sendable>(_ jobs: [T], _ wide: Int, _ work: @escaping @Sendable (T) async -> [Heard]) async -> [(T, [Heard])] {
        await withTaskGroup(of: (T, [Heard]).self) { g in
            var rest = jobs[...], out: [(T, [Heard])] = []
            func add() { if !Task.isCancelled, let j = rest.popFirst() { g.addTask(priority: Task.basePriority) { (j, await work(j)) } } }
            for _ in 0..<wide { add() }
            for await r in g { out.append(r); add() }
            return out
        }
    }

    /// Места только по тексту, пока песню ещё никто не слушал. Считается мгновенно.
    public static func draft(_ lyrics: Lyrics?, _ map: VoiceMap?, _ length: Double) -> [Spot] { decide(Listened(), lyrics, map, length) }

    /// Решает по услышанному и по тексту, где вырезать.
    static func decide(_ h: Listened, _ lyrics: Lyrics?, _ map: VoiceMap?, _ length: Double) -> [Spot] {
        var out = (h.all.joined() + h.after.map(\.tidy)).filter { rude($0.text) }.map(cut)
        guard let lyrics else { return merge(out, length) }
        // Сколько длится слог в этой песне.
        let paces = h.all.joined().filter { $0.end - $0.start > 0.08 }.map { ($0.end - $0.start) / Double(syllables($0.text)) }.sorted()
        let pace = paces.isEmpty ? 0.2 : min(0.4, max(0.11, paces[paces.count / 2])), lines = lyrics.lines
        guard lyrics.synced else { return merge(out + loose(lines.map(\.text), h, pace), length) }
        let sung = map?.words ?? []
        for i in lines.indices where rudeLine(lines[i].text) {
            let from = lines[i].time, to = min(length, i + 1 < lines.count ? lines[i + 1].time : from + 6)
            guard to - from > 0.3 else { continue }
            let own = words(lines[i].text)
            let tries = h.all + [(h.lines[key(lines[i])] ?? []).map(\.tidy)]
            let best = tries.map { match(own, $0.filter { $0.firm && $0.end > from - 0.2 && $0.start < to + 0.2 }) }.reduce([:]) { weight($1, own) >= weight($0, own) ? $1 : $0 }
            // Вырез уехал из строчки, значит, опорное слово услышано неверно: считаем только по тексту.
            for (a, b) in zip(place(own, best, from: from, to: to, pace: pace, sung: sung), place(own, [:], from: from, to: to, pace: pace, sung: sung)) {
                let middle = (a.start + a.end) / 2
                out.append(middle > from - 0.5 && middle < to + 0.3 ? a : b)
            }
        }
        return merge(out, length)
    }

    private static func cut(_ h: Heard) -> Spot { Spot(start: h.start - 0.06, end: max(h.end, h.start + 0.2) + 0.06, sure: true) }

    /// Текст есть, а времени строк нет. Кладём весь текст на услышанное и вырезаем мат, только если рядом с двух сторон есть надёжные слова.
    static func loose(_ lines: [String], _ h: Listened, _ pace: Double) -> [Spot] {
        let own = lines.flatMap(words)
        guard own.contains(where: rude) else { return [] }
        return h.all.flatMap { heard -> [Spot] in
            let m = match(own, heard)
            return own.indices.filter { rude(own[$0]) && m[$0] == nil }.flatMap { i -> [Spot] in
                guard let l = (max(0, i - 6)..<i).last(where: { m[$0] != nil }), let r = (i + 1..<min(own.count, i + 7)).first(where: { m[$0] != nil }) else { return [] }
                let need = Double(own[(l + 1)..<r].reduce(0) { $0 + syllables($1) }) * pace, gap = m[r]!.start - m[l]!.end
                guard gap > need * 0.4, gap < need * 2 + 0.6 else { return [] }
                return place(Array(own[l...r]), [0: m[l]!, r - l: m[r]!], from: m[l]!.start, to: m[r]!.end, pace: pace, only: i - l)
            }
        }
    }

    static func put(_ patches: [Patch], into pcm: PCM, blurred: Bool) {
        guard let s = pcm.samples else { return }
        for p in patches { let x = blurred ? p.blurred : p.clean; for i in 0..<p.frames { s[p.start + i] = x[i]; s[pcm.frames + p.start + i] = x[p.frames + i] } }
    }

    static func syllables(_ w: String) -> Int { max(1, w.lowercased().filter { "аеёиоуыэюяaeiouy".contains($0) }.count) }
    private static func weight(_ m: [Int: Heard], _ own: [String]) -> Int { m.keys.reduce(0) { $0 + own[$1].count + (rude(own[$1]) ? 8 : 0) } }

    static func alike(_ a: String, _ b: String) -> Double {
        alike(letters(a), letters(b))
    }
    private static func letters(_ w: String) -> [UInt16] { w.lowercased().utf16.map { $0 == 0x451 ? 0x435 : $0 } }
    private static func alike(_ x: [UInt16], _ y: [UInt16]) -> Double {
        // Слова слишком разной длины похожими не выйдут, считать незачем.
        if x.isEmpty || y.isEmpty || min(x.count, y.count) * 5 < max(x.count, y.count) * 2 { return 0 }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diag = row[0]; row[0] = i
            for j in 1...y.count { let up = row[j]; row[j] = min(up + 1, row[j - 1] + 1, diag + (x[i - 1] == y[j - 1] ? 0 : 1)); diag = up }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count))
    }

    /// Сопоставляет слова строки с услышанными, сохраняя порядок.
    static func match(_ own: [String], _ heard: [Heard]) -> [Int: Heard] {
        let n = own.count, m = heard.count
        guard n > 0, m > 0 else { return [:] }
        let mine = own.map(letters), theirs = heard.map { letters($0.text) }
        var best = [[Double]](repeating: .init(repeating: 0, count: m + 1), count: n + 1), take = [[Bool]](repeating: .init(repeating: false, count: m + 1), count: n + 1)
        for i in 1...n { for j in 1...m {
            best[i][j] = max(best[i - 1][j], best[i][j - 1])
            let s = alike(mine[i - 1], theirs[j - 1])
            // Короткие «не», «я», «меня» легко спутать: они годятся, только если совпали точно.
            if s >= (min(mine[i - 1].count, theirs[j - 1].count) < 4 ? 1 : 0.6), best[i - 1][j - 1] + s * Double(own[i - 1].count) > best[i][j] { best[i][j] = best[i - 1][j - 1] + s * Double(own[i - 1].count); take[i][j] = true }
        } }
        var out: [Int: Heard] = [:], i = n, j = m
        while i > 0, j > 0 {
            if take[i][j] { out[i - 1] = heard[j - 1]; i -= 1; j -= 1 } else if best[i - 1][j] >= best[i][j - 1] { i -= 1 } else { j -= 1 }
        }
        return out
    }

    /// Мат услышан сам или стоит между двумя услышанными словами: место делим по слогам.
    /// `sung` = где голос звучит на самом деле: паузы между словами в счёт слогов не идут.
    static func place(_ own: [String], _ m: [Int: Heard], from: Double, to: Double, pace: Double, sung: [ClosedRange<Double>] = [], only: Int? = nil) -> [Spot] {
        (only.map { [$0] } ?? own.indices.filter { rude(own[$0]) }).map { i in
            if let h = m[i] { return cut(h) }
            let left = m.keys.filter { $0 < i }.max(), right = m.keys.filter { $0 > i }.min()
            let first = left.map { $0 + 1 } ?? 0, last = right.map { $0 - 1 } ?? own.count - 1
            let total = Double(own[first...last].reduce(0) { $0 + syllables($1) })
            var a = left.map { m[$0]!.end } ?? from, b = right.map { m[$0]!.start } ?? to
            let clock = Sung(sung, a, b)
            // С одного края опоры нет: считаем по обычной скорости слогов, а не растягиваем на всю паузу.
            if right == nil { b = clock.after(a, total * pace * 1.35 + 0.15) } else if left == nil { a = clock.before(b, total * pace * 1.35 + 0.15) }
            if b - a < total * 0.07 { b = a + total * pace }
            let before = Double(own[first..<i].reduce(0) { $0 + syllables($1) }), mine = Double(syllables(own[i])), tight = Sung(sung, a, b)
            // Чем дальше от услышанного слова, тем меньше уверенности и тем шире вырез.
            let far = min(left == nil ? .infinity : before, right == nil ? .infinity : total - before - mine)
            let pad = far.isInfinite ? 0.22 + 0.02 * min(before, 8) : 0.15 + 0.025 * min(far, 8)
            return Spot(start: tight.at(before / max(1, total)) - pad, end: tight.at((before + mine) / max(1, total)) + pad, sure: left == i - 1 || right == i + 1)
        }
    }

    /// Часы, которые идут, только пока поют.
    struct Sung {
        let from: Double, to: Double, parts: [ClosedRange<Double>]
        init(_ sung: [ClosedRange<Double>], _ a: Double, _ b: Double) {
            from = a; to = b
            // Слова бывают расслышаны внахлёст, тогда конец раньше начала: резать нечего.
            let cut = b <= a ? [] : sung.filter { $0.upperBound > a + 0.02 && $0.lowerBound < b - 0.02 }.map { max(a, $0.lowerBound)...min(b, $0.upperBound) }
            // Голос почти не нашёлся: карте не верим, время идёт ровно.
            parts = b > a && cut.reduce(0) { $0 + $1.upperBound - $1.lowerBound } > (b - a) * 0.2 ? cut : a <= b ? [a...b] : [b...b]
        }
        var length: Double { parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        /// Момент, к которому спета такая доля.
        func at(_ share: Double) -> Double {
            var left = share * length
            for p in parts { let n = p.upperBound - p.lowerBound; if left <= n { return p.lowerBound + left }; left -= n }
            return parts.last?.upperBound ?? to
        }
        func after(_ t: Double, _ need: Double) -> Double { length <= need ? to : at(need / length) }
        func before(_ t: Double, _ need: Double) -> Double { length <= need ? from : at(1 - need / length) }
    }

    static func merge(_ s: [Spot], _ length: Double, limit: Double = 1.6) -> [Spot] {
        var out: [Spot] = []
        for x in s.sorted(by: { $0.start < $1.start }) {
            let x = Spot(start: max(0, x.start), end: min(length, x.end, x.start + limit), sure: x.sure)
            guard x.end - x.start > 0.05 else { continue }
            if let l = out.last, x.start < l.end + 0.03 { out[out.count - 1].end = max(l.end, x.end); out[out.count - 1].sure = l.sure || x.sure } else { out.append(x) }
        }
        return out
    }

    // MARK: Звук

    /// Кусочек песни в двух видах: как был и с вырезанным голосом. Левый канал, потом правый.
    public struct Patch: Sendable { public var start: Int, frames: Int, clean: [Float], blurred: [Float] }

    public static func patches(_ pcm: PCM, _ spots: [Spot], fill: Float = 0.35) -> [Patch] {
        guard let s = pcm.samples else { return [] }
        let pad = Int(0.12 * mixRate), fade = Int(0.018 * mixRate)
        return spots.compactMap { spot in
            let a = max(0, Int(spot.start * mixRate) - pad), b = min(pcm.frames, Int(spot.end * mixRate) + pad), n = b - a
            guard n > pad * 2 + fade * 2 else { return nil }
            let l = Array(UnsafeBufferPointer(start: s + a, count: n)), r = Array(UnsafeBufferPointer(start: s + pcm.frames + a, count: n))
            let mid = zip(l, r).map { ($0 + $1) * 0.5 }, side = zip(l, r).map { ($0 - $1) * 0.5 }
            let voice = band(mid, 130, 9000), wide = band(side, 180, 9000)
            // Голос на этом слове вырезается, бас, бочка и верха остаются. Чтобы не было дыры и остатков слова,
            // на его место тихо кладётся то же самое, но задом наперёд и глухо.
            let core = pad..<(n - pad)
            var back = [Float](repeating: 0, count: n)
            if fill > 0 { for i in core { back[i] = voice[core.lowerBound + core.upperBound - 1 - i] }; back = low(back, 900) }
            var out = [Float](repeating: 0, count: n * 2)
            for i in 0..<n {
                let e = min(i - core.lowerBound, core.upperBound - 1 - i)
                let w = e <= 0 ? 0 : e >= fade ? 1 : 0.5 - 0.5 * cos(Float.pi * Float(e) / Float(fade))
                let m = mid[i] - voice[i] * w + back[i] * w * fill, d = side[i] - wide[i] * w
                out[i] = w == 0 ? l[i] : m + d; out[n + i] = w == 0 ? r[i] : m - d
            }
            return Patch(start: a, frames: n, clean: l + r, blurred: out)
        }
    }

    private static func pass(_ f: Double, high: Bool) -> [Double] {
        let w = 2 * Double.pi * f / mixRate, al = sin(w) / 1.4142, c = cos(w), a0 = 1 + al, k = high ? (1 + c) / 2 : (1 - c) / 2
        return [k / a0, (high ? -2 : 2) * k / a0, k / a0, -2 * c / a0, (1 - al) / a0]
    }
    /// Фильтр вперёд и назад: без сдвига по времени, поэтому полосу можно вычесть начисто.
    private static func both(_ x: [Float], _ c: (Double, Double, Double, Double, Double)) -> [Float] {
        func run(_ x: [Float]) -> [Float] {
            var y = x, a = 0.0, b = 0.0
            for i in x.indices { let v = Double(x[i]), o = c.0 * v + a; a = c.1 * v - c.3 * o + b; b = c.2 * v - c.4 * o; y[i] = Float(o) }
            return y
        }
        return Array(run(Array(run(x).reversed())).reversed())
    }
    private static func low(_ x: [Float], _ f: Double) -> [Float] {
        let w = 2 * Double.pi * f / mixRate, al = sin(w) / 1.4142, c = cos(w), a0 = 1 + al
        return both(x, ((1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - al) / a0))
    }
    private static func high(_ x: [Float], _ f: Double) -> [Float] {
        let w = 2 * Double.pi * f / mixRate, al = sin(w) / 1.4142, c = cos(w), a0 = 1 + al
        return both(x, ((1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, -2 * c / a0, (1 - al) / a0))
    }
    private static func band(_ x: [Float], _ a: Double, _ b: Double) -> [Float] { low(high(x, a), b) }
}
