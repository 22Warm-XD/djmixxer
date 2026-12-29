import Foundation
import MixCore

public enum MixStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case voice, over, loop, drop, words, smooth, bridge, echo, brake
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .voice: "Голос на бит"
        case .over: "Старый голос на новый бит"
        case .loop: "Слово по кругу"
        case .drop: "Влёт в припев"
        case .words: "Бас и слова"
        case .smooth: "Плавно"
        case .bridge: "Через барабаны"
        case .echo: "Эхо"
        case .brake: "Стоп пластинки"
        }
    }
    public var hint: String {
        switch self {
        case .voice: "Бит старого трека играет дальше, а поёт уже новый. Потом вступает и его музыка"
        case .over: "Музыка незаметно меняется на новую, а старый певец допевает поверх неё"
        case .loop: "Конец строчки старого повторяется поверх нового бита, всё короче, и вступает новый"
        case .drop: "Бит не прерывается, новый трек вступает припевом"
        case .words: "От первого остаётся только бас, второй сразу поёт. Потом бас меняется"
        case .smooth: "Один трек медленно сменяет другой, бит в бит"
        case .bridge: "Барабаны ведут от одного темпа к другому. Для очень разных треков"
        case .echo: "Старый трек улетает в эхо, новый поднимается из него"
        case .brake: "Пластинка резко тормозит, новый трек бьёт сразу"
        }
    }
    public var symbol: String {
        switch self {
        case .voice: "waveform.and.mic"
        case .over: "mic.fill"
        case .loop: "repeat"
        case .drop: "flame.fill"
        case .words: "music.mic"
        case .smooth: "arrow.left.arrow.right"
        case .bridge: "metronome.fill"
        case .echo: "dot.radiowaves.right"
        case .brake: "record.circle"
        }
    }
    /// Эти приёмы программа выбирает сама. Остальные только руками из меню.
    public static let own: [MixStyle] = [.voice, .over, .loop, .smooth]
    /// Без отдельного голоса такой приём невозможен.
    public var needsVoice: Bool { self == .voice || self == .over || self == .loop }
}

public enum MixMoment: String, CaseIterable, Sendable {
    case soon, afterChorus, ending
    public var title: String {
        switch self {
        case .soon: "Скоро"
        case .afterChorus: "После припева"
        case .ending: "В конце"
        }
    }
}

public struct TransitionPlan: Sendable, Identifiable {
    public struct Lane: Sendable {
        public var toDeck: Bool   // false = уходящий трек, true = новый
        public var param: Param
        public var points: [(Double, Float)]
        public func value(at t: Double) -> Float {
            guard let first = points.first else { return 0 }
            if t <= first.0 { return first.1 }
            for i in 1..<max(1, points.count) where t < points[i].0 {
                let a = points[i - 1], b = points[i]
                return a.1 + (b.1 - a.1) * Float((t - a.0) / max(b.0 - a.0, 1e-9))
            }
            return points.last!.1
        }
    }

    public let id = UUID()
    /// Барабаны между треками.
    public struct Drums: Sendable {
        public var beats: Int
        public var bpmFrom: Double, bpmTo: Double
        public var start: Double, rampFrom: Double, rampTo: Double
        public var kick: Float, rise: Float
    }
    public var from: Int
    public var style: MixStyle
    public var moment: MixMoment
    /// Секунда уходящего трека, где переход начинается.
    public var exit: Double
    /// Секунда нового трека, с которой он вступает.
    public var entry: Double
    public var entryDelay: Double
    public var length: Double
    /// Темп нового трека на время перехода.
    public var tempo: Double
    public var tempoGlide: Double
    public var echoTime: Double
    /// Темп, в котором уходящий трек должен подойти к началу перехода. К нему он подъезжает заранее, `lead` секунд песни.
    /// Быстрее, чем за `leadLeast`, нельзя: будет слышно.
    public var pace = 0.0, lead = 0.0, leadLeast = 0.0
    /// Длина одного удара во время перехода, секунды.
    public var beat: Double
    public var beatMatched: Bool
    public var lanes: [Lane]
    public var score: Double
    public var reasons: [String]
    /// Общее слово двух песен, если переход построен на нём.
    public var word: String?
    /// Когда главным становится новый трек, секунды от начала перехода.
    public var drop: Double = 0
    public var drums: Drums?
    /// Через сколько секунд своего времени уходящий трек отдаёт главную роль, считая от `exit`.
    public var leaveOffset: Double = 0
    /// Место уходящего трека, где он перестаёт быть главным.
    public var leave: Double { exit + leaveOffset }
    /// Место нового трека, с которого он главный.
    public var arrive: Double { lockedBeat ?? (entry + max(0, drop - entryDelay) * tempo) }
    /// Зафиксированная метка на второй деке для ручного сведения по двум строкам.
    var lockedBeat: Double?
    public var replacesLine: Bool { lockedBeat != nil }
    /// Место нового трека, с которого слышны его слова. В приёме «Голос на бит» поют раньше, чем вступает музыка.
    public var enters: Double { voiceFrom ?? arrive }
    public var voiceFrom: Double?
    /// Повторы слова: в какую секунду перехода и на какую секунду старого трека прыгнуть.
    public var hits: [(time: Double, at: Double)] = []
    public var to: Int { 1 - from }

    /// Начало, в котором ещё ничего не меняется, отрезаем: сведение объявляют с первым звуком новой песни, а не за десять секунд до него.
    func tight(_ rate: Double) -> TransitionPlan {
        var first = entryDelay
        for l in lanes where !l.toDeck {
            guard let v = l.points.first?.1, let k = l.points.firstIndex(where: { abs($0.1 - v) > 0.001 }) else { continue }
            first = min(first, l.points[max(0, k - 1)].0)
        }
        if let h = hits.first { first = min(first, h.time) }
        if drums != nil { return self }
        let cut = first - 0.1
        guard cut > 0.5 else { return self }
        var p = self, old = pace > 0 ? pace : rate
        if let l = lanes.first(where: { !$0.toDeck && $0.param == DJ_TEMPO }) { old = Double(l.value(at: 0)) }
        p.exit += cut * old; p.leaveOffset -= cut * old
        p.entryDelay -= cut; p.drop -= cut; p.length -= cut
        p.lanes = lanes.map { l in Lane(toDeck: l.toDeck, param: l.param, points: [(0, l.value(at: cut))] + l.points.filter { $0.0 > cut }.map { ($0.0 - cut, $0.1) }) }
        p.hits = hits.map { ($0.time - cut, $0.at) }
        return p
    }

    func coreTransition() -> dj_transition {
        var t = dj_transition()
        t.from = Int32(from)
        t.to = Int32(to)
        t.fromPos = exit * mixRate
        t.toPos = entry * mixRate
        t.leadPos = (exit - lead) * mixRate
        t.pace = lead > 0 ? Float(pace) : 0
        t.toDelay = entryDelay
        // Переход не кончается, пока у новой песни не дошли до места все ручки: голос может открыться чуть позже, чем замолчит старая.
        t.fromStop = max(length, lanes.filter(\.toDeck).compactMap { $0.points.last?.0 }.max() ?? 0)
        t.tempoGlide = tempoGlide
        t.echoTime = echoTime
        if let d = drums {
            t.drums = dj_drums(beats: Int32(d.beats), start: d.start, bpmFrom: d.bpmFrom, bpmTo: d.bpmTo,
                               rampFrom: d.rampFrom, rampTo: d.rampTo, kick: d.kick, rise: d.rise)
        }
        var all = lanes
        if !lanes.contains(where: { $0.toDeck && $0.param == DJ_TEMPO }) { all.append(Lane(toDeck: true, param: DJ_TEMPO, points: [(0, Float(tempo))])) }
        let laneCap = Int(DJ_MAX_LANES), pointCap = Int(DJ_MAX_POINTS)
        withUnsafeMutableBytes(of: &t.lanes) { lr in
            let ls = lr.bindMemory(to: dj_lane.self)
            withUnsafeMutableBytes(of: &t.points) { pr in
                let ps = pr.bindMemory(to: dj_point.self)
                var used = 0, count = 0
                for lane in all where count < laneCap && !lane.points.isEmpty && used + lane.points.count <= pointCap {
                    ls[count] = dj_lane(deck: Int32(lane.toDeck ? to : from), param: Int32(lane.param.rawValue),
                                        first: Int32(used), count: Int32(lane.points.count))
                    for p in lane.points { ps[used] = dj_point(time: p.0, value: p.1); used += 1 }
                    count += 1
                }
                t.laneCount = Int32(count)
            }
        }
        withUnsafeMutableBytes(of: &t.hits) { r in
            let h = r.bindMemory(to: dj_hit.self)
            for (i, x) in hits.prefix(Int(DJ_MAX_HITS)).enumerated() { h[i] = dj_hit(time: x.time, pos: x.at * mixRate) }
        }
        t.hitCount = Int32(min(hits.count, Int(DJ_MAX_HITS)))
        return t
    }
}

public struct MixTrack: Sendable {
    public var analysis: TrackAnalysis { didSet { low = Self.sums(analysis.waveLow); mid = Self.sums(analysis.waveMid); weigh() } }
    /// Накопленные суммы баса и середины: громкость любого куска считается сразу, а не перебором всей песни. Расчёт перехода идёт в основном потоке.
    private var low: [UInt32] = [], mid: [UInt32] = []
    private static func sums(_ w: [UInt8]) -> [UInt32] {
        var s: UInt32 = 0, out = [UInt32](repeating: 0, count: w.count + 1)
        for i in w.indices { s += UInt32(w[i]); out[i + 1] = s }
        return out
    }
    /// Где поют. Берём из текста с таймкодами.
    public var vocals: [ClosedRange<Double>] { didSet { gather() } }
    /// Где поёт весь зал: припевы и повторяющиеся строчки. Тут трек обрывать нельзя.
    public var singalong: [ClosedRange<Double>]
    /// Текста с таймкодами нет, но слова в песне есть: где поют, мы не знаем и ведём себя осторожно.
    public var voiceUnknown = false
    public var profile: TrackProfile
    /// Голос отделён от музыки и загружен в деку: можно пустить один голос или один бит.
    public var stem = false
    /// Начала строчек из текста: в этих местах голос можно подхватить или отпустить, даже если певец не делает паузу.
    public var starts: [Double] { didSet { gather() } }
    /// Начала фраз по порядку, и по голосу, и по тексту. Их спрашивают тысячи раз за один план, поэтому собраны заранее.
    private var heads: [Double] = []
    private mutating func gather() {
        heads = (vocals.map(\.lowerBound) + starts.filter { s in vocals.contains { $0.lowerBound - 0.3 < s && $0.upperBound > s } }).sorted()
    }
    /// Строчки по словам. Пусто, если у текста нет времени.
    public var sheet: [SungLine] = []
    /// Отдельные слова по отделённому голосу. Пусто, пока голос не отделён.
    public var words: [ClosedRange<Double>] = []
    /// Где вырезан мат. В этих местах в отдельном голосе тишина.
    public var cuts: [ClosedRange<Double>] = []
    /// Громкость голоса 20 раз в секунду, как в карте голоса.
    private var level: [UInt8] = [], usual = -30.0
    /// 0 = рэп, 1 = поют. И какие ноты поют.
    public var sung = 0.5, notes: [Float] = []
    /// Громкость одного голоса, когда песня выровнена по остальным.
    public var voiceLoud = -17.0
    public init(analysis: TrackAnalysis, vocals known: [ClosedRange<Double>] = [], hooks: [ClosedRange<Double>] = [], voiceUnknown: Bool = false,
                starts: [Double] = [], map: VoiceMap? = nil, stem: Bool = false) {
        self.analysis = analysis
        self.stem = stem
        self.starts = starts
        // Отделённый голос знает точно, где поют. Текст знает это примерно, а иногда его нет.
        let vocals = map?.lines ?? known
        self.voiceUnknown = voiceUnknown && map == nil
        words = map?.words ?? []
        level = map?.level ?? []
        usual = Self.mean(level.filter { $0 > 255 - 4 * 18 })
        low = Self.sums(analysis.waveLow); mid = Self.sums(analysis.waveMid)
        if let map { sung = Double(map.sung); notes = map.notes; voiceLoud = Double(map.loud) + 20 * log10(Double(analysis.trim)) }
        profile = TrackProfile(analysis)
        self.vocals = vocals
        // В клубной музыке громкая часть длится минуту и больше. Там важно не оборвать голос, а не всю часть.
        let sung = analysis.sections.filter { $0.kind == .chorus && $0.end > $0.start }.flatMap { s -> [ClosedRange<Double>] in
            // Текст знает припев точнее, чем громкость.
            if s.end - s.start <= (hooks.isEmpty ? 42 : 24) { return [s.start...s.end] }
            if !hooks.isEmpty { return [] }
            return vocals.compactMap { v in
                let a = max(v.lowerBound, s.start), b = min(v.upperBound, s.end)
                return b > a ? a...b : nil
            }
        }
        let all = (sung + hooks).sorted { $0.lowerBound < $1.lowerBound }
        singalong = all.reduce(into: []) { out, r in
            // Короткая пауза между строчками припева не считается концом.
            if let l = out.last, r.lowerBound < l.upperBound + 2.5 { out[out.count - 1] = l.lowerBound...max(l.upperBound, r.upperBound) } else { out.append(r) }
        }
        gather()
        weigh()
    }

    /// Насколько громко звучат музыка и голос в каждую десятую долю секунды. Бас не считаем: рывок слышно по середине и верху.
    private var tune: [Float] = [], song: [Float] = []
    /// Бас песни по десятым долям секунды.
    private var deep: [Float] = []
    private mutating func weigh() {
        let m = analysis.waveMid, h = analysis.waveHigh, n = min(m.count, h.count) / 10
        guard n > 0 else { tune = []; song = []; deep = []; return }
        let all: [Float] = (0..<n).map { k in
            var e: Float = 0
            for i in (k * 10)..<(k * 10 + 10) { let x = Float(m[i]), y = Float(h[i]); e += x * x + y * y * 0.3 }
            return e / 10
        }
        // Песни выровнены по громкости их громких мест, поэтому такие места у всех одинаковы.
        let l = analysis.waveLow
        let bass: [Float] = (0..<min(n, l.count / 10)).map { k in
            var e: Float = 0
            for i in (k * 10)..<(k * 10 + 10) { let x = Float(l[i]); e += x * x }
            return e
        }
        // Обычный бас песни это единица.
        let floor = bass.reduce(0, +) / Float(max(1, bass.count)) * 0.3, full = bass.filter { $0 > floor }, one = full.reduce(0, +) / Float(max(1, full.count))
        deep = bass.map { $0 / max(1, one) }
        let mean = all.reduce(0, +) / Float(n), loud = all.filter { $0 > mean * 0.1 }, unit = Float(pow(10, -1.7)) / max(1e-6, loud.reduce(0, +) / Float(max(1, loud.count)))
        song = (0..<n).map { k in
            let i = Int(Double(k) * 0.1 * VoiceMap.rate)
            guard i + 1 < level.count else { return 0 }
            return Float(pow(10, (voiceLoud + (Double(max(level[i], level[i + 1])) - 255) / 4 - usual) / 10))
        }
        tune = (0..<n).map { max(all[$0] * unit * 0.1, all[$0] * unit - song[$0]) }
    }
    /// Слышен ли голос с учётом ручек. Карта хранит четверти децибела.
    fileprivate func audibleWord(at t: Double, gain: Float) -> Bool {
        guard gain >= 0.125 else { return false }
        let i = Int(t * VoiceMap.rate)
        if level.indices.contains(i) {
            return Float(level[i]) + 80 * log10(gain) >= 255 - 4 * 18
        }
        return voiceUnknown || vocals.contains { $0.contains(t) }
    }

    /// Мощность музыки и голоса в этот миг.
    func power(at t: Double) -> (music: Float, voice: Float) {
        let k = Int(t * 10)
        return k >= 0 && k < tune.count ? (tune[k], song[k]) : (0, 0)
    }
    /// Сколько баса в это мгновение, обычный бас песни равен единице.
    func bass(at t: Double) -> Float { let k = Int(t * 10); return k >= 0 && k < deep.count ? deep[k] : 0 }
    /// Баса на этом куске почти нет. Кривая в разборе сглажена: четверть на ней это в звуке уже раз в пятьдесят тише.
    func bassless(_ a: Double, _ b: Double) -> Bool {
        let i = max(0, Int(a * 10)), j = min(deep.count, Int(b * 10))
        return j > i && deep[i..<j].reduce(0, +) / Float(j - i) < 0.25
    }
    /// Средняя громкость музыки без голоса и одного голоса на этом куске, в децибелах.
    func loud(_ a: Double, _ b: Double) -> (music: Double, voice: Double) {
        let i = max(0, Int(a * 10)), j = min(tune.count, Int(b * 10) + 1)
        guard j > i else { return (-60, -60) }
        var music: Float = 0, voice: Float = 0, sung = 0
        for k in i..<j { music += tune[k]; if song[k] > 1e-3 { voice += song[k]; sung += 1 } }
        return (10 * log10(Double(music) / Double(j - i) + 1e-6), sung == 0 ? voiceLoud : 10 * log10(Double(voice) / Double(sung) + 1e-6))
    }

    func singShare(_ a: Double, _ b: Double) -> Double {
        guard b > a else { return 0 }
        return singalong.reduce(0) { $0 + max(0, min(b, $1.upperBound) - max(a, $1.lowerBound)) } / (b - a)
    }

    func vocalShare(_ a: Double, _ b: Double) -> Double {
        guard b > a else { return 0 }
        return vocals.reduce(0) { $0 + max(0, min(b, $1.upperBound) - max(a, $1.lowerBound)) } / (b - a)
    }
    /// То же, но без текста считаем, что в куплете и припеве, скорее всего, поют.
    func voice(_ a: Double, _ b: Double) -> Double {
        guard voiceUnknown, b > a else { return vocalShare(a, b) }
        return analysis.sections.reduce(0) { $0 + ($1.kind == .chorus || $1.kind == .calm ? max(0, min(b, $1.end) - max(a, $1.start)) * 0.6 : 0) } / (b - a)
    }
    /// Насколько обидно сменить песню в этот момент: 1 = припев только начался, 0 = никто не поёт.
    /// Если хор поёт уже полный припев, на границе фразы его можно отпустить.
    func robbed(at t: Double) -> Double {
        let share = singShare(t - 1, t + 7)
        guard let r = singalong.first(where: { $0.lowerBound < t - 1 && $0.upperBound > t + 1 }) else { return share }
        return share * (t - r.lowerBound >= 28 ? 0.3 : 1)
    }
    /// Где начинают петь: такт, в который удобно влететь, и сам первый звук голоса.
    var wordCues: [(bar: Double, sing: Double, hook: Bool)] {
        guard !vocals.isEmpty else { return [] }
        var out: [(bar: Double, sing: Double, hook: Bool)] = []
        for (t, hook) in (singalong.map { ($0.lowerBound, true) } + vocals.map { ($0.lowerBound, false) }).sorted(by: { $0.0 < $1.0 }) where t < analysis.duration * 0.6 {
            let g = analysis.grid(at: t + 0.1)
            let n = (t - g.firstDownbeat) / g.bar, f = n - n.rounded(.down)
            // Голос часто заходит чуть раньше сильной доли, это затакт.
            let bar = g.firstDownbeat + (f > 0.6 ? n.rounded(.up) : n.rounded(.down)) * g.bar
            guard bar >= 0, vocalShare(bar, bar + g.bar * 4) > 0.45 else { continue }
            if let l = out.last, bar - l.bar < g.bar * 1.5 { if hook { out[out.count - 1].hook = true }; continue }
            out.append((bar, t, hook))
        }
        // Припев важнее, потом первый куплет.
        return Array(out.filter(\.hook).prefix(2)) + Array(out.filter { !$0.hook }.prefix(2))
    }
    /// Сколько баса в этом месте относительно всей песни.
    func bass(_ a: Double, _ b: Double) -> Double { share(low, a, b) }
    /// Музыка тут почти стихла.
    func hollow(_ a: Double, _ b: Double) -> Bool { bass(a, b) < 0.3 && share(mid, a, b) < 0.4 }
    private func share(_ s: [UInt32], _ a: Double, _ b: Double) -> Double {
        let i = max(0, Int(a * TrackAnalysis.waveRate)), n = s.count - 1, j = min(n, Int(b * TrackAnalysis.waveRate))
        guard j > i else { return 0 }
        return Double(s[j] - s[i]) / Double(j - i) / max(1, Double(s[n]) / Double(n))
    }
    func midLine(_ t: Double) -> Bool {
        vocals.contains { $0.lowerBound < t - 0.4 && $0.upperBound > t + 0.4 } && !starts.contains { abs($0 - t) < 0.45 }
    }
    /// Сколько певцу осталось до конца слова и до конца строчки. Нули = в этом месте его можно отпустить.
    func unfinished(at t: Double) -> (word: Double, line: Double) {
        let next = starts.first { $0 > t + 0.25 } ?? .infinity, fresh = starts.contains { abs($0 - t) < 0.3 }
        let line = fresh ? 0 : max(0, min(vocals.first { $0.lowerBound < t - 0.3 && $0.upperBound > t + 0.3 }?.upperBound ?? t, next) - t)
        if words.isEmpty { return (line, line) }
        let word = max(0, (words.first { $0.lowerBound < t - 0.07 && $0.upperBound > t + 0.09 }?.upperBound ?? t) - t)
        return (word, max(word, line))
    }
    /// На сколько децибел это слово громче или тише обычного голоса песни.
    func accent(_ w: ClosedRange<Double>) -> Double {
        let i = max(0, Int(w.lowerBound * VoiceMap.rate)), j = min(level.count, Int(w.upperBound * VoiceMap.rate) + 1)
        return j > i ? Self.mean(level[i..<j]) - usual : 0
    }
    private static func mean(_ v: some Collection<UInt8>) -> Double { v.isEmpty ? -30 : 10 * log10(v.reduce(0.0) { $0 + pow(10, (Double($1) - 255) / 40) } / Double(v.count)) }
    /// Сколько подождать, чтобы певец закончил: лучше всю строчку, хотя бы слово. nil = за такое время не успеет.
    func closing(at t: Double, within limit: Double) -> Double? {
        let u = unfinished(at: t)
        if u.line <= limit, unfinished(at: t + u.line).word < 0.1 { return u.line }
        return u.word <= limit ? u.word : nil
    }
    /// Откуда можно включить голос, чтобы не начать с середины слова: место рядом с `t` или ближайшее начало строчки после него.
    func phrase(from t: Double, pickup: Double, until end: Double) -> Double? {
        heads.first { $0 >= t - pickup && $0 < end }
    }
    /// Припев часто начинают петь за два-три удара до того, как ударит музыка. На сколько секунд раньше такта начата такая строчка; 0 = не начата.
    func pickup(at bar: Double) -> Double {
        let beat = analysis.grid(at: bar + 0.1).beat, early = bar - beat * 4.3, late = bar - beat * 1.6
        guard analysis.sections.contains(where: { $0.kind.hot && abs($0.start - bar) < 0.1 }) else { return 0 }
        let all = starts + vocals.map(\.lowerBound)
        guard let s = all.filter({ $0 > early && $0 < late }).min(), !all.contains(where: { $0 >= late && $0 < bar + beat }), vocals.contains(where: { $0.lowerBound < s + 0.3 && $0.upperBound > bar - beat * 0.5 }) else { return 0 }
        return bar - s
    }
    /// Первый звук слова рядом с этим местом. Текст ошибается на доли секунды, отделённый голос нет.
    func onset(near t: Double) -> Double { words.lazy.map(\.lowerBound).filter { $0 > t - 0.35 && $0 < t + 0.5 }.min { abs($0 - t) < abs($1 - t) } ?? t }
    /// В плотном куплете конец одной фразы и начало другой могут слиться.
    /// Не перескакиваем к следующему слову, если голос уже звучит у метки.
    func lineOnset(_ t: Double) -> Double {
        let near = onset(near: t)
        guard words.contains(where: { $0.contains(t) && $0.lowerBound < t - 0.22 }),
              near == t || abs(near - t) > 0.22 else { return near }
        let start = Int(t * VoiceMap.rate), end = min(level.count - 1, start + 5)
        guard start >= 0, end > start else { return t }
        for i in start..<end where level[i] >= 180 {
            // Рост хотя бы на 2,5 дБ за 50–100 мс после спада.
            let next = min(i + 2, end)
            if Int(max(level[i+1], level[next])) - Int(level[i]) >= 10 {
                return max(t, Double(level[i+1] > level[i] ? i + 1 : next) / VoiceMap.rate)
            }
        }
        return t
    }
    /// Где на самом деле кончилось последнее слово перед `t` и где начнётся первое после него. Нет слов рядом: само `t`.
    func lastWord(before t: Double) -> Double { words.last { $0.lowerBound < t - 0.1 }.map { min(t, $0.upperBound + 0.05) } ?? t }
    func firstWord(after t: Double, within d: Double) -> Double { words.first { $0.upperBound > t + 0.12 }.map { $0.lowerBound < t + d ? max(t, $0.lowerBound) : t } ?? t }
    /// Место рядом с `t`, где певец молчит. Там можно незаметно вернуть голосу его высоту. nil = поёт без пауз.
    func breath(near t: Double, within d: Double) -> Double? {
        func free(_ x: Double) -> Bool { !words.contains { $0.lowerBound < x + 0.02 && $0.upperBound > x - 0.02 } }
        if free(t) { return t }
        return (words.map { $0.upperBound + 0.03 } + words.map { $0.lowerBound - 0.03 }).filter { abs($0 - t) <= d && free($0) }.min { abs($0 - t) < abs($1 - t) }
    }
    /// Независимые удары из локального анализа Apple. Исходный анализ трека
    /// не меняем, в том числе для автопилота и участков с другим темпом.
    var verifiedBeats: [Double] = []
    func replacementGrid(at t: Double) -> TrackAnalysis.Grid {
        var g = analysis.grid(at: t)
        guard g.confidence <= 0.5, g.bpm > 0, t.isFinite else { return g }
        let beats = verifiedBeats.filter { $0 >= g.start && $0 < g.end && abs($0 - t) <= 8 * g.beat }
        guard beats.count >= 8 else { return g }
        let regular = zip(beats, beats.dropFirst()).filter { abs(($1 - $0) / g.beat - 1) <= 0.065 }
        guard regular.count * 5 >= (beats.count - 1) * 4 else { return g }
        // Старая запись может немного плыть. Уточняем только местную фазу,
        // оставляя номер сильной доли и исходный BPM. Полудолю не угадываем.
        let offsets = beats.map { (($0 - g.firstDownbeat) / g.beat).remainder(dividingBy: 1) }.sorted()
        let offset = offsets[offsets.count / 2]
        guard abs(offset) <= 0.27, offsets.filter({ abs($0 - offset) <= 0.075 }).count * 5 >= beats.count * 4 else { return g }
        g.firstDownbeat += offset * g.beat
        g.confidence = 0.6
        return g
    }

    // Только вход выбранной строки. На повторе проверяем, не осталось ли
    // за меткой первое короткое слово, склеенное с концом прошлой фразы.
    func pickedOnset(_ t: Double) -> Double {
        let base = lineOnset(t)
        guard !level.isEmpty, base >= t - 0.05, base < t + 0.25,
              let j = sheet.firstIndex(where: { abs($0.time - t) < 0.025 }),
              j + 1 < sheet.count, sheet[j].words.count >= 3,
              sheet[j + 1].words.starts(with: sheet[j].words.prefix(3)) else { return base }
        let g = analysis.grid(at: t), next = sheet[j + 1].time
        guard g.confidence > 0.5, next < g.end, abs(next - t - g.bar) < g.beat * 0.5 else { return base }
        let predicted = lineOnset(next) - g.bar
        guard predicted >= t - 0.4, base - predicted > 0.2 else { return base }
        let k = Int((predicted * VoiceMap.rate).rounded())
        for i in [k, k-1, k+1] where i > 0 && i+2 < level.count {
            if level[i-1] < 167 && level[i] >= 187 && min(level[i+1], level[i+2]) >= 167 {
                return Double(i) / VoiceMap.rate
            }
        }
        return base
    }
    func energy(at t: Double) -> Double {
        guard !analysis.barEnergy.isEmpty else { return 0.5 }
        let i = max(0, (analysis.barStarts.lastIndex { $0 <= t + 0.05 }) ?? 0)
        let r = i..<min(i + 4, analysis.barEnergy.count)
        return Double(analysis.barEnergy[r].reduce(0, +)) / Double(r.count)
    }
}

public enum Planner {
    /// Сведение короче этого на слух кажется рывком. Секунды, пока слышны оба трека.
    public static let least = 7.5
    /// Столько секунд новый трек тихо подкрадывается, прежде чем его станет слышно по-настоящему. Иначе вступление режет слух.
    public static let creep = 3.6
    /// Автосведение длится от пяти до двадцати секунд. Сколько именно, решает место без слов: сколько его после того, как старая допела,
    /// и перед тем, как запоёт новая. Много места: песни долго живут вместе. Мало: сменяются быстро, иначе споют хором.
    public static let shortest = 5.0, most = 20.0
    /// Короткое сведение: новая набирает громкость быстрее, чтобы её было слышно хотя бы три секунды до главного места.
    static func swiftly(_ D: Double) -> Double { D < 8 ? D * 0.72 : D }
    static func span(_ free: Double, near: Double) -> Double { min(near < 0.5 ? 12 : most, max(shortest, free)) }
    /// Насколько длина мимо места. Где места больше, туда и целимся: длинное сведение незаметнее. `brief`: короче приём не успевает раскрыться.
    static func misfit(_ long: Double, _ want: Double, brief: Double = 0) -> Double { abs(long - max(brief, want)) * 0.04 - want * 0.02 }
    /// Столько музыка нового подкрадывается перед его голосом. Первую секунду она ещё не слышна.
    static let sneakIn = 4.6
    /// Сильнее этого песню не ускоряем и не замедляем.
    static let maxStretch = 0.09
    /// На сколько за секунду можно менять темп, чтобы зал не заметил, и сколько терпимо, когда времени мало.
    /// В пособиях незаметной считают смену на один удар в минуту за полминуты. За минуту-полторы песни так далеко не уедешь, поэтому берём чуть быстрее.
    static let calmPace = 0.0011, fastPace = 0.003

    /// Общий темп двух треков: во сколько раз менять первый и второй. nil = слишком разные.
    /// Небольшую разницу берёт на себя второй, большую делим поровну: оба идут навстречу.
    public static func meet(_ a: TrackAnalysis.Grid, rate: Double, _ b: TrackAnalysis.Grid) -> (a: Double, b: Double)? {
        guard a.confidence > 0.5, b.confidence > 0.5 else { return nil }
        let k = [1, 2, 0.5].min { abs(log(a.bpm * rate / (b.bpm * $0))) < abs(log(a.bpm * rate / (b.bpm * $1))) }!, r = a.bpm * rate / (b.bpm * k)
        if abs(r - 1) <= 0.03, abs(rate - 1) <= maxStretch { return (1, r) }
        // Считаем от настоящего темпа песен, а не от того, до которого первую уже довели.
        let own = a.bpm / (b.bpm * k), each = (own - 1) / (own + 1)
        return abs(each) <= maxStretch ? ((1 - each) / rate, 1 + each) : nil
    }

    /// За сколько секунд темп меняется так, что этого не слышно: чем дальше ехать, тем дольше, но не бесконечно.
    static func calm(_ change: Double) -> Double { abs(change) < 0.002 ? 0 : min(75, max(12, abs(change) / calmPace)) }

    /// Появление: каждую секунду прибавляет поровну на слух, без мёртвого начала. Вместе с `ease` на уходе общая громкость не проваливается.
    static func rise(_ from: Double, _ to: Double, _ v0: Float, _ v1: Float) -> [(Double, Float)] {
        [0.0, 0.1, 0.3, 0.5, 0.75, 1].map { (k: Double) -> (Double, Float) in (from + (to - from) * k, v0 + (v1 - v0) * Float(sin(.pi / 2 * k))) }
    }
    /// Во сколько раз изменить громкость, чтобы вместо `from` децибел стало `db`.
    static func gain(_ from: Double, to db: Double, _ range: ClosedRange<Float>) -> Float { min(range.upperBound, max(range.lowerBound, Float(pow(10, (db - from) / 20)))) }

    /// Плавный ход ручки: мягко трогается и мягко останавливается. На слух смена громкости незаметна, а прямая линия выдаёт себя изломами.
    static func ease(_ from: Double, _ to: Double, _ v0: Float, _ v1: Float) -> [(Double, Float)] {
        [0.0, 0.2, 0.4, 0.6, 0.8, 1].map { (k: Double) -> (Double, Float) in (from + (to - from) * k, v0 + (v1 - v0) * Float((1 - cos(.pi * k)) / 2)) }
    }

    /// Столько секунд старый голос тает к концу своей строчки, а новый потом набирает силу.
    static let melts = 3.2, blooms = 3.0
    /// Старый певец допевает, но всё тише: к последнему слову он уже почти под музыкой. Обрыв в полный голос режет слух.
    /// `from`: раньше этого места не трогаем. `under`: какая громкость у него и так останется от других ручек.
    static func melt(_ done: Double, _ v: Float = 1, from: Double = 0, under: (Double) -> Float = { _ in 1 }) -> [(Double, Float)] {
        let a = max(from, done - melts), d = done - a
        guard d > 0.4 else { return [(max(0, done), v), (max(0, done) + 0.08, 0)] }
        let steps: [(Double, Float)] = [(0, 1), (0.3, 0.87), (0.6, 0.64), (0.85, 0.43), (1, 0.33)]
        return shaped(steps, a, d, v, under) + [(done + 0.12, 0)]
    }
    /// Новый певец начинает негромко и за пару строчек выходит вперёд. Первое слово слышно, но оно не бьёт.
    /// Строчку, которую выбрал человек, ждут именно с первого слова: она начинается громче и растёт быстрее.
    static func bloom(_ open: Double, _ v: Float = 1, until end: Double, picked: Bool = false, under: (Double) -> Float = { _ in 1 }) -> [(Double, Float)] {
        let open = max(0.03, open), d = min(picked ? 1.2 : blooms, end - open)
        guard d > 0.3 else { return [(open - 0.02, 0), (open, v)] }
        let steps: [(Double, Float)] = picked ? [(0, 0.55), (0.5, 0.8), (1, 1)] : [(0, 0.38), (0.25, 0.57), (0.5, 0.77), (0.75, 0.92), (1, 1)]
        return [(open - 0.02, 0)] + shaped(steps, open, d, v, under)
    }
    /// В начале фразы голос ещё нарастает. Сравниваем его со старой музыкой
    /// именно в эти две секунды, с учётом скорости каждой деки и движения ручек.
    static func makeRoomForVoice(_ a: MixTrack, _ b: MixTrack, start: Double, sing: Double,
                                 pace: Double, tempo: Double, open: Double, beat: Double,
                                 voice: inout TransitionPlan.Lane, mid: inout TransitionPlan.Lane,
                                 backing: TransitionPlan.Lane) {
        var words: Float = 0, music: Float = 0
        for i in 0..<20 {
            let dt = Double(i) / 10, t = open + dt
            let v = voice.value(at: t), m = mid.value(at: t) * backing.value(at: t)
            words += b.power(at: sing + dt * tempo).voice * v * v
            music += a.power(at: start + t * pace).music * m * m
        }
        // При паузе или отсутствии карты голоса оставляем обычную кривую.
        guard words > 0.0002, music > 0, let top = voice.points.last?.1 else { return }
        let deficit = 1 - 10 * log10(words / music)
        guard deficit > 0 else { return }
        let amount = min(1, deficit / 4)
        // Первое слово начинается так же мягко. Быстрее подводим голос к уже
        // рассчитанному потолку, не усиливая громкие слова дальше по фразе.
        for i in voice.points.indices {
            let dt = voice.points[i].0 - open
            guard dt > 0, dt < blooms else { continue }
            voice.points[i].1 += (top - voice.points[i].1) * 0.72 * amount
        }
        // Освобождаем середину на время входа. Низ старой песни остаётся на месте.
        let quiet: Float = 0.88 - 0.16 * amount
        mid.points = ease(max(0, open - beat * 2), open + 0.2, 1, quiet)
            + ease(open + 1.5, open + blooms, quiet, 0.88)
    }

    private static func shaped(_ steps: [(Double, Float)], _ from: Double, _ d: Double, _ v: Float, _ under: (Double) -> Float) -> [(Double, Float)] {
        steps.map { (k: Double, g: Float) -> (Double, Float) in
            let t = from + d * k
            return (t, v * min(1, g / max(0.05, under(t))))
        }
    }

    /// 1 = звучит вместе отлично, 0 = режет ухо.
    /// `k`: на сколько полутонов сдвинут второй трек. Полутон вверх это семь шагов по кругу.
    public static func harmony(_ a: TrackAnalysis, _ b: TrackAnalysis, shift k: Int = 0) -> Double {
        let up = ((b.camelot + 7 * k - a.camelot) % 12 + 12) % 12, d = min(up, 12 - up)
        if d == 0 { return a.major == b.major ? 1 : 0.95 }
        if d == 1 { return a.major == b.major ? 0.9 : 0.55 }
        // Два шага вперёд это известный приём «подъём энергии», назад звучит хуже.
        if d == 2 { return a.major == b.major ? (up == 2 ? 0.6 : 0.45) : 0.3 }
        return 0.15
    }

    /// Самый резкий подъём и провал громкости за секунду, пока идёт переход, в децибелах. Считаем заранее, ещё до звука.
    static func bumps(_ p: TransitionPlan, _ a: MixTrack, _ b: MixTrack, rate: Double, listen: Bool = false) -> (up: Double, down: Double, hollow: Double, impact: Double, floor: Double, startPower: Double) {
        let step = 0.25, n = max(0, Int((p.length + 3) / step))
        // Каждая ручка по шагам, посчитанная один раз. Порядок ручек: громкость, низ, середина, верх, голос, бит, темп.
        let keys = [DJ_FADER, DJ_LOW, DJ_MID, DJ_HIGH, DJ_VOICE, DJ_BEAT, DJ_TEMPO]
        var table = [Float](repeating: 1, count: n * keys.count * 2)
        for l in p.lanes {
            guard let k = keys.firstIndex(of: l.param), let first = l.points.first, let last = l.points.last else { continue }
            let base = (l.toDeck ? keys.count + k : k) * n
            var q = 1
            for i in 0..<n {
                let t = Double(i) * step - 1
                if t <= first.0 { table[base + i] = first.1; continue }
                while q < l.points.count, t >= l.points[q].0 { q += 1 }
                guard q < l.points.count else { table[base + i] = last.1; continue }
                let x = l.points[q - 1], y = l.points[q]
                table[base + i] = x.1 + (y.1 - x.1) * Float((t - x.0) / max(y.0 - x.0, 1e-9))
            }
        }
        let paced = p.lanes.contains { !$0.toDeck && $0.param == DJ_TEMPO }
        func at(_ to: Bool, _ k: Int, _ i: Int) -> Float { table[((to ? keys.count : 0) + k) * n + i] }
        func heard(_ to: Bool, _ x: (music: Float, voice: Float), _ i: Int) -> Float {
            let f = at(to, 0, i); if f < 0.01 { return 0 }
            let m = at(to, 2, i), h = at(to, 3, i), q = at(to, 5, i)
            // Голос тает и нарастает нарочно, за три секунды. Это не рывок, поэтому тихий голос тут считаем обычным.
            let raw = at(to, 4, i), v = !listen && raw > 0.2 ? max(1, raw) : raw
            return f * f * (m * m * 0.7 + h * h * 0.3) * (q * q * x.music + v * v * x.voice)
        }
        func deep(_ to: Bool, _ x: Float, _ i: Int) -> Float { let f = at(to, 0, i) * at(to, 1, i) * at(to, 5, i); return f * f * x }
        var e = [Float](), low = [Float](), old = p.exit - rate
        for i in 0..<n {
            let t = Double(i) * step - 1, fresh = p.entry + (t - p.entryDelay) * p.tempo
            var x: Float = 0, y: Float = 0
            if t < p.length {
                let here = p.hits.last { $0.time <= t }.map { $0.at + t - $0.time } ?? old
                x += heard(false, a.power(at: here), i); y += deep(false, a.bass(at: here), i)
            }
            if t >= p.entryDelay { x += heard(true, b.power(at: fresh), i); y += deep(true, b.bass(at: fresh), i) }
            e.append(x); low.append(y)
            old += step * (t < 0 || !paced ? rate : Double(at(false, 6, i)))
        }
        var up = 0.0, down = 0.0
        // По секунде до и после каждой точки: короткие паузы между словами рывком не считаются.
        for i in stride(from: 4, through: n - 4, by: 1) {
            let d = 10 * log10(Double((e[i] + e[i + 1] + e[i + 2] + e[i + 3] + 2e-4) / (e[i - 1] + e[i - 2] + e[i - 3] + e[i - 4] + 2e-4)))
            up = max(up, d); down = max(down, -d)
        }
        // Самый долгий кусок без баса с той секунды, как вступил новый. До этого старая песня звучит как есть.
        var hollow = 0.0, run = 0.0
        for i in stride(from: min(n, max(4, Int((p.entryDelay + 2) / step))), through: n - 4, by: 1) {
            run = low[i] + low[i + 1] + low[i + 2] + low[i + 3] < 0.9 ? run + step : 0
            hollow = max(hollow, run)
        }
        // Низ нормирован отдельно. Если и середина, и бочка почти пропали,
        // возвращение бочки бывает гораздо громче, чем подсказывает один верх.
        // Сравниваем соседние секунды, не принимаем короткий затакт за провал.
        var impact = 0.0, floor = 0.0, startPower = 0.0
        if listen {
            for i in stride(from: 4, through: n - 4, by: 1) {
                let x = low[i - 4] + low[i - 3] + low[i - 2] + low[i - 1]
                let y = low[i] + low[i + 1] + low[i + 2] + low[i + 3]
                let before = e[i - 4] + e[i - 3] + e[i - 2] + e[i - 1] + 0.028 * x + 4e-4
                floor = i == 4 ? Double(before) : min(floor, Double(before))
                guard y > 0.9 else { continue }
                let after = e[i] + e[i + 1] + e[i + 2] + e[i + 3] + 0.028 * y + 4e-4
                let step = 10 * log10(Double(after / before))
                if step > impact { impact = step; startPower = Double(before) }
            }
        }
        return (up, down, hollow, impact, floor, startPower)
    }

    /// Повторный выбор нужен лишь при явном провале перед возвращением бита.
    /// Из уже допустимых вариантов сохраняем режим, место в сете и тип перехода.
    static func steadier(_ winner: TransitionPlan, candidates: [TransitionPlan], order: [Int],
                                 _ a: MixTrack, _ b: MixTrack, rate: Double, whole: Bool) -> TransitionPlan {
        let risk = bumps(winner, a, b, rate: rate, listen: true)
        guard risk.hollow >= 1.25, risk.impact >= 7, risk.startPower < 0.06 else { return winner }
        var best: TransitionPlan?
        for i in order.prefix(48) {
            var p = candidates[i]
            guard p.style == winner.style, p.beatMatched == winner.beatMatched,
                  p.score > (best?.score ?? (winner.score - (whole ? 1.4 : 0.65))),
                  whole || abs(p.leave - winner.leave) <= 16 else { continue }
            let r = bumps(p, a, b, rate: rate, listen: true)
            guard r.impact < min(6, risk.impact - 3), r.down <= max(5, risk.down),
                  r.up <= max(5, risk.up), r.hollow <= risk.hollow + 2,
                  r.floor >= risk.floor * 1.5 else { continue }
            let standard = bumps(p, a, b, rate: rate)
            p.score -= max(0, standard.up - 3) * 0.12 + max(0, standard.down - 5) * 0.06 + min(6, max(0, standard.hollow - 1)) * 0.1
            if p.score > (best?.score ?? (winner.score - (whole ? 1.4 : 0.65))) { best = p }
        }
        // Не покупаем ровный низ ценой ещё одного куплета или спора двух голосов.
        guard let best, best.length <= winner.length + 8,
              overlap(best, a, b, rate: rate) <= overlap(winner, a, b, rate: rate) + 0.5 else { return winner }
        return best
    }

    /// Обе линии отчётливо слышны одновременно. Проверка только двух финалистов.
    private static func overlap(_ p: TransitionPlan, _ a: MixTrack, _ b: MixTrack, rate: Double) -> Double {
        func controls(_ to: Bool, _ x: MixTrack) -> [TransitionPlan.Lane] {
            p.lanes.filter { $0.toDeck == to && ($0.param == DJ_FADER || $0.param == DJ_MID || (x.stem && $0.param == DJ_VOICE)) }
        }
        let old = controls(false, a), new = controls(true, b), speed = p.pace > 0 ? p.pace : rate
        var seconds = 0.0
        for t in stride(from: p.entryDelay, to: p.length, by: 0.05) {
            if a.audibleWord(at: p.exit + t * speed, gain: old.reduce(1) { $0 * $1.value(at: t) }),
               b.audibleWord(at: p.entry + (t - p.entryDelay) * p.tempo, gain: new.reduce(1) { $0 * $1.value(at: t) }) {
                seconds += 0.05
            }
        }
        return seconds
    }

    /// Передача баса под уже открытым голосом. Если старый грув затих
    /// перед сменой, не ждём последней доли с закрытым низом обеих песен.
    static func carryBass(_ p: inout TransitionPlan, _ a: MixTrack, _ b: MixTrack, rate: Double) {
        guard p.style == .voice, p.beatMatched, p.beat > 0, p.drums == nil,
              p.lanes.reduce(1, { $0 + $1.points.count }) + 8 <= Int(DJ_MAX_POINTS),
              let voice = p.voiceFrom, p.tempo > 0,
              let outgoing = p.lanes.firstIndex(where: { !$0.toDeck && $0.param == DJ_LOW }),
              let incoming = p.lanes.firstIndex(where: { $0.toDeck && $0.param == DJ_LOW }),
              let bed = p.lanes.first(where: { $0.toDeck && $0.param == DJ_BEAT }) else { return }
        let pace = p.pace > 0 ? p.pace : rate
        let sing = p.entryDelay + (voice - p.entry) / p.tempo
        let end = p.drop, span = min(2.4, 3 * p.beat, end - sing - 5.5)
        guard span > 0.6, bed.value(at: end - span * 0.5) > 0.25,
              p.lanes[incoming].value(at: end - span * 0.5) < 0.18,
              a.bassless(p.exit + (end - span * 0.75) * pace, p.exit + end * pace),
              !b.bassless(p.arrive - span * p.tempo, p.arrive - 0.08) else { return }
        let start = end - span
        p.lanes[outgoing].points = ease(start, end - 0.25 * span, 1, 0)
        p.lanes[incoming].points = rise(start, end, 0, 1)
    }

    /// После разделения в минусе иногда остаётся короткий ответ старого певца.
    /// Прикрываем середину только на его возвращении после паузы, оставляем низ и верх.
    static func coverReply(_ plan: inout TransitionPlan, _ a: MixTrack, _ b: MixTrack, open: Double, pace: Double) {
        guard a.stem, let index = plan.lanes.firstIndex(where: { !$0.toDeck && $0.param == DJ_MID }),
              let muted = plan.lanes.first(where: { !$0.toDeck && $0.param == DJ_VOICE })?.points.last, muted.1 == 0 else { return }
        let mid = plan.lanes[index], end = plan.drop - 0.35
        var last = max(muted.0, open), reply: (start: Double, end: Double)?
        for word in a.words {
            let start = (word.lowerBound - plan.exit) / pace, stop = (word.upperBound - plan.exit) / pace
            if start >= end { break }
            if stop < last || a.accent(word) < -7 { continue }
            if start - last >= 1.4 && stop - start >= 0.15 {
                reply = (start, stop)
            } else if let r = reply, start - r.end < 0.45 {
                reply = (r.start, stop)
            }
            last = stop
        }
        guard let r = reply, (0.55...1.9).contains(r.end - r.start), r.start > open + 2, r.start < end else { return }
        let onset = plan.enters + (r.start - open) * plan.tempo
        guard b.vocalShare(onset, onset + (r.end - r.start) * plan.tempo) > 0.5 else { return }
        let from = r.start - 0.5, to = min(r.end + 0.6, plan.length)
        guard r.end <= end, to > r.end, mid.value(at: from) > 0.34, mid.value(at: to) > 0.34 else { return }
        plan.lanes[index].points = mid.points.filter { $0.0 < from }
            + ease(from, r.start, mid.value(at: from), 0.34)
            + ease(r.end, to, 0.34, mid.value(at: to))
            + mid.points.filter { $0.0 > to }
    }

    /// Проверяем уже выбранное сведение. У громкой фразы после тихой паузы
    /// снимаем часть усиления заранее и возвращаем его за пару секунд.
    static func balanceVocals(_ plan: TransitionPlan, _ a: MixTrack, _ b: MixTrack, rate: Double) -> TransitionPlan {
        guard plan.style == .voice || plan.style == .smooth, b.stem, plan.tempo > 0,
              plan.lanes.reduce(1, { $0 + $1.points.count }) + 24 <= Int(DJ_MAX_POINTS) else { return plan }
        var p = plan
        let open = p.entryDelay + (p.enters - p.entry) / p.tempo
        let pace = p.pace > 0 ? p.pace : rate
        guard open >= 0, (2.2...60).contains(p.length - open) else { return plan }
        if p.style == .voice { coverReply(&p, a, b, open: open, pace: pace) }
        guard let index = p.lanes.firstIndex(where: { $0.toDeck && $0.param == DJ_VOICE }) else { return p }
        let voice = p.lanes[index]
        let n = Int((p.length - open) * 10)

        func lane(_ to: Bool, _ param: Param) -> TransitionPlan.Lane? {
            p.lanes.first { $0.toDeck == to && $0.param == param }
        }
        let oldBeat = lane(false, DJ_BEAT), oldMid = lane(false, DJ_MID), oldFader = lane(false, DJ_FADER)
        let oldVoice = lane(false, DJ_VOICE), newBeat = lane(true, DJ_BEAT), newFader = lane(true, DJ_FADER)
        // Накопленные мощности с шагом 0,1 с для сравнения соседних секунд.
        var vocals = [Float](repeating: 0, count: n + 1), total = vocals
        for i in 0..<n {
            let t = open + Double(i) / 10
            let x = a.power(at: p.exit + t * pace), y = b.power(at: p.enters + Double(i) * p.tempo / 10)
            let m = (oldMid?.value(at: t) ?? 1) * (oldFader?.value(at: t) ?? 1)
            let v = oldVoice?.value(at: t) ?? 1, beat = oldBeat?.value(at: t) ?? 1
            let f = newFader?.value(at: t) ?? 1, g = voice.value(at: t), h = newBeat?.value(at: t) ?? 1
            let words = y.voice * g * g * f * f
            vocals[i+1] = vocals[i] + words
            total[i+1] = total[i] + words + y.music * h * h * f * f + m * m * (x.music * beat * beat + x.voice * v * v)
        }
        var best: Float = 0, peak = 0
        for i in 12...(n - 10) {
            let before = total[i] - total[i-10], after = total[i+10] - total[i]
            let was = vocals[i] - vocals[i-10], now = vocals[i+10] - vocals[i]
            guard now > 0.06, now > 2 * was, now > 0.4 * after else { continue }
            let rise = 10 * log10((after + 0.001) / (before + 0.001))
            if rise > best { best = rise; peak = i }
        }
        guard best > 2.5 else { return p }
        // Перед куплетом бывает короткий выкрик и вдох. Если следом идёт
        // более мощная фраза, бережём выкрик и сглаживаем сам куплет.
        let first = vocals[peak + 10] - vocals[peak]
        for i in stride(from: peak + 6, through: min(n - 10, peak + 13), by: 1) {
            let breath = vocals[i] - vocals[i - 4], phrase = vocals[i + 10] - vocals[i]
            if breath < 0.1 * first && phrase > first && vocals[i + 5] - vocals[i] > 0.3 * phrase {
                peak = i
                break
            }
        }
        let at = open + Double(peak) / 10
        let depth = gain(Double(min(3.5, (best - 1.8) * 1.15)), to: 0, 0.65...1)
        let finish = min(p.length - 0.01, at + 2.6)
        let curve = TransitionPlan.Lane(toDeck: true, param: DJ_VOICE,
            points: ease(at - 0.4, at, 1, depth) + ease(at + 0.8, finish, depth, 1))
        let times = Set(voice.points.map(\.0) + curve.points.map(\.0)).sorted()
        p.lanes[index].points = times.map { ($0, voice.value(at: $0) * curve.value(at: $0)) }
        return p
    }

    /// Во сколько раз поднять голос, чтобы он звучал с такой громкостью. Тише собственной песни не делаем.
    static func lift(_ b: MixTrack, to db: Double) -> Float { Float(pow(10, min(7, max(0, db - b.voiceLoud)) / 20)) }

    /// Попадает ли голос второго в ноты первого: 0 = попадает, 1 = фальшь. Рэпу ноты почти не важны. `k`: на сколько полутонов голос сдвинут.
    static func sourVoice(_ a: MixTrack, _ b: MixTrack, shift k: Int = 0) -> Double {
        guard b.notes.count == 12 else { return max(0, 0.7 - harmony(a.analysis, b.analysis, shift: k)) / 0.55 }
        let root = (7 * (a.analysis.camelot - 8) + 84) % 12
        let fit = [0, 2, 4, 5, 7, 9, 11].reduce(0.0) { $0 + Double(b.notes[(root + $1 - k + 12) % 12]) }
        return max(0, min(1, (0.88 - fit) / 0.25)) * max(0, min(1, (b.sung - 0.1) / 0.1))
    }

    /// На сколько полутонов сдвинуть второй трек, пока он звучит вместе с первым. Так делают диджеи, когда ноты не сходятся.
    /// Предел в полутон. Два уже слишком меняют тембр.
    static func keyShift(_ a: MixTrack, _ b: MixTrack, voice: Bool) -> Int {
        keyDistance(a, b, voice: voice, timing: false)
    }
    /// При выборе фразы учитываем и более далёкое родство. Ограничение
    /// высоты голоса не должно заставлять автомат обрезать удачный заход.
    /// На деку попадает только поправка в полутон, иначе звучит оригинал.
    private static func keyDistance(_ a: MixTrack, _ b: MixTrack, voice: Bool, timing: Bool) -> Int {
        guard a.analysis.main.confidence > 0, b.analysis.main.confidence > 0 else { return 0 }
        func cost(_ k: Int) -> Double { (voice ? sourVoice(a, b, shift: k) : 0) + (1 - harmony(a.analysis, b.analysis, shift: k)) * (voice ? 0.35 : 1) + Double(abs(k)) * 0.1 }
        return (timing ? [0, 1, -1, 2, -2] : [0, 1, -1]).min { cost($0) < cost($1) }!
    }
    static func pitch(_ k: Int) -> Float { abs(k) == 1 ? Float(pow(2, Double(k) / 12)) : 1 }
    /// Сколько секунд меняется бас: около двух с половиной, но целыми ударами.
    static func bassTurn(_ beat: Double) -> Double { max(4, min(8, (2.5 / beat).rounded())) * beat }
    /// Вступление нового может продолжаться и после границы такта.
    /// Старый бит держим лишь до первого заметного низа новой песни, в пределах хвоста.
    static func bassDelay(_ b: MixTrack, at entry: Double, tail: Double) -> Double {
        let limit = min(1.5, tail - 0.2)
        guard limit >= 0.5 else { return 0 }
        let first = stride(from: 0.0, to: limit, by: 0.1).first { b.bass(at: entry + $0) >= 0.35 } ?? limit
        return first >= 0.5 ? first : 0
    }

    /// Плавная смена баса: за две-три секунды до `t` один нарастает, другой тает, дыры между ними нет.
    /// `sharp`: ноты спорят, два баса рядом не держим, меняем разом.
    static func swell(_ t: Double, _ beat: Double, up: Bool, sharp: Bool = false) -> [(Double, Float)] {
        let wide = bassTurn(beat)
        let (start, half, end): (Float, Float, Float) = up ? (0, 0.5, 1) : (1, 0.7, 0)
        return sharp ? [(t - beat * 0.08, start), (t, end)] : [(t - wide, start), (t - wide * 0.45, half), (t, end)]
    }

    /// Во сколько обходится растяжение трека. До 3% не слышно, до 12% терпимо, если темп менять медленно.
    static func stretchCost(_ s: Double) -> Double { s <= 0.03 ? s : 0.03 + (s - 0.03) * 2.5 }

    /// Во сколько обходятся два голоса сразу. Считаем в тактах: один такт терпимо, четыре уже каша, рэп на рэп хуже пения.
    static func clashCost(_ bars: Double, rap: Bool) -> Double { min(1.6, max(0, bars - 0.5) * (rap ? 0.55 : 0.4)) }

    /// Сколько песня должна прожить. `since` = место, с которого она стала главной.
    static func dwellCost(_ a: MixTrack, since: Double, leave: Double, rate: Double, want: ClosedRange<Double>) -> Double {
        let d = (leave - since) / rate
        var cost = d < want.lowerBound ? (want.lowerBound - d) / want.lowerBound * 1.6 : max(0, d - want.upperBound) / 60 * 0.5
        // Уходить, пока не прозвучал ни один припев, нельзя: ради него песню и ставили.
        let hot = a.analysis.sections.filter { $0.kind.hot }
        let heard = hot.reduce(0) { $0 + max(0, min(leave, $1.end) - max(since, $1.start)) }
        if heard < 8, hot.contains(where: { $0.end > leave + 8 }) { cost += 0.6 }
        return cost
    }

    /// Меняем минусы с постоянной суммарной мощностью. Бас передаём
    /// отдельно вблизи удара, чтобы не складывать две бочки весь такт.
    private static func blendBeds(_ start: Double, _ end: Double, beat: Double) -> [TransitionPlan.Lane] {
        let center = (start + end) / 2
        let up = rise(start, end, 0, 1)
        let down = up.reversed().map { (start + (end - $0.0), $0.1) }
        // DJ_LOW действует и на вокал (раздел полос на 220 Гц). Пока минус
        // выключен, не вырезаем нижнюю часть голоса на целый куплет.
        let long = end - start > 6 * beat
        let lo = center - (long ? 1.7 : 0.55) * beat
        let oldLow = ease(lo, center, 1, 0) + ease(end - 0.8 * beat, end, 0, 1)
        let newLow = ease(start, start + 0.8 * beat, 1, 0) + ease(lo, center, 0, 1)
        return [
            .init(toDeck: false, param: DJ_BEAT, points: down),
            .init(toDeck: true, param: DJ_BEAT, points: up),
            .init(toDeck: false, param: DJ_LOW, points: oldLow),
            .init(toDeck: true, param: DJ_LOW, points: newLow)
        ]
    }

    /// Ограничение для ручного наложения голоса. Проверяется до разделения
    /// и по тем же меткам при построении плана, независимо от настроек автомата.
    static let vocalStretch = 0.075
    public static func replacementIssue(_ a: MixTrack, _ b: MixTrack, at: Double, into: Double, rate: Double) -> String? {
        let ga = a.replacementGrid(at: at), gb = b.replacementGrid(at: into)
        guard ga.confidence > 0.5, gb.confidence > 0.5, ga.bpm > 0, gb.bpm > 0 else { return "Неясный ритм" }
        guard rate > 0, let m = meet(ga, rate: rate, gb),
              max(abs(rate * m.a - 1), abs(m.b - 1)) <= vocalStretch + 1e-8 else { return "Темпы далеко" }
        return nil
    }

    /// Обе метки принадлежат диджею. Если наложение невозможно, не ищем
    /// другой припев. Первая строка звучит целиком, вторая входит на пятый счёт.
    private static func lineEcho(_ a: MixTrack, _ b: MixTrack, deck: Int, position: Double, rate: Double,
                                 leave: Leave, door: Door, cause: String) -> TransitionPlan? {
        guard rate > 0, leave.line > position, leave.next > leave.line, leave.next <= a.analysis.duration,
              door.sing >= 0, door.sing + 0.2 < b.analysis.duration else { return nil }
        let g = b.replacementGrid(at: door.sing)
        let step = (50...220).contains(g.bpm) ? g.beat : 0.5
        let boundary = min(leave.next, a.lineOnset(leave.next))
        let tail = a.words.last { $0.lowerBound < boundary - 0.10 && $0.upperBound > leave.line + 0.12 }
        let cut = min(boundary, (tail?.upperBound ?? boundary) + 0.055)
        let lead = min(2 * step, (cut - position) / rate - 0.25)
        guard lead >= 0.32, cut > leave.line + 0.1 else { return nil }
        let pickup = min(0.055, door.sing)
        let drop = lead + 4 * step
        let send = max(0, lead - min(step, 0.55))
        let lanes: [TransitionPlan.Lane] = [
            .init(toDeck: false, param: DJ_LOW, points: ease(0, lead - 0.06, 1, 0.12)),
            // Посыл расположен до фейдера. Закрываем до следующей строки.
            .init(toDeck: false, param: DJ_ECHO, points: [(send, 0), (send + 0.06, 0.82), (lead - 0.06, 0.82), (lead - 0.015, 0)]),
            .init(toDeck: false, param: DJ_FADER, points: ease(lead - 0.09, lead, 1, 0)),
            .init(toDeck: true, param: DJ_FADER, points: ease(drop - pickup, drop + 0.012, 0, 1))
        ]
        var p = TransitionPlan(from: deck, style: .echo, moment: .soon, exit: cut - lead * rate,
                               entry: door.sing - pickup, entryDelay: drop - pickup, length: drop + 0.2,
                               tempo: 1, tempoGlide: 0, echoTime: step, pace: rate, beat: step,
                               beatMatched: false, lanes: lanes, score: 1,
                               reasons: [cause + ". Допоёт строку, затем эхо и новая с твоей строки"])
        p.leaveOffset = lead * rate
        p.drop = drop
        p.voiceFrom = door.sing
        p.lockedBeat = door.sing
        return p
    }

    /// Первый певец поёт ровно выбранную строку уже на второй музыке.
    /// Находим место запуска минуса, отсчитывая от нужного слова второй песни.
    private static func replaceBeat(_ a: MixTrack, _ b: MixTrack, deck: Int, position: Double,
                                    rate: Double, now: Double, leave: Leave, door: Door) -> TransitionPlan? {
        guard a.stem, b.stem, rate > 0, now > 0, leave.next.isFinite, leave.line > position,
              leave.next > leave.line, leave.next <= a.analysis.duration,
              door.sing >= 0, door.sing < b.analysis.duration else { return nil }
        let first = min(leave.line, a.lineOnset(leave.line)), second = b.pickedOnset(door.sing)
        let end = min(leave.next + 0.18, a.lineOnset(leave.next))
        let ga = a.replacementGrid(at: leave.line), gb = b.replacementGrid(at: door.sing)
        guard let m = meet(ga, rate: rate, gb), m.b > 0 else { return nil }
        let pace = rate * m.a, beat = ga.beat / pace
        let change = abs(pace / now - 1), least = change < 0.002 ? 0 : max(3, change / fastPace)
        // Плавная передача до первой строки, только когда обеим декам
        // хватает разбега. Иначе сохраняем короткий вариант.
        let space = first - (8 * beat + 0.3) * pace
        let wide = harmony(a.analysis, b.analysis) < 0.9 && space >= ga.start
            && (space - position) / rate - 0.4 >= least
            && second - ((end - space) / pace + beat) * m.b >= max(0, gb.start)
        let ready = (wide ? 8.0 : 4.0) * beat + 0.3, start = first - ready * pace
        let room = (start - position) / rate - 0.4
        guard room >= least, start >= ga.start, end <= ga.end,
              end > first + 0.35 * pace, end < first + 32 * ga.beat else { return nil }
        // Вторая фраза не должна вклиниться в последнюю согласную первой.
        let stop = (end - start) / pace
        let phase = (second - gb.firstDownbeat) / m.b - (end - ga.firstDownbeat) / pace
        let delay = phase - floor(phase / beat) * beat
        let handoff = stop + (delay > beat - 0.015 ? delay - beat : delay)
        let entry = second - handoff * m.b
        guard entry >= max(0, gb.start), second + 2 * beat * m.b < min(gb.end, b.analysis.duration),
              start + (handoff + 2 * beat) * pace < a.analysis.duration else { return nil }
        let lanes: [TransitionPlan.Lane] = blendBeds(0.2, ready - 0.1, beat: beat) + [
            .init(toDeck: false, param: DJ_TEMPO, points: [(0, Float(pace))]),
            .init(toDeck: false, param: DJ_VOICE, points: ease(stop - 0.24, stop - 0.065, 1, 0)),
            .init(toDeck: true, param: DJ_VOICE, points: ease(handoff - 0.07, handoff, 0, 1)),
            .init(toDeck: false, param: DJ_FADER, points: ease(stop, handoff + beat, 1, 0))
        ]
        var p = TransitionPlan(from: deck, style: .over, moment: .soon, exit: start, entry: entry,
                               entryDelay: 0, length: handoff + 2 * beat, tempo: m.b, tempoGlide: calm(m.b - 1),
                               echoTime: beat * 0.75, pace: pace, lead: min(room, max(8, calm(change))) * rate,
                               leadLeast: least * rate, beat: beat, beatMatched: true, lanes: lanes, score: 1,
                               reasons: ["одна строка на новом бите", "затем второй голос"])
        if b.bassless(entry + ready * m.b, second - 0.12) {
            p.reasons.insert("До входа почти нет баса. Проверь другой повтор", at: 0)
        }
        p.leaveOffset = first - start
        p.voiceFrom = second
        p.lockedBeat = second
        p.drop = handoff
        return p
    }

    /// Две ручные метки. Сохраняем положение первого слога относительно удара.
    /// Музыка второй деки молчит до передачи бита, поэтому затакт не обрезается.
    private static func replaceVoice(_ a: MixTrack, _ b: MixTrack, deck: Int, position: Double,
                                     rate: Double, now: Double, leave: Leave, door: Door) -> TransitionPlan? {
        guard a.stem, b.stem, rate > 0, now > 0, leave.line > position, leave.line < a.analysis.duration,
              door.sing >= 0, door.sing < b.analysis.duration, leave.next > leave.line else { return nil }
        let first = a.lineOnset(leave.line), second = b.pickedOnset(door.sing)
        guard first < leave.next, second >= 0 else { return nil }
        let ga = a.replacementGrid(at: leave.line), gb = b.replacementGrid(at: door.sing)
        guard let m = meet(ga, rate: rate, gb), m.b > 0 else { return nil }
        let pace = rate * m.a, beat = ga.beat / pace
        // Небольшой запас до согласной даёт ядру прогреть растяжение в тишине.
        let warm = min(1.0, (first - position) / pace - 0.5)
        guard warm >= 0.35 else { return nil }
        let start = first - warm * pace
        let change = abs(pace / now - 1), room = (start - position) / rate - 0.4
        let least = change < 0.002 ? 0 : max(3, change / fastPace)
        guard room >= least, start >= ga.start - 0.1 else { return nil }

        // Ищем сильную долю нового около границы четырёх тактов. Если начала
        // слов по-разному смещены от сетки, сближаем удары, пока звучит один бит.
        let target = second + 16 * beat * m.b
        var down = gb.barTime(gb.barIndex(target))
        func oldKick(_ at: Double) -> Double {
            let time = first + (at - second) / m.b * pace
            return ga.firstDownbeat + ((time - ga.firstDownbeat) / ga.beat).rounded() * ga.beat
        }
        if oldKick(down) < first + 15.15 * ga.beat { down += gb.bar }
        // Если после первой бочки новый бас исчезает, старый держит
        // ещё один такт. Проверяем обе стороны, переносим не более раза.
        let next = down + gb.bar
        let bridgeHole = harmony(a.analysis, b.analysis) < 0.9
            && b.bassless(down + 2.1 * gb.beat, down + 3.9 * gb.beat)
            && !b.bassless(next, next + 1.8 * gb.beat)
            && !a.bassless(oldKick(down), oldKick(next))
            && oldKick(next) + 4 * ga.beat < min(ga.end, a.analysis.duration) - 0.05
            && next + max(4, 4 * beat * m.b) < min(gb.end, b.analysis.duration) - 0.05
        if bridgeHole { down = next }
        let kick = oldKick(down)
        let span = (kick - first) / pace, drop = warm + span
        let roomForEight = kick + 4 * ga.beat < min(ga.end, a.analysis.duration) - 0.05
            && down + 4 * beat * m.b < min(gb.end, b.analysis.duration) - 0.05
        let wide = roomForEight && harmony(a.analysis, b.analysis) < 0.9
        let half = wide ? 4.0 : 2.0
        let length = drop + half * beat
        guard span > 15.15 * beat, kick + 2 * ga.beat <= min(ga.end, a.analysis.duration) - 0.05,
              down + 2 * beat * m.b <= min(gb.end, b.analysis.duration) - 0.05,
              down + 4 < b.analysis.duration else { return nil }

        // Обратный отсчёт от совпавших ударов. Затакт сохраняется, а темп
        // не плавает внутри куплета. Расхождение с меткой ограничено полудолей.
        let open = drop - (down - second) / m.b
        let pre = min(open, second / m.b)
        let limit = leave.line + (leave.replace ? 0 : 0.18)
        let mute = min(open, warm, (limit - start) / pace) - 0.08
        guard mute > 0.05, open >= 0.1, abs(open - warm) <= beat / 2 + 0.001,
              second - pre * m.b >= gb.start - 0.001 else { return nil }
        let floor = a.loud(first, kick).music
        let loudest = stride(from: second, to: down, by: 1.0).map { b.loud($0, min(down, $0 + 1)).voice }.max() ?? -20
        let above = min(-13, max(-20, floor + 4))
        let level = min(gain(b.loud(second, down).voice, to: above, 0.78...1.6),
                        gain(loudest, to: above + 2.5, 0.78...1.6))
        let swap = drop - half * beat
        // Под непрерывным пением после разделения слышны остатки слов.
        // В инструментальном месте оставляем мелодию и тарелки почти целиком.
        let overlap = Float(min(1, a.vocalShare(first, kick) * 1.4))
        let lanes: [TransitionPlan.Lane] = blendBeds(swap, length, beat: beat) + [
            .init(toDeck: false, param: DJ_TEMPO, points: [(0, Float(pace))]),
            .init(toDeck: true, param: DJ_TEMPO, points: [(0, Float(m.b))]),
            .init(toDeck: false, param: DJ_VOICE, points: ease(max(0, mute - 0.2), mute, 1, 0)),
            .init(toDeck: true, param: DJ_VOICE, points: [(open - 0.065, 0), (open, level * 0.9),
                                                        (open + 0.10, level), (swap, level), (length, 1)]),
            .init(toDeck: false, param: DJ_MID, points: ease(max(0, mute - 0.25), mute, 1, 0.98 - 0.20 * overlap)),
            .init(toDeck: false, param: DJ_HIGH, points: ease(max(0, mute - 0.25), mute, 1, 1 - 0.07 * overlap)),
            .init(toDeck: false, param: DJ_FADER, points: ease(length - 0.08, length, 1, 0))
        ]
        var p = TransitionPlan(from: deck, style: .voice, moment: .soon, exit: start, entry: max(0, second - pre * m.b),
                               entryDelay: open - pre, length: length, tempo: m.b, tempoGlide: calm(m.b - 1),
                               echoTime: beat * 0.75, pace: pace, lead: min(room, max(8, calm(change))) * rate,
                               leadLeast: least * rate, beat: beat, beatMatched: true, lanes: lanes, score: 1,
                               reasons: ["вместо выбранной строчки", "сначала только новый голос", "потом его бит"])
        p.leaveOffset = open * pace
        p.voiceFrom = second
        // Подсказка о неточном тексте. Метку диджея не сдвигаем.
        if !b.words.isEmpty && !b.words.contains(where: {
            $0.upperBound > second + 0.04 && $0.lowerBound < second + 0.5
        }) {
            p.reasons.insert("У начала строки почти нет голоса. Проверь метку", at: 0)
        }
        p.lockedBeat = down
        p.drop = drop
        return p
    }

    /// Одинаковая работа для каждого номера, ответы по порядку. Главный поток держит картинку, поэтому ему помогают соседние ядра.
    /// В фоне спешить некуда: там всё идёт по одному и не отнимает ядра у музыки.
    private static func spread<T: Sendable>(_ n: Int, _ work: @Sendable (Int) -> T) -> [T] {
        guard Thread.isMainThread, n > 3 else { return (0..<n).map(work) }
        var out = [T?](repeating: nil, count: n)
        out.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let b = b
            DispatchQueue.concurrentPerform(iterations: n) { b[$0] = work($0) }
        }
        return out.map { $0! }
    }

    /// Лучший вариант для каждого момента: сейчас, после припева, в конце.
    /// `now`: темп играющей песни в эту секунду, если после прошлого сведения она ещё едет к своему.
    /// `leave`: человек выбрал строчку, после которой старый трек уходит. Тогда вариант один, а если к ней уже не успеть, ни одного.
    public static func plans(from a: MixTrack, deck: Int, position: Double, rate: Double, to b: MixTrack,
                             style forced: MixStyle? = nil, recent: [MixStyle] = [], whole: Bool = false,
                             since: Double? = nil, dwell: ClosedRange<Double> = 70...150, door: Door? = nil, leave: Leave? = nil, now: Double? = nil) -> [TransitionPlan] {
        if let leave, leave.replace {
            guard forced == .voice || forced == .over, let door, door.line,
                  !leave.melody, leave.bar == nil else { return [] }
            let issue = replacementIssue(a, b, at: leave.line, into: door.sing, rate: rate)
            if issue == nil {
                let make = forced == .over ? replaceBeat : replaceVoice
                if let p = make(a, b, deck, position, rate, now ?? rate, leave, door) { return [p] }
                guard a.stem, b.stem, leave.next < a.analysis.duration, door.sing >= 0.25 else { return [] }
            }
            guard let backup = lineEcho(a, b, deck: deck, position: position, rate: rate,
                                        leave: leave, door: door, cause: issue ?? "Мало времени для наложения") else { return [] }
            return [backup]
        }
        // «После» с двумя метками: первое слово СЛЕДУЮЩЕЙ строки — граница.
        // Не позволяем поиску ближайшего удобного такта захватить ещё полприпева.
        if forced == .voice, let leave, leave.bar == nil, !leave.melody,
           leave.next.isFinite, leave.next > leave.line, let door, door.line,
           var p = replaceVoice(a, b, deck: deck, position: position, rate: rate, now: now ?? rate,
                                leave: Leave(line: leave.next, next: a.analysis.duration), door: door) {
            p.lockedBeat = nil
            p.reasons = ["допоёт выбранную строку", "затем новый голос на старом бите"]
            return [p]
        }
        var result: [TransitionPlan] = []
        for moment in leave == nil ? MixMoment.allCases : [.soon] {
            var best: TransitionPlan?, all: [TransitionPlan] = []
            var doors = leave.map { a.marks(after: $0).filter { $0.time > position + 0.5 * rate } } ?? exits(a.analysis, moment: moment, position: position, rate: rate, ripe: since.map { $0 + dwell.lowerBound * rate })
            // На границе части певец может быть посреди слова. Тогда рядом ищем такт, где он замолчал.
            for (t, strength) in doors where leave == nil && a.unfinished(at: t).line > 0 {
                let bar = a.analysis.grid(at: t).bar, first = position + 3 * rate, last = a.analysis.duration - 1
                let near: [Double] = [1.0, -1, 2, -2, 3, 4].map { (k: Double) -> Double in t + k * bar }.filter { $0 > first && $0 < last }
                if let k = near.first(where: { a.unfinished(at: $0).line == 0 }) ?? near.first(where: { a.unfinished(at: $0).word == 0 }) { doors.append((k, strength - 0.1)) }
            }
            // Варианты друг от друга не зависят, поэтому считаются сразу на нескольких ядрах. Порядок остаётся прежним, а с ним и выбор.
            let places = doors.flatMap { d in (forced.map({ [$0] }) ?? MixStyle.own).map { (exit: d.0, strength: d.1, style: $0) } }
            let made = spread(places.count) { i -> [TransitionPlan] in
                let (exit, strength, style) = places[i]
                return build(a, b, deck: deck, exit: exit, strength: strength, style: style, moment: moment, rate: rate, position: position, whole: whole, door: door, now: now ?? rate, picked: leave != nil, automatic: forced == nil)
            }
            for (place, found) in zip(places, made) {
                for plan in found {
                    var plan = plan
                    // Одинаковые смены подряд надоедают.
                    plan.score -= (place.style == .voice || place.style == .over ? 0.04 : place.style == .loop ? 0.22 : 0.12) * Double(recent.suffix(3).count { $0 == place.style })
                    // Лучше подождать конца припева, чем оборвать его.
                    if moment == .soon { plan.score -= max(0, plan.exit - plan.leadLeast - position - 6) / rate * 0.014 }
                    if let since, moment == .afterChorus { plan.score -= dwellCost(a, since: since, leave: plan.leave, rate: rate, want: dwell) }
                    all.append(plan)
                }
            }
            // Общее слово в двух песнях: старая повторяет его кругами, и новая вступает с него же.
            if forced == nil || forced == .loop, leave == nil, door == nil, !whole {
                let last = moment == .soon ? position + 75 * rate : a.analysis.duration - 8, first = moment == .afterChorus ? (since.map { $0 + dwell.lowerBound * rate * 0.8 } ?? 0) : moment == .ending ? a.analysis.duration - 60 : 0
                for t in a.twins(with: b, after: max(first, position + 4 * rate)).filter({ $0.line < last }).prefix(6) {
                    for (exit, strength) in a.marks(after: Leave(line: t.line, next: t.next)).prefix(2) where exit > position + 3 * rate {
                        for var plan in build(a, b, deck: deck, exit: exit, strength: strength, style: .loop, moment: moment, rate: rate, position: position, door: b.analysis.door(line: t.sing), now: now ?? rate, twin: t) {
                            plan.score -= 0.22 * Double(recent.suffix(3).count { $0 == .loop })
                            if moment == .soon { plan.score -= max(0, plan.exit - plan.leadLeast - position - 6) / rate * 0.014 }
                            if let since, moment == .afterChorus { plan.score -= dwellCost(a, since: since, leave: plan.leave, rate: rate, want: dwell) }
                            all.append(plan)
                        }
                    }
                }
            }
            // Главное правило: громкость не прыгает и не проваливается. Это долгий счёт, поэтому идём от лучших и бросаем, когда остальным уже не догнать.
            let order = all.indices.sorted { all[$0].score > all[$1].score }
            for i in order {
                if let best, all[i].score <= best.score { break }
                var plan = all[i]
                let bump = bumps(plan, a, b, rate: rate)
                plan.score -= max(0, bump.up - 3) * 0.12 + max(0, bump.down - 5) * 0.06 + min(6, max(0, bump.hollow - 1)) * 0.1
                if plan.score > best?.score ?? -.infinity { best = plan }
            }
            if let best {
                let automatic = forced == nil && leave == nil && door == nil && (best.style == .voice || best.style == .smooth)
                let chosen = automatic ? steadier(best, candidates: all, order: order, a, b, rate: rate, whole: whole) : best
                let tight = chosen.tight(rate)
                var plan = door?.line == true ? tight : balanceVocals(tight, a, b, rate: rate)
                if automatic { carryBass(&plan, a, b, rate: rate) }
                // С автоматической точкой входа последнюю строку тоже соблюдаем.
                if let leave, leave.bar == nil, !leave.melody, leave.next.isFinite, a.stem,
                   plan.style == .voice || plan.style == .over {
                    let boundary = min(leave.next, a.lineOnset(leave.next))
                    let mute = (boundary - plan.exit) / (plan.pace > 0 ? plan.pace : rate) - 0.075
                    if mute < 0.04 { continue }
                    if mute <= plan.length {
                        let idx = plan.lanes.firstIndex { !$0.toDeck && $0.param == DJ_VOICE }
                        let old = idx.map { plan.lanes[$0] }
                        let fade = max(0, mute - 0.18)
                        let pts = (old?.points.filter { $0.0 < fade } ?? []) +
                            ease(fade, mute, old?.value(at: fade) ?? 1, 0).map { ($0.0, min($0.1, old?.value(at: $0.0) ?? 1)) }
                        let lane = TransitionPlan.Lane(toDeck: false, param: DJ_VOICE, points: pts)
                        if let idx { plan.lanes[idx] = lane } else { plan.lanes.append(lane) }
                    }
                }
                result.append(plan)
            }
        }
        // Выбранный руками приём для этой пары не подходит: лучше сработать другим, чем рвать музыку.
        if result.isEmpty, let forced {
            return plans(from: a, deck: deck, position: position, rate: rate, to: b, recent: recent, whole: whole, since: since, dwell: dwell, door: door, leave: leave, now: now).map {
                var p = $0
                p.reasons.insert("«\(forced.title)» тут не ляжет", at: 0)
                return p
            }
        }
        // До выбранной строчки уже не успеть: пусть решает программа.
        if result.isEmpty, leave != nil { return [] }
        guard result.isEmpty else { return result }
        // Красиво свести негде. Песня при этом могла только начаться, и рвать её нельзя: мягко сменим на границе части, а в конце у самого хвоста.
        for moment in MixMoment.allCases {
            var marks = exits(a.analysis, moment: moment, position: position, rate: rate, ripe: since.map { $0 + dwell.lowerBound * rate }).filter { $0.0 < a.analysis.duration - 7 * rate }
            if moment == .soon { marks = marks.filter { $0.0 < position + 45 * rate } }
            func cost(_ m: (Double, Double)) -> Double { let u = a.unfinished(at: m.0); return m.1 - (u.word > 0 ? 1 : u.line > 0.5 ? 0.4 : 0) - a.robbed(at: m.0) }
            guard let mark = marks.max(by: { cost($0) < cost($1) })?.0 else { continue }
            var p = quick(from: a, deck: deck, position: mark, rate: rate, to: b, door: door, soft: true)
            p.moment = moment; p.reasons = ["мягкая смена"]
            result.append(p)
        }
        // Трек почти кончился: сетка уже не поможет, просто мягко меняем.
        if result.isEmpty { result = [quick(from: a, deck: deck, position: position + 0.3, rate: rate, to: b, door: door, soft: true)] }
        return result
    }

    /// Новый трек целиком открывается к первому слову выбранной строчки, даже если оно раньше такта. Бас по-прежнему ждёт такта.
    /// Если голоса отделены, до этого слова новый молчит, а с него замолкает старый.
    private static func opened(_ lanes: [TransitionPlan.Lane], at t: Double, full: Double, beat: Double, _ a: Bool, _ b: Bool) -> [TransitionPlan.Lane] {
        // Точки дорожки обязаны идти по порядку, поэтому раньше самого начала слово не ставим.
        let t = max(0.021, t), soft = b ? min(beat, t - 0.001) : 0.02
        var out = lanes.map { l -> TransitionPlan.Lane in
            guard l.toDeck, l.param != DJ_LOW, l.param != DJ_TEMPO, l.param != DJ_KEY, t < full - 0.035 else { return l }
            // Голос отдельно: громкость самой музыки растёт своим чередом, иначе она прыгнет вместе с первым словом.
            if b, l.param == DJ_FADER { return .init(toDeck: true, param: DJ_BEAT, points: l.points) }
            return .init(toDeck: true, param: l.param, points: l.points.filter { $0.0 < t - soft } + [(t - soft, l.value(at: t - soft)), (t, l.value(at: full + 0.001))] + l.points.filter { $0.0 > full })
        }
        if b { out.append(.init(toDeck: true, param: DJ_VOICE, points: [(0, 0), (t - 0.02, 0), (t, 1)])) }
        if a { out.append(.init(toDeck: false, param: DJ_VOICE, points: [(0, 1), (t - 0.02, 1), (t + 0.05, 0)])) }
        return out
    }

    /// Музыка старого уходит как задумано, а голос остаётся, пока певец не закончит слово. `at` = где кончается музыка, `late` = сколько ему ещё петь.
    private static func sungOut(_ lanes: [TransitionPlan.Lane], at: Double, late: Double) -> [TransitionPlan.Lane] {
        typealias L = TransitionPlan.Lane
        var out: [L] = []
        for l in lanes {
            guard !l.toDeck, l.param == DJ_FADER || l.param == DJ_MID || l.param == DJ_HIGH || l.param == DJ_FILTER || l.param == DJ_ECHO else { out.append(l); continue }
            if l.param == DJ_FADER {
                out.append(L(toDeck: false, param: DJ_BEAT, points: l.points))
                out.append(L(toDeck: false, param: DJ_FADER, points: [(at + late, 1), (at + late + 0.12, 0)]))
                continue
            }
            let kept = l.points.filter { $0.0 < at - 0.01 }
            guard let last = kept.last else { continue }
            out.append(L(toDeck: false, param: l.param, points: l.param == DJ_ECHO ? kept + [(at + late, last.1), (at + late + 0.05, 0)] : kept))
        }
        return out
    }

    /// Кнопка паники: через мгновение и коротко.
    public static func quick(from a: MixTrack?, deck: Int, position: Double, rate: Double, to b: MixTrack?, door: Door? = nil, soft: Bool = false) -> TransitionPlan {
        let left = a.map { ($0.analysis.duration - position) / rate } ?? 60
        let length = min(soft ? 6 : 2.5, max(0.4, left - 0.1))
        // Если выбранная строчка начинается до сильной доли, её первое слово
        // и момент смены бита — две разные отметки даже при быстрой смене.
        let pickup = door.flatMap { $0.line && $0.sing < $0.bar ? $0.sing : nil }
        // Не паника, просто песня уже кончается: новый успевает подкрасться к своей строчке.
        if soft, let door, case let lead = min(4, door.sing, left - 1.2), lead > 1.5 {
            let D = lead + max(0, door.bar - door.sing), length = D + 1
            var lanes: [TransitionPlan.Lane] = [
                .init(toDeck: false, param: DJ_FADER, points: ease(lead * 0.3, length, 1, 0)),
                .init(toDeck: false, param: DJ_LOW, points: [(lead - 0.5, 1), (lead, 0)]),
                .init(toDeck: true, param: DJ_FADER, points: rise(0, lead, 0, 1)),
                .init(toDeck: true, param: DJ_LOW, points: [(lead - 0.5, 0), (lead, 1)]),
            ]
            if b?.stem == true { lanes.append(.init(toDeck: true, param: DJ_VOICE, points: [(lead - 0.05, 0), (lead - 0.01, 1)])) }
            return TransitionPlan(
                from: deck, style: .smooth, moment: .soon, exit: position, entry: door.sing - lead, entryDelay: 0, length: length,
                tempo: 1, tempoGlide: 0, echoTime: 0.375, beat: b?.analysis.main.beat ?? 0.5, beatMatched: false,
                lanes: lanes, score: 0, reasons: ["Быстрая смена"], drop: D, leaveOffset: D * rate, voiceFrom: pickup)
        }
        if let door {
            // Место выбрал человек: новый врывается сразу в полный голос с первого слова, старый быстро уходит ему под ноги.
            let entry = max(0, min(door.bar, door.sing) - 0.03), D = max(0.04, door.bar - entry), length = max(D + 0.6, min(1.2, left - 0.1))
            return TransitionPlan(
                from: deck, style: .smooth, moment: .soon, exit: position, entry: entry, entryDelay: 0, length: length,
                tempo: 1, tempoGlide: 0, echoTime: 0.375, beat: b?.analysis.main.beat ?? 0.5, beatMatched: false,
                lanes: [
                    .init(toDeck: false, param: DJ_FADER, points: [(0, 1), (0.03, 0.4), (D + 0.05, 0.25), (length, 0)]),
                    .init(toDeck: false, param: DJ_LOW, points: [(0, 1), (0.03, 0)]),
                    .init(toDeck: true, param: DJ_FADER, points: [(0, 0), (0.02, 1)]),
                ],
                score: 0, reasons: ["Быстрая смена"], drop: door.bar - entry, leaveOffset: D * rate, voiceFrom: pickup)
        }
        let entry = max(0, b?.analysis.firstDownbeat ?? 0)
        return TransitionPlan(
            from: deck, style: .smooth, moment: .soon, exit: position, entry: entry, entryDelay: 0, length: length,
            tempo: 1, tempoGlide: 0, echoTime: 0.375, beat: b?.analysis.main.beat ?? 0.5, beatMatched: false,
            lanes: [
                .init(toDeck: false, param: DJ_FADER, points: [(0, 1), (length * 0.5, 0.75), (length, 0)]),
                .init(toDeck: true, param: DJ_FADER, points: [(0, 0), (length * 0.5, 0.75), (length, 1)]),
            ],
            score: 0, reasons: ["Быстрая смена"], drop: length * 0.5, leaveOffset: length * 0.5 * rate)
    }

    /// `ripe`: с этого места песня отыграла своё. Если припевов дальше нет, подойдёт и граница любой другой части.
    static func exits(_ a: TrackAnalysis, moment: MixMoment, position: Double, rate: Double, ripe: Double? = nil) -> [(Double, Double)] {
        let earliest = position + 3 * rate
        // Границы частей сильные, каждые 4 такта от них слабее.
        var marks: [(time: Double, strength: Double, chorusEnd: Bool)] = []
        for (i, s) in a.sections.enumerated() {
            let g = a.grid(at: s.start)
            let startBar = g.barIndex(max(s.start, g.firstDownbeat)), endBar = g.barIndex(s.end)
            var b = startBar
            while b < endBar {
                let t = g.barTime(b)
                let edge = b == startBar
                let afterChorus = edge && i > 0 && a.sections[i - 1].kind.hot && !s.kind.hot
                marks.append((t, edge ? 1 : (b - startBar) % 8 == 0 ? 0.6 : 0.4, afterChorus))
                b += 4
            }
        }
        marks = marks.filter { $0.time > earliest && $0.time < a.duration - 1 }
        switch moment {
        case .soon:
            return marks.filter { $0.time < position + 75 * rate }.map { ($0.time, $0.strength) }
        case .afterChorus:
            return marks.filter(\.chorusEnd).prefix(4).enumerated().map { ($1.time, 1.1 - 0.2 * Double($0)) }
                + (ripe.map { r in marks.filter { $0.time >= r && !$0.chorusEnd && $0.strength == 1 }.prefix(4).map { ($0.time, 0.75) } } ?? [])
        case .ending:
            return marks.filter { $0.time > a.duration - 45 }.map { ($0.time, $0.strength) }
        }
    }

    /// `mark` = место уходящего трека, где он отдаёт главную роль: граница фразы, лучше всего конец припева.
    static func build(_ a: MixTrack, _ b: MixTrack, deck: Int, exit mark: Double, strength: Double, style: MixStyle,
                      moment: MixMoment, rate: Double, position: Double, whole: Bool = false, door chosen: Door? = nil, now: Double? = nil, picked byHand: Bool = false, twin: Twin? = nil, automatic: Bool = false) -> [TransitionPlan] {
        typealias L = TransitionPlan.Lane
        let A = a.analysis, B = b.analysis, gridA = A.grid(at: mark - 1)
        let harmony = harmony(A, B), pa = a.profile, pb = b.profile
        // Ровная бочка с обеих сторон любит длинное сведение, рэп короткое.
        let steady = pa.dance && pb.dance, rap = pa.pulse < 0.75 && pb.pulse < 0.75
        // Мелодии в чужих тональностях вместе звучат фальшиво: от нового до припева оставляем только тарелочки.
        let sour = harmony < 0.5
        func distance(_ old: MixTrack, _ new: MixTrack, voice: Bool) -> Int {
            keyDistance(old, new, voice: voice, timing: automatic)
        }
        let key = distance(a, b, voice: true)
        var out: [TransitionPlan] = []
        let now = now ?? rate

        /// Разгон или торможение до общего темпа перед сведением: `long` сколько секунд песни на него есть, `least` сколько нужно самое малое.
        /// nil = не успеваем, смена темпа была бы слышна. `cost`: торопимся.
        func approach(_ to: Double, before start: Double) -> (long: Double, least: Double, cost: Double)? {
            let change = to / now - 1, room = start - position - 0.4 * rate
            guard abs(change) >= 0.002 else { return (max(0, min(8, room)), 0, 0) }
            let ideal = calm(change), least = max(3, abs(change) / fastPace), got = min(ideal, room / rate)
            guard got >= least else { return nil }
            return (got * rate, least * rate, (1 - got / ideal) * min(0.35, abs(change) * 6))
        }

        /// Общая оценка: не обрываем припев и строчку, новый трек вступает на подъёме.
        /// `sung`: до какого места старого трека слышен его певец. `soft`: он тонет в эхе, а не обрывается.
        func finish(_ plan: TransitionPlan, handover: Double, aEnd: Double, bonus: Double, sung: Double? = nil, soft: Bool = false, hush: Double? = nil, open: Double? = nil) {
            var p = plan
            // Прошлое сведение ещё не отпустило темп: этот приём ждёт его там, где и планировал.
            if p.pace == 0, abs(now / rate - 1) > 0.002 {
                guard let go = approach(rate, before: p.exit) else { return }
                (p.pace, p.lead, p.leadLeast) = (rate, go.long, go.least)
            }
            let old = p.pace > 0 ? p.pace : rate
            /// Насколько громко эту песню оставляют остальные ручки: общая громкость и середина, где живёт голос.
            func other(_ to: Bool, _ t: Double) -> Float { p.lanes.lazy.filter { $0.toDeck == to && ($0.param == DJ_FADER || $0.param == DJ_MID) }.reduce(1) { $0 * $1.value(at: t) } }
            // Старый певец молчит, как только допел свою строчку, новый молчит до своей. Иначе проскакивают обрывки соседних строчек.
            if a.stem, let hush, !p.lanes.contains(where: { !$0.toDeck && $0.param == DJ_VOICE }) { 
                let hard: [(Double, Float)] = [(hush, 1), (hush + 0.08, 0)]
                p.lanes.append(L(toDeck: false, param: DJ_VOICE, points: style == .smooth ? melt(max(0.2, (a.lastWord(before: p.exit + hush * old) - p.exit) / old), under: { other(false, $0) }) : hard))
            }
            if b.stem, let open, !p.lanes.contains(where: { $0.toDeck && $0.param == DJ_VOICE }) { 
                let hard: [(Double, Float)] = [(max(0.01, open - 0.05), 0), (max(0.03, open - 0.01), 1)]
                let voice = p.entryDelay + (b.firstWord(after: p.entry + (open - p.entryDelay) * p.tempo, within: 5) - p.entry) / p.tempo
                // Новому голосу нужно время вырасти. Старой песни к этому мигу уже не слышно, она просто доезжает в тишине.
                if style == .smooth { p.length = max(p.length, min(voice + blooms, most + p.entryDelay, (A.duration - p.exit) / old - 0.05)) }
                p.lanes.append(L(toDeck: true, param: DJ_VOICE, points: style == .smooth ? bloom(voice - 0.03, until: p.length - 0.02, picked: chosen?.line == true, under: { other(true, $0) }) : hard))
            }
            guard p.exit - p.leadLeast > position + 0.35, aEnd <= A.duration + 0.05, p.entry >= 0, p.entry < B.duration - 20 else { return }
            var score = strength * 0.5 + bonus
            let cut = a.robbed(at: handover)
            // Общее слово сам припев и подхватывает, поэтому уйти из него не так обидно.
            score -= cut * (twin == nil ? 1.7 : 0.5)
            // Перебивать припев вторым треком тоже не стоит, но это терпимо.
            if style != .over { score -= a.singShare(p.exit, handover - 1) * min(1, (handover - p.exit) / 16) * 0.35 }
            // Обрыв посреди слова слышат все, посреди строчки многие.
            let rest = a.unfinished(at: sung ?? handover)
            if rest.word > 0 { score -= soft ? 0.7 : 1.1 } else if rest.line > 0.5 { score -= 0.25 }
            if cut < 0.05, a.singShare(handover - 6, handover - 1) > 0.6 { p.reasons.insert("допоём припев", at: 0); score += 0.25 }
            // Певец закончил и замолчал: тут песню отпустить легче всего.
            if cut < 0.2, a.voice(handover - gridA.bar * 2, handover) > 0.3, a.voice(handover + 0.2, handover + gridA.bar * 1.5) < 0.1 { score += 0.15 }
            let after = b.energy(at: p.entry + max(0, p.drop - p.entryDelay) * p.tempo + 0.5), before = a.energy(at: handover - gridA.bar)
            score += max(-0.4, min(0.25, (after - before) * 0.6))
            // Громкое место сменилось тихим: танцпол проваливается, даже если это припев.
            if after < 0.4, before > 0.5 { score -= 0.3 }
            // Старая песня уже почти стихла: менять её тут значит слушать тишину. Уходить надо раньше.
            if a.hollow(handover - gridA.beat * 2, handover) { score -= 0.4 }
            // Если вступить под конец, новой песни почти не останется: её тут же придётся менять.
            if chosen == nil { score -= max(0, 85 - (B.duration - p.arrive)) / 85 * 0.7 }
            p.score = score
            p.leaveOffset = handover - p.exit
            // Всё, что приходится раньше начала сведения, сводим в его первую точку.
            for i in p.lanes.indices where (p.lanes[i].points.first?.0 ?? 0) < 0 {
                let l = p.lanes[i]; p.lanes[i].points = [(0, l.value(at: 0))] + l.points.filter { $0.0 > 0 }
            }
            out.append(p)
        }

        // Куда целимся во втором треке: припевы, а если их не нашли, самое громкое место.
        var targets = B.sections.filter { $0.kind.hot && $0.start < B.duration * 0.65 }
            .sorted { $0.energy > $1.energy }.map(\.start)
        if targets.isEmpty, let loud = B.sections.filter({ $0.start < B.duration * 0.6 }).max(by: { $0.energy < $1.energy }) { targets = [loud.start] }
        let top = max(0, B.firstDownbeat)
        // «Песни целиком»: следующий трек играет с самого начала.
        if whole { targets = [] }
        // Человек сам выбрал, откуда вступить: другие места не рассматриваем.
        if let chosen { targets = [chosen.bar] }
        let cues = chosen.map { [(bar: $0.bar, sing: $0.sing, hook: false)] } ?? (whole ? [] : b.wordCues), whole = whole && chosen == nil
        /// Припев часто начинают петь чуть раньше сильной доли. Без этого затакта пропадает первое слово.
        func sung(_ bar: Double) -> Double {
            if let chosen, chosen.line { return min(bar, chosen.sing) }
            let w = B.grid(at: bar + 0.1).bar * 0.4
            return (b.singalong + b.vocals).map(\.lowerBound).filter { $0 < bar - 0.03 && $0 > bar - w }.min() ?? bar
        }
        /// Первый звук строчки, с которой новый начинает петь у этого места. Всё, что он пел раньше, слышать не должны.
        func opening(_ bar: Double) -> Double {
            if let chosen, chosen.line { return chosen.sing }
            let beat = B.grid(at: bar + 0.1).beat
            return b.phrase(from: bar, pickup: max(beat * 1.6, b.pickup(at: bar) + 0.02), until: bar + beat * 8).map(b.onset(near:)) ?? bar
        }
        /// Успевает ли новый спеть что-то лишнее, пока он ещё только подкрадывается.
        /// Сколько музыки без слов у старого там, где он отдаёт главную роль: от последнего слова до следующего или до конца песни.
        let calmA: Double = {
            guard !a.vocals.isEmpty else { return 8 }
            let end = a.vocals.lazy.filter { $0.lowerBound < mark + 0.3 }.map(\.upperBound).max() ?? 0
            return max(0, (a.vocals.lazy.map(\.lowerBound).filter { $0 > max(end - 0.1, mark - 0.3) }.min() ?? A.duration) - end) / rate
        }()
        /// Сколько секунд сводить, если новый запоёт в `sing`: место у старого плюс проигрыш перед этими словами.
        func want(_ sing: Double, near: Double) -> Double {
            guard !b.vocals.isEmpty else { return span(calmA + 8, near: near) }
            let first = b.vocals.lazy.map(\.lowerBound).filter { $0 > sing - 0.6 }.min() ?? sing
            return span(calmA + max(0, first - (b.vocals.lazy.map(\.upperBound).filter { $0 < first }.max() ?? 0)), near: near)
        }
        func chatter(_ from: Double, _ sing: Double) -> Bool { b.words.isEmpty ? b.vocalShare(max(0, from), sing - 0.1) > 0.1 : b.words.contains { $0.upperBound > from + 0.2 && $0.upperBound < sing - 0.2 } }
        /// Цена за то, что старый перед сменой долго играет без баса: сведение там звучит пусто.
        func empty(_ from: Double, _ to: Double) -> Double { to - from < 1 ? 0 : max(0, 0.6 - a.bass(from, to)) * 0.8 }
        /// Темпы достаточно близки, чтобы наложить треки без слышного растяжения.
        func near(_ g: TrackAnalysis.Grid) -> Bool { meet(gridA, rate: rate, g).map { max(abs($0.a - 1), abs($0.b - 1)) <= 0.06 } ?? false }
        func dance(_ v: Double) -> [Double] { [v, v * 2, v / 2].filter { $0 >= 74 && $0 <= 165 } }
        /// Самые близкие танцевальные темпы двух треков и расстояние между ними.
        func tempos(_ x0: Double, _ y0: Double) -> (from: Double, to: Double, near: Double) {
            var r = (x0, y0, Double.infinity)
            for x in dance(x0) { for y in dance(y0) { let n = abs(log(x / y)) + abs(log(x / 118)) * 0.1; if n < r.2 { r = (x, y, n) } } }
            return r
        }

        if style == .voice {
            // Лучший приём: бит первого играет дальше, но поёт уже второй. Через восемь секунд к голосу плавно приходит его собственный бит.
            // Второй при этом не прерывается ни на миг, поэтому стыка не слышно.
            guard b.stem, !whole else { return [] }
            let picked = chosen?.line == true
            for beats in [16.0, 24, 12, 8, 32] {
                /// Место второго, где вступает его бит. Лучше всего, когда поют сразу припев.
                func after(_ bar: Double) -> Double { bar + beats * B.grid(at: bar + 0.1).beat }
                var doors: [(Double, Double)] = []
                if let chosen { doors = [(after(chosen.bar), 0.35)] } else {
                    doors = targets.prefix(3).map { (after($0), 0.35) } + cues.map { (after($0.bar), $0.hook ? 0.35 : 0.1) }
                }
                for (door, bonus) in doors {
                    let gridB = B.grid(at: door - 1)
                    guard let m = meet(gridA, rate: rate, gridB) else { continue }
                    let beat = gridA.beat / (rate * m.a), from = door - beats * beat * m.b
                    guard beats * beat >= 5.6, beats * beat <= 15, from >= gridB.start - 0.1, door + 16 * gridB.beat <= gridB.end + 0.1, chosen != nil || door < B.duration * 0.7,
                          b.vocalShare(from, door) > (chosen == nil ? 0.5 : 0.25) else { continue }
                    // Певец первого может дотягивать строчку чуть дольше фразы. Даём ему закончить, второй начинает сразу после.
                    guard let over = a.closing(at: mark, within: gridA.beat * 6) else { continue }
                    let gap = over / (rate * m.a) * m.b
                    // Припев начинают петь раньше удара: старый к этому мигу должен уже молчать, иначе споют хором.
                    let early = picked ? 0 : b.pickup(at: from)
                    guard early == 0 || (gap < 0.1 && a.voice(mark - early / m.b * rate * m.a, mark) < 0.2) else { continue }
                    guard let first = picked ? chosen!.sing : b.phrase(from: from + gap, pickup: gap > 0.1 ? gridB.beat * 0.5 : max(gridB.beat * 1.6, early + 0.02), until: door) else { continue }
                    let sing = b.onset(near: first), heard = (door - sing) / m.b
                    // Мелодия голоса должна попадать в ноты первого трека. Прятать ради этого середину первого нельзя:
                    // вместе с мелодией пропадают и барабаны. Сдвиг допускается только в пределах полутона.
                    let sour = sourVoice(a, b, shift: key), near = Planner.harmony(A, B, shift: key)
                    let want = want(sing, near: near)
                    guard heard >= 6, heard <= 10.5, sour <= 0.35 else { continue }
                    // Сначала под концовку старого тихо подкрадывается музыка нового, и только потом его голос.
                    let tail = mark + (beats + 8) * gridA.beat <= gridA.end && near >= 0.5 && want >= 12 ? 8.0 : 4
                    let brief = [4.0, 8, 12].first { $0 * beat >= sneakIn - 0.15 } ?? 16
                    guard brief * beat + heard + tail * beat <= most else { continue }
                    // Чем дольше музыка нового живёт под старой, тем незаметнее смена. Не успеваем или места мало: подкрадывается коротко.
                    let long = [8.0, 12, 16, 24].filter { $0 > brief && ($0 + tail) * beat + heard <= most }.min { abs(($0 + tail) * beat + heard - want) < abs(($1 + tail) * beat + heard - want) }
                    for run in [brief] + (long.map { [$0] } ?? []) {
                        let D = (run + beats) * beat, length = D + tail * beat, open = D - heard
                        let start = mark - run * gridA.beat, aEnd = mark + (beats + tail) * gridA.beat
                        // У первого весь этот кусок должен быть бит, иначе петь не на чем.
                        let drums = stride(from: 0.0, to: beats, by: 4).map { a.bass(mark + $0 * gridA.beat, mark + ($0 + 4) * gridA.beat) }.min() ?? 0
                        let rival = a.voice(mark, mark + beats * gridA.beat)
                        guard start >= gridA.start - 0.1, aEnd <= gridA.end + 0.1, drums > 0.5, a.stem || rival < 0.1 else { continue }
                        guard let go = approach(rate * m.a, before: start) else { continue }
                        let lead = min(open - 0.02, max(sneakIn, run * beat - 0.1), sing / m.b - 0.01)
                        guard lead > 0.05 else { continue }
                        let entry = max(0, sing - max(0.1, lead) * m.b), delay = D - (door - entry) / m.b
                        guard delay >= 0 else { continue }
                        let done = run * beat + over / (rate * m.a)
                        // Пока поёт новый, играет бит старого. Без своего певца старая песня заметно тише, поэтому её музыку чуть поднимаем.
                        let floor = a.loud(mark, mark + beats * gridA.beat).music, lift = gain(floor, to: a.loud(0, A.duration).music + 1, 1...1.6)
                        let bed = floor + 20 * log10(Double(lift)) - 1, above = max(-20, bed + 5)
                        // Голос громче бита, но самая громкая фраза не должна выстрелить: усиление считаем и по ней тоже.
                        let shout = stride(from: sing, to: door, by: 1.0).map { b.loud($0, min(door, $0 + 1)).voice }.max() ?? -20
                        let loud = min(gain(b.loud(sing, door).voice, to: above, 0.7...2), gain(shout, to: above + 2.5, 0.7...2))
                        // До своих слов новый подкрадывается ровно настолько, чтобы его было слышно под старым, как бы тихо ни было это место в его песне.
                        let sneak = gain(b.loud(entry, sing).music, to: a.loud(mark - run * gridA.beat, mark).music - (near >= 0.5 ? 5 : 9), 0.35...1)
                        // Под словами от него слышен только голос: свой бит ждёт глубоко внизу. Меряем по самому громкому месту, иначе вылезет припев.
                        let peak = stride(from: sing, to: door, by: 1.0).map { b.loud($0, min(door, $0 + 1)).music }.max() ?? -20
                        let under = min(sneak, gain(peak, to: bed - (near >= 0.5 ? 14 : 20), 0...1))
                        // Где музыка нового из тихой подложки начинает превращаться в главную.
                        let grow = max(open + beat * 2, D - 3.4), swapWide = near < 0.5
                        // Начало у неё совсем тихое, а подход короткий: до первых слов её бы никто не услышал.
                        let faint = lead > 6 ? 0 : max(0, a.loud(mark - run * gridA.beat, mark).music - 8 - b.loud(entry, sing).music)
                        var voice = L(toDeck: true, param: DJ_VOICE, points: bloom(open - 0.03, loud, until: D - beat, picked: picked))
                        var mid = L(toDeck: false, param: DJ_MID, points: ease(max(0, open - beat * 2), open + beat, 1, 0.88))
                        let backing = L(toDeck: false, param: DJ_BEAT, points: ease(max(0, done - melts), done, 1, lift))
                        if !picked {
                            makeRoomForVoice(a, b, start: start, sing: sing, pace: rate * m.a, tempo: m.b,
                                             open: open, beat: beat, voice: &voice, mid: &mid, backing: backing)
                        }
                        voice.points += [(D - beat * 0.99, loud), (D + beat * 2, 1)]
                        var lanes: [L] = [
                            L(toDeck: true, param: DJ_BEAT, points: rise(open - lead, open - lead * 0.15, 0, sneak) + ease(max(open - 0.5, open - lead * 0.15 + 0.01), open + 0.3, sneak, under) + ease(grow, D, under, 1)),
                            // Голос заметно громче бита, а когда приходит своя музыка, встаёт на своё место в песне.
                            voice,
                            L(toDeck: true, param: DJ_LOW, points: swell(D, beat, up: true, sharp: swapWide)),
                            // Бас и бочка старого остаются как были, а середина чуть уступает место словам.
                            mid, backing,
                            L(toDeck: false, param: DJ_LOW, points: swell(D, beat, up: false, sharp: swapWide)),
                            L(toDeck: false, param: DJ_FADER, points: ease(D - beat * 4, length, 1, 0)),
                        ]
                        // Старый певец замолкает ровно там, где допел: следующая его строчка начаться не должна.
                        if a.stem { lanes.append(L(toDeck: false, param: DJ_VOICE, points: melt(max(0.2, done - (mark + over - a.lastWord(before: mark + over)) / (rate * m.a))))) }
                        lanes.append(L(toDeck: false, param: DJ_TEMPO, points: [(0, Float(rate * m.a))]))
                        var extra = 1.2 + bonus - max(0, -21 - b.voiceLoud) * 0.05
                        if key != 0 {
                            // Свою высоту голос возвращает на вдохе рядом со сменой: вся музыка меняется в тот же миг, и перехода не слышно.
                            let calm = b.breath(near: door, within: gridB.beat * 1.5), t = D + ((calm ?? door) - door) / m.b
                            if abs(key) == 1 {
                                lanes.append(L(toDeck: true, param: DJ_KEY, points: [(t - 0.012, pitch(key)), (t + 0.012, 1)]))
                            }
                            extra -= Double(abs(key)) * 0.06 + (calm == nil ? 0.15 : 0)
                        }
                        extra -= sour * 0.35 + stretchCost(max(abs(rate * m.a - 1), abs(m.b - 1))) + max(0, 0.8 - drums) * 0.8 + (a.stem ? rival * 0.1 : 0)
                        extra -= abs(heard - min(9.5, max(8.5, want * 0.55))) * 0.03 + misfit(lead + heard + tail * beat, want, brief: 12) + max(0, sneakIn - lead) * 0.1 + min(0.3, faint * 0.04) + min(0.6, max(0, a.loud(0, A.duration).music - 2 - floor) * 0.12) + empty(start, mark) + (sing > from + gridB.beat * 1.7 ? 0.15 : 0)
                        var plan = TransitionPlan(
                            from: deck, style: .voice, moment: moment, exit: start, entry: entry, entryDelay: delay, length: length,
                            tempo: m.b, tempoGlide: calm(m.b - 1), echoTime: beat * 0.75, beat: beat, beatMatched: true, lanes: lanes, score: 0,
                            reasons: ["бит старого, голос нового", bonus == 0.35 && chosen == nil ? "поёт сразу припев" : "потом вступает его бит"])
                        plan.drop = D
                        plan.voiceFrom = sing
                        (plan.pace, plan.lead, plan.leadLeast) = (rate * m.a, go.long, go.least)
                        extra -= go.cost
                        finish(plan, handover: mark + over, aEnd: aEnd, bonus: extra, sung: mark + over)
                    }
                }
            }
            return out
        }

        /// Места второго трека, перед которыми `beats` ударов звучит его бит, а голоса нет или его можно убрать.
        /// `sing`: с какого звука открывать его голос.
        func beds(_ beats: Double) -> [(door: Double, sing: Double, grid: TrackAnalysis.Grid, bonus: Double, hot: Bool)] {
            var places: [(Double, Double, Bool)] = []
            if let chosen { places = [(chosen.bar, 0.3, false)] } else {
                places = targets.prefix(3).map { ($0, 0.3, true) } + cues.map { ($0.bar, 0.2, $0.hook) }
                // Если перед припевом пусто, под старый голос годится бит самого припева: его певца мы на это время убираем.
                places += targets.prefix(2).map { ($0 + beats * B.grid(at: $0 + 0.1).beat, 0.12, false) }
                places += B.sections.filter { !$0.kind.hot && $0.start > 8 && $0.start < B.duration * 0.5 }.prefix(4).map { ($0.start, 0.1, false) }
                // У многих песен разбор видит одну длинную часть. Тогда годится любое начало фразы, где поют новую строчку.
                let g = B.grid(at: 1), eight = g.beat * 32
                places += stride(from: top + eight, to: min(B.duration * 0.55, g.end), by: eight).prefix(6).map { ($0, 0.05, false) }
            }
            var out: [(door: Double, sing: Double, grid: TrackAnalysis.Grid, bonus: Double, hot: Bool)] = []
            for (door, bonus, hot) in places where !out.contains(where: { abs($0.door - door) < 0.5 }) {
                let g = B.grid(at: door - 1), from = door - beats * g.beat
                guard g.confidence > 0.5, from >= g.start - 0.05, from >= 0, door + 16 * g.beat <= g.end + 0.1, chosen != nil || door < B.duration * 0.7 else { continue }
                let beat = stride(from: 0.0, to: beats, by: 8).map { b.bass(from + $0 * g.beat, from + ($0 + 8) * g.beat) }.min() ?? 0
                let full = stride(from: 0.0, to: beats, by: 16).map { b.energy(at: from + $0 * g.beat + 0.1) }.min() ?? 0
                // Повторяя общее слово, старая песня держит и свою музыку, поэтому бит нового под ним не обязателен.
                guard twin != nil || (beat > 0.6 && full > 0.35), b.stem || b.voice(from, door) < 0.06 else { continue }
                let sing = chosen.map { $0.line ? $0.sing : $0.bar } ?? min(door, b.phrase(from: door, pickup: max(g.beat * 1.6, b.pickup(at: door) + 0.02), until: door + 0.1) ?? door)
                out.append((door, sing, g, bonus - max(0, 0.9 - beat) * 0.5, hot))
            }
            return out
        }

        if style == .over {
            // Обратный «Голосу на бит»: музыка под певцом незаметно меняется на новую, а он допевает свою фразу уже поверх неё.
            guard a.stem, !whole, a.words.contains(where: { $0.upperBound > mark - 8 && $0.lowerBound < mark }) else { return [] }
            // Тональный интервал для поиска фразы и разрешённый сдвиг на деке проверяем отдельно.
            let into = distance(a, b, voice: false)
            // Без явного конфликта нот сохраняем тембр уходящего певца.
            let back = sourVoice(b, a, shift: 0) <= 0.2 ? 0 : distance(b, a, voice: true)
            for (run, sings) in [(16.0, 16.0), (8, 16), (16, 8), (8, 8), (16, 32), (24, 16), (32, 16)] {
                for bed in beds(run + sings) {
                    guard let m = meet(gridA, rate: rate, bed.grid) else { continue }
                    let beat = gridA.beat / (rate * m.a)
                    guard let over = a.closing(at: mark, within: gridA.beat * 4) else { continue }
                    let late = over / (rate * m.a)
                    guard (run + sings) * beat >= least + 0.3, (run + sings) * beat + late + 2 * beat <= most else { continue }
                    // Музыка старого стихла раньше: новый бит входит сразу за ней, а не ждёт своего удара в пустоте.
                    var swap = run
                    while swap > 4, a.bass(mark - (run + sings - swap + 4) * gridA.beat, mark - sings * gridA.beat) < 0.5 { swap -= 4 }
                    // S = бас и музыка сменились, K = новый трек начинает свою часть, E = старый певец закончил.
                    let S = swap * beat, K = (run + sings) * beat, E = K + late
                    let hole = max(0.6 - a.bass(mark - (run + sings) * gridA.beat - 8 * gridA.beat, mark - (run + sings - swap) * gridA.beat), 0)
                    let start = mark - (run + sings) * gridA.beat, aEnd = mark + over + 2 * gridA.beat
                    guard let go = approach(rate * m.a, before: start), start >= gridA.start - 0.1, aEnd <= A.duration else { continue }
                    let singing = a.vocalShare(mark - sings * gridA.beat, mark), sour = sourVoice(b, a, shift: back)
                    guard singing > 0.45, sour <= 0.35 else { continue }
                    if chosen == nil, case let early = bed.door - bed.sing, early > bed.grid.beat * 1.7, a.voice(mark - early / m.b * rate * m.a, mark) > 0.2 { continue }
                    // Новый певец ждёт, пока закончит старый. Строчку, которую выбрал человек, задерживать нельзя.
                    var open = K - (bed.door - bed.sing) / m.b - 0.03
                    if late > beat * 0.5, open < E - beat * 0.5 {
                        guard chosen?.line != true, b.stem, let next = b.phrase(from: bed.door + late * m.b, pickup: bed.grid.beat * 0.5, until: bed.door + bed.grid.beat * 12) else { continue }
                        open = K + (next - bed.door) / m.b - 0.03
                    }
                    // Новому голосу нужно время вырасти. Старый к этому мигу уже молчит.
                    let voice = K + (b.firstWord(after: bed.door + (open - K) * m.b, within: 5) - bed.door) / m.b, sung = E - (mark + over - a.lastWord(before: mark + over)) / (rate * m.a)
                    let length = max(E + 2 * beat, min(voice + blooms, (A.duration - mark) / (rate * m.a) + K - 0.05, most))
                    let entry = bed.door - (run + sings) * beat * m.b, gone = S + min(sings / 2, 8) * beat
                    // Перед этим местом у нового трека слишком мало музыки: иначе он вступил бы не там, где просили.
                    guard entry > -0.005 else { continue }
                    // Мелодии спорят: музыки не держим вместе, вторая до смены баса звучит только тарелочками.
                    let clash = Planner.harmony(A, B, shift: into) < 0.5, half = swap * beat * 0.5, room = want(bed.sing, near: clash ? 0 : 1)
                    // Старый голос звучит чуть громче нового бита, сколько бы тот ни весил.
                    let over8 = gain(a.loud(mark - sings * gridA.beat, mark).voice, to: max(-21, b.loud(bed.door - sings * bed.grid.beat, bed.door).music + 4), 0.6...1.6)
                    // Голос выходит вперёд вместе со сменой музыки, но так, чтобы потом успеть растаять.
                    let top = max(beat * 6, min(S + beat * 4, sung - 2.2))
                    var mids: [(Double, Float)] = [(0, Float(0.5)), (S, Float(1))]
                    if clash { mids = [(S - beat, Float(0.12)), (S + beat, Float(1))] }
                    var lanes: [L] = [
                        L(toDeck: true, param: DJ_FADER, points: rise(0, S, 0, 1)),
                        L(toDeck: true, param: DJ_LOW, points: swell(S, beat, up: true, sharp: clash)),
                        L(toDeck: true, param: DJ_MID, points: mids),
                        L(toDeck: false, param: DJ_BEAT, points: ease(clash ? half : max(half, S - bassTurn(beat) * 0.6), gone, 1, 0)),
                        L(toDeck: false, param: DJ_LOW, points: swell(S, beat, up: false, sharp: clash) + [(gone, 0), (gone + beat, 1)]),
                        L(toDeck: false, param: DJ_VOICE, points: ease(top - beat * 6, top, 1, over8) + melt(max(top + 0.02, sung), over8, from: top + 0.01)),
                        // Последние слова ещё и уплывают в эхо: музыки старого тут уже нет, повторяется один голос.
                        L(toDeck: false, param: DJ_ECHO, points: [(max(S, sung - beat * 1.5), 0), (max(S, sung - beat * 0.5), 0.16), (E, 0.16), (E + 0.08, 0)]),
                        L(toDeck: false, param: DJ_FADER, points: [(E + 0.02, 1), (E + 0.09, 0)]),
                    ]
                    if b.stem { lanes.append(L(toDeck: true, param: DJ_VOICE, points: bloom(voice, until: length - 0.02, picked: chosen?.line == true))) }
                    lanes.append(L(toDeck: false, param: DJ_TEMPO, points: [(0, Float(rate * m.a))]))
                    var turn = Double(abs(back)) * 0.06
                    if abs(into) == 1 { lanes.append(L(toDeck: true, param: DJ_KEY, points: [(S - 0.012, pitch(into)), (S + 0.012, 1)])) }
                    if back != 0 {
                        // Старый голос меняет высоту на вдохе. Если вдоха рядом нет, это слышно.
                        let s0 = mark - (run + sings - swap) * gridA.beat, calm = a.breath(near: s0, within: gridA.beat * 1.5), t = S + ((calm ?? s0) - s0) / (rate * m.a)
                        if abs(back) == 1 {
                            lanes.append(L(toDeck: false, param: DJ_KEY, points: [(t - 0.012, 1), (t + 0.012, pitch(back))]))
                        }
                        if calm == nil { turn += 0.2 }
                    }
                    var plan = TransitionPlan(
                        from: deck, style: .over, moment: moment, exit: start, entry: max(0, entry), entryDelay: 0, length: length,
                        tempo: m.b, tempoGlide: calm(m.b - 1), echoTime: beat * 0.75, beat: beat, beatMatched: true, lanes: lanes, score: 0,
                        reasons: ["старый допевает на новом бите", bed.hot ? "потом сразу припев" : "потом поёт новый"])
                    plan.drop = K
                    (plan.pace, plan.lead, plan.leadLeast) = (rate * m.a, go.long, go.least)
                    let extra = -go.cost + 0.7 + bed.bonus + (singing - 0.7) * 0.4 + (harmony - 0.5) * 0.3 - sour * 0.4 - stretchCost(max(abs(rate * m.a - 1), abs(m.b - 1))) - turn
                        - misfit(E + 2 * beat, room, brief: 10) - max(0, 0.45 - a.energy(at: mark - (sings + 4) * gridA.beat)) * 0.8 - max(0, -21 - a.voiceLoud) * 0.05 - hole * 0.8
                    finish(plan, handover: mark + over, aEnd: aEnd, bonus: extra)
                }
            }
            return out
        }

        if style == .loop {
            // Конец строчки повторяется кругами: четыре удара, потом два, потом один. Под ним поднимается бит нового, и на сильную долю он вступает целиком.
            // Музыка старого к этому мигу уже ушла, поэтому темпы могут быть любыми.
            guard a.stem, !whole, a.unfinished(at: mark).word == 0, var word = a.words.last(where: { $0.upperBound < mark + 0.08 }) else { return [] }
            var mark = mark
            // Если в повтор уже попало первое слово следующей строки, отступаем на удар в паузу.
            let prior = mark - gridA.beat
            if twin == nil, !byHand, prior >= gridA.start,
               a.vocals.contains(where: { $0.lowerBound > prior && $0.contains(word.lowerBound) && $0.upperBound > mark + 0.3 }),
               a.unfinished(at: prior).word == 0, let previous = a.words.last(where: { $0.upperBound <= prior }) {
                mark = prior
                word = previous
            }
            var near = gridA.firstDownbeat + ((word.upperBound + 0.05 - gridA.firstDownbeat) / gridA.beat).rounded(.up) * gridA.beat
            while near < mark - 0.1, !a.hollow(near, mark) { near += gridA.beat }
            if near < mark - 0.1 { mark = near }
            // Тихое слово под чужим битом потеряется, а поднять его сильно нельзя: вылезет шум.
            let quiet = a.voiceLoud + a.accent(word), end = word.upperBound
            /// С этого места до конца слова мат не вырезан: круг из тишины не нужен.
            func clean(_ s: Double) -> Bool { !a.cuts.contains { $0.upperBound > s - 0.04 && $0.lowerBound < end + 0.05 } }
            guard quiet > -27, end > mark - (twin == nil ? 3 : 4.2) * gridA.beat, clean(word.lowerBound) else { return [] }
            /// Откуда начать круг длиной в столько ударов: с начала слова, чтобы не резать его пополам.
            func from(_ beats: Double, _ beat: Double, _ pace: Double) -> Double? {
                if let twin, twin.head { return clean(a.onset(near: twin.line)) ? a.onset(near: twin.line) : nil }
                return a.words.map(\.lowerBound).first { (end - $0) / pace <= beats * beat - 0.05 && $0 > end - beats * gridA.beat * 1.3 && end - $0 > 0.2 && clean($0) }
            }
            for window in [16.0, 12] {
                for bed in beds(window) {
                    let beat = bed.grid.beat
                    guard window * beat >= (twin == nil ? 6.4 : 5), window * beat <= 11 else { continue }
                    // Голос подгоняем под темп нового, если тот недалеко. Иначе слова внутри круга отстают от бита.
                    let gap = gridA.beat / beat, pace = [gap, gap * 2, gap / 2].min { abs(log($0 / rate)) < abs(log($1 / rate)) }!, close = abs(pace / rate - 1) <= maxStretch, speed = close ? pace : rate
                    // Если в один удар помещается слог, четыре раза подряд он звучит как заикание.
                    // Сокращаем повтор на такт, сохраняя проверенную точку входа нового трека.
                    let shorten = twin == nil && 12 * beat >= shortest && from(1, beat, speed) != nil
                    let steps = window == 12 || shorten ? [4.0, 4, 2, 1, 1] : [4.0, 4, 2, 2, 1, 1, 1, 1]
                    let count = steps.reduce(0, +), all = count * beat
                    // Бита у нового тут может не быть. Тогда под кругом остаётся музыка старого без баса, но только в одном темпе.
                    let bare = twin != nil && stride(from: 0.0, to: count, by: 4).contains { b.bass(bed.door - (count - $0) * beat, bed.door - (count - $0 - 4) * beat) < 0.6 }
                    guard !bare || close else { continue }
                    let old = gridA.beat / rate, lead = 4 * old, D = lead + all, start = mark - 4 * gridA.beat, hush = lead - 0.03
                    let loud = Float(pow(10, min(5, max(0, -16 - quiet)) / 20)), open = D - (bed.door - bed.sing) - 0.03
                    var hits: [(time: Double, at: Double)] = [], gate: [(Double, Float)] = [(hush, 1), (hush + 0.015, 0)], k = 0.0, last = hush + 0.02
                    for (i, step) in steps.enumerated() {
                        defer { k += step }
                        // Длинное слово в короткий круг не влезает: пусть дальше звенит эхо.
                        // У общего слова круг можно и оборвать: «никог… никог…» как раз и звучит как приём.
                        guard let s = from(step, beat, speed) ?? (step < 4 ? nil : from(2, beat, speed)) ?? (twin == nil ? nil : from(4, beat, speed)) else { continue }
                        let q = (s - gridA.firstDownbeat) / gridA.beat, late = (q - q.rounded()) * beat, t = max(last + 0.02, lead + k * beat + late - 0.04)
                        var stop = min(t + 0.04 + (end - s) / speed + 0.05, lead + (k + step) * beat - 0.02, D - 0.03)
                        // Круг кончаем на целом слове, если оно в него влезло.
                        if twin != nil, let w = a.words.last(where: { $0.upperBound > s + 0.25 && $0.upperBound <= s + (stop - t - 0.04) * speed + 0.03 }), (w.upperBound - s) / speed > step * beat * 0.45 { stop = min(stop, t + 0.04 + (w.upperBound - s) / speed + 0.05) }
                        guard stop > t + 0.2 else { continue }
                        // Каждый следующий круг чуть тише, под конец ведёт уже бит.
                        let g = loud * Float(1 - 0.45 * Double(i) / Double(steps.count - 1))
                        hits.append((t, s - 0.04))
                        gate += [(t + 0.002, 0), (t + 0.014, g), (stop - 0.03, g), (stop, 0)]
                        last = stop
                    }
                    guard hits.count >= 3 else { continue }
                    let tune = keyShift(b, a, voice: true)
                    var lanes: [L] = [
                        // Новый слышен ещё под последними словами старого, дальше растёт весь круг.
                        L(toDeck: true, param: DJ_FADER, points: rise(0, lead + all * 0.4, 0, 0.9) + [(D, 1)]),
                        L(toDeck: true, param: DJ_LOW, points: [(hush - old, 0), (lead + beat * 2, 0.7), (D, 1)]),
                        // До первого повтора, иначе прыгнет вместе со словом. А если нового бита ещё нет, повторяется весь кусок старого, и только под конец из него уходит бас.
                        L(toDeck: false, param: DJ_BEAT, points: bare ? ease(lead + all * 0.4, D - 0.03, 1, 0.45) : ease(lead - 3.5 * old, hush, 1, 0)),
                        L(toDeck: false, param: DJ_VOICE, points: gate),
                        L(toDeck: false, param: DJ_FILTER, points: [(lead + all * 0.5, 0), (D, 0.35)]),
                        L(toDeck: false, param: DJ_ECHO, points: [(D - beat * 4, 0), (D - beat * 2, 0.3), (D - 0.02, 0.45), (D, 0)]),
                        L(toDeck: false, param: DJ_FADER, points: [(D - 0.02, 1), (D + 0.03, 0)]),
                    ]
                    if b.stem { lanes.append(L(toDeck: true, param: DJ_VOICE, points: [(open - 0.02, 0), (open, 1)])) }
                    if close, abs(speed / rate - 1) > 0.002 { lanes.append(L(toDeck: false, param: DJ_TEMPO, points: [(hush + 0.016, Float(rate)), (hush + 0.018, Float(speed))])) }
                    if tune != 0 { lanes.append(L(toDeck: false, param: DJ_KEY, points: [(hush + 0.016, 1), (hush + 0.028, pitch(tune))])) }
                    let late = max(0, lead - 3 * old), entry = bed.door - (D - late)
                    guard entry >= 0 else { continue }
                    var plan = TransitionPlan(
                        from: deck, style: .loop, moment: moment, exit: start, entry: entry, entryDelay: late, length: D + 0.06,
                        tempo: 1, tempoGlide: 0, echoTime: beat, beat: beat, beatMatched: false, lanes: lanes, score: 0,
                        reasons: twin.map { ["слово «\($0.word)» есть в обеих песнях", "повторяется кругами, и с него вступает новая"] } ?? ["конец строчки по кругу на новом бите", bed.hot ? "потом сразу припев" : "потом поёт новый"])
                    plan.drop = D
                    plan.hits = hits
                    plan.word = twin?.word
                    // Строчку из припева узнаёт весь зал. Приём редкий: сам он выбирается, когда остальное ложится хуже.
                    let hook = a.singShare(word.lowerBound, end) > 0.5
                    let extra = 0.2 + bed.bonus + (hook ? 0.12 : 0) - sourVoice(b, a, shift: tune) * 0.3 - Double(abs(tune)) * 0.04 - (close ? 0 : 0.25) - abs(all - 8) * 0.02 - max(0, -21 - a.voiceLoud) * 0.05
                    if bare { plan.lanes.append(L(toDeck: false, param: DJ_LOW, points: swell(D - 5 * beat, beat, up: false))) }
                    // Единственный обрывок короче удара часто оказывается последним слогом.
                    let syllable = twin == nil && end - hits[0].at < gridA.beat
                    finish(plan, handover: mark, aEnd: mark, bonus: extra - (syllable ? 0.5 : 0) + (twin.map { 0.35 + $0.weight * 0.9 } ?? 0))
                }
            }
            return out
        }

        if style == .smooth || style == .drop {
            /// Куда вступить: припевы, а если человек просил песню целиком или припева нет, то с самого начала.
            func places(_ beats: Double, _ beat: Double) -> [(bar: Double, bonus: Double, why: String, hot: Bool)] {
                targets.prefix(3).map { ($0, 0.35, "сразу в припев", true) } + (chosen != nil ? [] : [(top + beats * beat, 0.0, "с начала трека", false)])
            }
            /// Без отделённого голоса следующую строчку старого можно не дать услышать, только убрав его целиком раньше неё.
            func room(_ t: Double) -> Double { a.stem ? .infinity : max(0, (a.starts + a.words.map(\.lowerBound) + a.vocals.map(\.lowerBound)).filter { $0 > t + 0.12 }.min() ?? .infinity) - t }
            for beats in [16.0, 24, 32, 40, 12, 8] {
                for tail in style == .drop ? [8.0, 2] : [8, 4, 1] {
                    for (entryPoint, bonus, why, hot) in places(beats, B.grids[0].beat) {
                        let gridB = B.grid(at: entryPoint - 1)
                        guard let m = meet(gridA, rate: rate, gridB) else { continue }
                        let beat = gridA.beat / (rate * m.a)
                        guard let over = a.stem ? a.closing(at: mark, within: gridA.beat * 4) : 0 else { continue }
                        let late = over / (rate * m.a), D = beats * beat, length = D + max(tail * beat, late + 0.2)
                        // Места без слов мало: сводим коротко, но не короче пяти секунд.
                        let brisk = style == .smooth && want(entryPoint, near: 1) < 8
                        guard length >= (brisk ? shortest : least), D >= (brisk ? 5.2 : 6.8), length <= (style == .drop ? 18 : most), room(mark) >= tail * gridA.beat * 0.8 || tail <= 2, style == .drop || tail > 1 || (room(mark) < 4 * gridA.beat && D >= (brisk ? 5.2 : 8)) else { continue }
                        let start = mark - beats * gridA.beat, entry = entryPoint - beats * beat * m.b
                        let aEnd = mark + tail * gridA.beat, bEnd = entryPoint + tail * beat * m.b
                        // Пока треки звучат вместе, бит ни в одном из них меняться не должен.
                        guard let go = approach(rate * m.a, before: start), start >= gridA.start - 0.1, aEnd <= gridA.end + 0.1, entry >= gridB.start - 0.1, bEnd <= gridB.end + 0.1 else { continue }
                        let into = sour ? distance(a, b, voice: false) : 0, near = Planner.harmony(A, B, shift: into)
                        let closed = hot || (!whole && chatter(entry, entryPoint)), sing = closed ? opening(entryPoint) : entryPoint, open = D + (sing - entryPoint) / m.b, bare = closed && !b.stem && chatter(entry, sing)
                        // У старой песни тут проигрыш без баса: бас нового не ждёт конца, а входит, как только место освободилось.
                        var swap = D
                        while swap - beat * 4 >= bassTurn(beat), a.bassless(mark - (D - swap + beat * 4) * rate * m.a, mark) { swap -= beat * 4 }
                        var lanes = style == .drop ? dropLanes(D, length, beat, sour: near < 0.5, turn: into != 0)
                            : smoothLanes(D, length, beat, sour: near < 0.5, bare: bare, open: min(open, D), swap: swap)
                        // Свою высоту новый возвращает ровно к первому слову, а если поют позже, к самому припеву.
                        if abs(into) == 1 { lanes.append(L(toDeck: true, param: DJ_KEY, points: [(min(open, D) - 0.074, pitch(into)), (min(open, D) - 0.05, 1)])) }
                        if let chosen, chosen.line { lanes = opened(lanes, at: open - 0.03, full: D, beat: beat, false, b.stem) }
                        if late > 0.05 { lanes = sungOut(lanes, at: D - beat * 0.08, late: late) }
                        lanes.append(L(toDeck: false, param: DJ_TEMPO, points: [(0, Float(rate * m.a))]))
                        // Два голоса сразу = каша. Голос мешает настолько, насколько он в этот момент слышен.
                        var both = 0.0, early = 0.0
                        let steps = 16, a0 = start
                        for i in 0..<steps {
                            let t0 = length * Double(i) / Double(steps), t1 = length * Double(i + 1) / Double(steps), t = (t0 + t1) / 2
                            func heard(_ to: Bool) -> Double {
                                if to ? b.stem && closed && t < open : a.stem && t > D + late { return 0 }
                                return min(1, 1.6 * [DJ_FADER, DJ_MID].reduce(1.0) { x, p in x * Double(lanes.first { $0.toDeck == to && $0.param == p }?.value(at: t) ?? 1) })
                            }
                            let y = b.voice(entry + t0 * m.b, entry + t1 * m.b) * heard(true)
                            both += min(a.voice(a0 + t0 * rate * m.a, a0 + t1 * rate * m.a) * heard(false), y) * (t1 - t0) / (beat * 4)
                            if closed, t < open { early += b.voice(entry + t0 * m.b, entry + t1 * m.b) * (b.stem ? 0 : 1) * (t1 - t0) }
                        }
                        var reasons = [why]
                        if harmony >= 0.9 { reasons.append("тональности дружат") }
                        if both < 0.25, !a.vocals.isEmpty, !b.vocals.isEmpty { reasons.append("голоса не спорят") }
                        var plan = TransitionPlan(
                            from: deck, style: style, moment: moment, exit: start, entry: max(0, entry), entryDelay: 0, length: length,
                            tempo: m.b, tempoGlide: calm(m.b - 1), echoTime: beat * 0.75, beat: beat, beatMatched: true, lanes: lanes, score: 0, reasons: reasons)
                        plan.drop = D
                        // Припев начинают петь ещё до такта: слова слышны с этого места.
                        if closed, b.stem, open < D - 0.3 { plan.voiceFrom = entry + open * m.b }
                        (plan.pace, plan.lead, plan.leadLeast) = (rate * m.a, go.long, go.least)
                        if style == .drop {
                            // У старой песни тут проигрыш без баса: чтобы танцпол не повис в пустоте, бит держит бочка.
                            let hold = a.bass(mark - max(beats, 16) * gridA.beat, mark) < 0.6 && b.bass(entryPoint, entryPoint + 16 * gridB.beat) > 0.75
                            plan.drums = .init(beats: Int(beats), bpmFrom: 60 / beat, bpmTo: 60 / beat, start: 0, rampFrom: 0, rampTo: 0, kick: hold ? 0.7 : 0, rise: 0.7)
                            if hold { plan.reasons.append("бочка держит бит") }
                        }
                        var extra = bonus + (style == .drop ? 0.2 : 0.1) + (max(harmony, near - Double(abs(into)) * 0.1) - 0.5) * (style == .drop ? 0.4 : 0.8) - clashCost(both, rap: rap)
                        if style == .smooth, harmony >= 0.9, both < 0.5, steady { extra += 0.25 }
                        extra -= stretchCost(max(abs(rate * m.a - 1), abs(m.b - 1))) + min(0.5, early * 0.12)
                        let want = want(closed ? sing : entry, near: near)
                        if closed, b.stem { extra -= max(0, 4.8 - open) * 0.25 }
                        extra -= (style == .drop ? abs(length - 10) * 0.015 : misfit(length, want)) + go.cost
                        finish(plan, handover: mark, aEnd: aEnd, bonus: extra, sung: mark + over, soft: style == .smooth && !a.stem && tail > 2, hush: D + late, open: closed ? open : nil)
                    }
                }
            }
            // Темпы слишком далеко, вместе бить они не будут. Один просто мягко перетекает в другой: удары старого уходят раньше, чем слышны удары нового.
            if out.isEmpty, style == .smooth {
                for D in [17.0, 14, 11, 9, 7, 5.5, 4.5] {
                    for (entryPoint, bonus, why, hot) in places(1, D) {
                        // Темпы сойтись могли бы, но ровно наложить песни тут негде. Такая смена хуже остальных, зато она есть всегда.
                        let forced = !byHand && meet(gridA, rate: rate, B.grid(at: entryPoint + 0.1)) != nil
                        let beat = gridA.beat / rate, entry = entryPoint - D, free = room(mark)
                        guard entry >= 0, let over = a.stem ? a.closing(at: mark, within: gridA.beat * 4) : 0 else { continue }
                        let late = over / rate, tail = min(2, max(0.3, free / rate)), length = D + (a.stem ? late : 0) + max(tail, 0.6)
                        let closed = hot || (!whole && chatter(entry, entryPoint)), sing = closed ? opening(entryPoint) : entryPoint, open = D + sing - entryPoint, bare = closed && !b.stem && chatter(entry, sing)
                        guard D != 7 || !bare else { continue }
                        // Дольше девяти секунд вместе можно, только пока барабаны есть у одной песни: два разных темпа сразу это каша.
                        if D > 9, !a.bassless(mark - (D - 5) * rate, mark), !b.bassless(entry, entryPoint - 4) { continue }
                        // У нового до его места баса нет: старый бас держится почти до конца, иначе под сменой пустота. Ударам спорить не с чем.
                        let thin = b.bassless(entryPoint - bassTurn(beat), entryPoint - 0.1)
                        // С отдельным голосом можно продлить только музыку, не впуская следующую строчку.
                        let hold = thin && a.stem && !a.bassless(mark, mark + beat * rate)
                            ? bassDelay(b, at: entryPoint, tail: tail) : 0
                        var lanes: [L] = [
                            L(toDeck: true, param: DJ_FADER, points: rise(0.01, swiftly(D), 0, 1)),
                            L(toDeck: true, param: DJ_LOW, points: swell(D, beat, up: true)),
                            L(toDeck: true, param: DJ_HIGH, points: ease(D * 0.3, D, 0.35, 1)),
                            L(toDeck: false, param: DJ_LOW, points: thin ? [(D + hold - beat, Float(1)), (D + hold, Float(0))] : swell(D, beat, up: false)),
                            L(toDeck: false, param: DJ_HIGH, points: ease(D * 0.3, D * 0.8, 1, 0.2)),
                            L(toDeck: false, param: a.stem ? DJ_BEAT : DJ_FADER, points: ease(thin ? D + hold - min(3, D * 0.4) : D * 0.35, D + min(tail, tail * 0.5 + hold), 1, 0)),
                        ]
                        if a.stem { lanes.append(L(toDeck: false, param: DJ_FADER, points: ease(D + late, length, 1, 0))) }
                        if bare { lanes.append(L(toDeck: true, param: DJ_MID, points: [(min(open, D) - 0.35, 0.24), (min(open, D), 1)])) }
                        if let chosen, chosen.line { lanes = opened(lanes, at: open - 0.03, full: D, beat: beat, false, b.stem) }
                        var plan = TransitionPlan(
                            from: deck, style: .smooth, moment: moment, exit: mark - D * rate, entry: entry, entryDelay: 0, length: length,
                            tempo: 1, tempoGlide: 0, echoTime: beat * 0.75, beat: beat, beatMatched: false, lanes: lanes, score: 0, reasons: [why, "темпы разные, меняем мягко"])
                        plan.drop = D
                        if closed, b.stem, open < D - 0.3 { plan.voiceFrom = entry + open }
                        let early = bare ? 1.0 : 0, want = want(closed ? sing : entry, near: D > 9 ? 1 : harmony)
                        finish(plan, handover: mark, aEnd: mark + tail * rate, bonus: bonus - 0.05 - (forced ? 0.4 : 0) - early * 0.4 - misfit(length, want) - (D < 5 && want > 7 ? 2 : 0) - (closed ? max(0, 4.8 - open) * 0.25 : 0), sung: mark + over, soft: true, hush: D + late, open: closed ? open : nil)
                    }
                }
            }
            return out
        }

        if style == .words {
            // После вступления новой песни звучит только низ старой. Если нужно,
            // подстраиваем его под новую мелодию уже после ухода старого голоса.
            if whole { return [] }
            let shift = harmony >= 0.9 ? 0 : keyShift(b, a, voice: false)
            let fit = Planner.harmony(B, A, shift: shift)
            // Без отделения и замера нот оставляем прежний ручной вариант
            // с одним басом, если клетки не дальше двух делений. Высоту
            // всей песни ради неподтверждённой поправки не трогаем.
            let unmeasured = !a.stem && !b.stem && a.notes.isEmpty && b.notes.isEmpty
            guard fit >= 0.9 || (unmeasured && shift == 0 && fit >= 0.3) else { return [] }
            let cues = cues.isEmpty ? targets.prefix(2).map { (bar: $0, sing: sung($0), hook: true) } : cues
            for cue in cues {
                let gridB = B.grid(at: cue.bar + 0.1)
                guard let m = meet(gridA, rate: rate, gridB) else { continue }
                for tail in [8.0, 12, 16, 24] {
                    let beat = gridA.beat / (rate * m.a), run = 8.0
                    guard (tail + 1) * beat >= least, (tail - 7) * beat < least || (tail == 16 && harmony >= 0.5) else { continue }
                    let D = run * beat, E = D + tail * beat, length = E + beat
                    let start = mark - run * gridA.beat, aEnd = mark + (tail + 1) * gridA.beat
                    // Второй трек едет беззвучно с небольшим запасом, чтобы попасть в затакт.
                    let lead = max(0, min(run, ((cue.bar - max(0, gridB.start)) / (beat * m.b)).rounded(.down)))
                    let entry = cue.bar - lead * beat * m.b, delay = D - lead * beat
                    guard let go = approach(rate * m.a, before: start), start >= gridA.start - 0.1, aEnd <= gridA.end + 0.1, cue.bar + (tail + 1) * beat * m.b <= gridB.end + 0.1 else { continue }
                    let open = max(delay + 0.02, D - max(0, cue.bar - cue.sing) / m.b - 0.06)
                    let end = mark + tail * gridA.beat
                    guard a.bass(mark, end) >= 0.75, !a.bassless(mark, end),
                          !a.bassless(mark, mark + 4 * gridA.beat) else { continue }
                    var lanes = [
                        // Сначала музыка нового тихо подкрадывается, потом он поёт в полный голос. Без отделённого голоса подкрадывается вся песня.
                        L(toDeck: true, param: b.stem ? DJ_BEAT : DJ_FADER, points: [(delay, 0), (max(delay + 0.01, open - 0.05), b.stem ? 0.6 : 0.3), (max(delay + 0.02, open), 1)]),
                        L(toDeck: true, param: DJ_LOW, points: swell(E, beat, up: true)),
                        L(toDeck: false, param: DJ_MID, points: [(open - 0.12, 1), (open, 0)]),
                        L(toDeck: false, param: DJ_HIGH, points: [(open - 0.12, 1), (open, 0)]),
                        L(toDeck: false, param: DJ_LOW, points: swell(E, beat, up: false)),
                        L(toDeck: false, param: DJ_FADER, points: [(E, 1), (length, 0)]),
                    ]
                    if b.stem { lanes.append(L(toDeck: true, param: DJ_VOICE, points: [(open - 0.02, 0), (open, 1)])) }
                    lanes.append(L(toDeck: false, param: DJ_TEMPO, points: [(0, Float(rate * m.a))]))
                    // Затакт может начаться раньше такта. В таком случае нельзя
                    // разрезать последнее слово первой песни на месте входа.
                    guard a.unfinished(at: start + open * rate * m.a).word < 0.08 else { continue }
                    if a.stem {
                        lanes.append(L(toDeck: false, param: DJ_VOICE, points: [(max(0, open - 0.1), 1), (open, 0)]))
                    } else if b.energy(at: cue.bar + 0.1) <= 0.5 { continue }
                    if shift != 0 {
                        lanes.append(L(toDeck: false, param: DJ_KEY, points: [(open, 1), (open + 0.025, pitch(shift))]))
                    }
                    var plan = TransitionPlan(
                        from: deck, style: .words, moment: moment, exit: start, entry: max(0, entry), entryDelay: delay, length: length,
                        tempo: m.b, tempoGlide: calm(m.b - 1), echoTime: beat * 0.75, beat: beat, beatMatched: true, lanes: lanes, score: 0,
                        reasons: ["от первого только бас", b.vocals.isEmpty ? "второй сразу с припева" : "второй сразу со слов"])
                    plan.drop = D
                    (plan.pace, plan.lead, plan.leadLeast) = (rate * m.a, go.long, go.least)
                    plan.drums = .init(beats: Int(tail), bpmFrom: 60 / beat, bpmTo: 60 / beat, start: D, rampFrom: 0, rampTo: 0, kick: 0, rise: 0.6)
                    var extra = (cue.hook ? 0.45 : 0.35) - (lanes.contains { !$0.toDeck && $0.param == DJ_VOICE } ? 0 : 0.35) - max(0, creep - lead * beat) * 0.06 + (fit - 0.5) * 0.5 + (tail == 16 ? 0.04 : 0)
                    extra -= stretchCost(max(abs(rate * m.a - 1), abs(m.b - 1))) + go.cost
                    finish(plan, handover: mark, aEnd: aEnd, bonus: extra)
                }
            }
            return out
        }

        if style == .bridge {
            // Бочка подхватывает бит уходящего трека, ведёт его к темпу нового, и новый бьёт в сильную долю.
            let doors = targets.prefix(2).map { (bar: $0, sing: sung($0), why: "сразу в припев") } + (targets.isEmpty ? [(bar: top, sing: top, why: "с начала трека")] : [])
                + (chosen != nil ? [] : cues).map { (bar: $0.bar, sing: min($0.bar, $0.sing), why: "сразу со слов") }
            for (i, door) in doors.enumerated() {
                let pickup = min(door.bar, max(0, door.bar - door.sing) + (door.sing < door.bar ? 0.05 : 0)), entry = door.bar - pickup
                let gridB = B.grid(at: door.bar + 0.1)
                let best = tempos(gridA.bpm * rate, gridB.bpm), pair = (best.from, best.to), gap = min(1, best.near)
                // Последние удары барабаны бьют уже в темпе нового, и под ними он тихо поднимается.
                let beat = 60 / pair.1, rise = [8.0, 4].first { $0 * beat >= creep - 0.4 && $0 * beat <= door.bar - 0.02 && gridB.confidence > 0.5 } ?? 0
                let ramp = 8.0, groove = max(gridA.confidence > 0.5 ? 8.0 : 4, ((least / 60 * pair.0 - ramp - rise) / 4).rounded(.up) * 4)
                let g = groove * 60 / pair.0, U = g + ramp * 60 / ((pair.0 + pair.1) / 2), D = U + rise * beat, one = 60 / pair.0
                let start = mark - g * rate
                let over = a.stem ? a.closing(at: mark, within: gridA.beat * 4) ?? 0 : 0
                var lanes = [
                    L(toDeck: false, param: DJ_LOW, points: [(0, 1), (one * 0.1, 0.15)]),
                    L(toDeck: false, param: DJ_FILTER, points: [(0, 0), (g * 0.5, 0.12), (g, 0.5)]),
                    L(toDeck: false, param: DJ_ECHO, points: [(g - one * 2, 0), (g - one, 0.5), (g, 0.5), (g + one * 0.1, 0)]),
                    L(toDeck: false, param: DJ_FADER, points: [(0, 1), (g - one, 0.9), (g + one * 0.5, 0)]),
                ]
                if over > 0.05 { lanes = sungOut(lanes, at: g, late: over / rate) }
                if rise > 0 {
                    lanes += [
                        L(toDeck: true, param: DJ_FADER, points: [(U, 0), (U + beat, 0.4), (D - beat, 0.85), (D, 1)]),
                        L(toDeck: true, param: DJ_LOW, points: [(U, 0.1), (D - beat, 0.4), (D, 1)]),
                    ]
                    if chosen?.line == true { lanes = opened(lanes, at: D - max(0, door.bar - door.sing) - 0.03, full: D, beat: beat, false, b.stem) }
                }
                let same = abs(pair.0 / pair.1 - 1) < 0.02
                var plan = TransitionPlan(
                    from: deck, style: .bridge, moment: moment, exit: start, entry: rise > 0 ? door.bar - rise * beat : entry, entryDelay: rise > 0 ? U : D - pickup, length: D + 0.05,
                    tempo: 1, tempoGlide: 0, echoTime: one * 0.75, beat: gridA.beat / rate, beatMatched: false, lanes: lanes, score: 0,
                    reasons: [door.why, same ? "барабаны держат бит" : "барабаны ведут с \(Int(pair.0.rounded())) на \(Int(pair.1.rounded()))"])
                plan.drop = D
                // Если темпы сходятся, треки лучше положить друг на друга, поэтому выше мост получает штраф.
                plan.drums = .init(beats: Int(groove + ramp + rise), bpmFrom: pair.0, bpmTo: pair.1, start: 0, rampFrom: g, rampTo: U, kick: 1, rise: 0.5)
                finish(plan, handover: mark, aEnd: mark + 0.5, bonus: 0.12 - Double(min(i, 2)) * 0.05 - gap * 0.4 - (near(gridB) ? 0.4 : 0), sung: mark + over, soft: true, hush: over > 0.05 ? nil : g + 0.02, open: rise > 0 && door.sing > door.bar - gridB.beat * 1.6 ? D - (door.bar - door.sing) : nil)
            }
            return out
        }

        // Тормоз только руками. Эхо ещё и тогда, когда темпы слишком далеко: барабанам пришлось бы резко тормозить или разгоняться.
        let beat = gridA.beat / rate
        for bar in targets.prefix(2) + (targets.isEmpty ? [top] : []) {
            let sing = sung(bar), pickup = min(bar, max(0, bar - sing) + (sing < bar ? 0.05 : 0)), entry = bar - pickup
            let gridB = B.grid(at: bar + 0.1), far = abs(log(tempos(gridA.bpm * rate, gridB.bpm).to / tempos(gridA.bpm * rate, gridB.bpm).from)) > 0.15
            // Новый не бьёт с нуля, а выплывает из эха своими последними тактами перед припевом. Так не слышно, как его включили.
            let rise: Double = style == .echo && gridB.confidence > 0.5 ? ([4.0, 8, 12].first { $0 * gridB.beat >= creep - 0.3 && $0 * gridB.beat <= bar } ?? (bar >= 4 * gridB.beat ? 4 : 0)) * gridB.beat : 0
            let lead = style == .echo ? max(4, ((least - rise) / beat / 4).rounded(.up) * 4) * beat : 2 * beat
            // Затакт новой песни может быть длиннее торможения. Пускаем его раньше,
            // а пластинка по-прежнему тормозит ровно последние два удара.
            let pre = style == .brake ? max(0, pickup - lead) : 0
            let D = lead + rise + pre
            // Слова в последнем такте должны повторяться вместе с новой бочкой.
            // Для неуверенной разметки сохраняем ритм уходящей песни.
            let echoStep = style == .echo && gridB.confidence > 0.5 ? gridB.beat : beat * 0.75
            var lanes = cutLanes(style, lead, beat)
            if pre > 0 {
                for i in lanes.indices { lanes[i].points = lanes[i].points.map { ($0.0 + pre, $0.1) } }
            }
            let over = a.stem && style == .echo ? a.closing(at: mark, within: gridA.beat * (rise > 0 ? 3 : 1)) ?? 0 : 0
            if over > 0.05 { lanes = sungOut(lanes, at: lead, late: over / rate) }
            // Первые звуки нового тонут в хвосте старого.
            let early = rise > 0 ? min(beat * 0.5, bar - rise) : 0
            if rise > 0 {
                lanes += [
                    L(toDeck: true, param: DJ_FADER, points: [(lead - early - 0.01, 0), (lead, 0.42), (lead + rise * 0.5, 0.72), (D - 0.03, 1), (D, 1)]),
                    L(toDeck: true, param: DJ_FILTER, points: [(lead, 0.28), (D - gridB.beat, 0.05), (D, 0)]),
                    L(toDeck: true, param: DJ_LOW, points: [(lead, 0.5), (D - 0.03, 0.85), (D, 1)]),
                ]
                if chosen?.line == true { lanes = opened(lanes, at: D - max(0, bar - sing) - 0.03, full: D, beat: gridB.beat, false, b.stem) }
            }
            var plan = TransitionPlan(
                from: deck, style: style, moment: moment, exit: mark - (lead + pre) * rate, entry: rise > 0 ? bar - rise - early : entry, entryDelay: rise > 0 ? lead - early : max(0, D - pickup), length: D + 0.05,
                tempo: 1, tempoGlide: 0, echoTime: echoStep, beat: beat, beatMatched: false, lanes: lanes, score: 0, reasons: ["сразу в припев"])
            plan.drop = D
            finish(plan, handover: mark, aEnd: mark, bonus: (style == .echo && far && meet(gridA, rate: rate, gridB) == nil ? 0.2 : -0.7) - (rise > 0 ? max(0, 0.45 - b.energy(at: bar - rise + 0.1)) * 0.8 : 0), sung: mark + over, soft: style == .echo, hush: style == .echo && over <= 0.05 ? lead + 0.02 : nil, open: rise > 0 ? D - (bar - opening(bar)) : nil)
        }
        return out
    }

    /// Уходящий трек держит бит до самого конца, потом бас переходит к новому ровно в его припев.
    /// `sour`: тональности спорят, поэтому мелодию нового прячем до самого припева, а мелодию старого сразу после него.
    /// `turn`: до припева новый сдвинут под ноты старого, а с припева звучит в своих, поэтому мелодия старого после него мешает.
    static func dropLanes(_ D: Double, _ T: Double, _ beat: Double, sour: Bool = false, turn: Bool = false) -> [TransitionPlan.Lane] {
        typealias L = TransitionPlan.Lane
        let snap = beat * 0.08, mid = D * 0.5
        // Подмешиваем верх нового трека за шесть ударов, пока старый голос на первом плане.
        let soon = min(beat * 6, mid)
        var fresh = [(0, Float(0.4)), (mid, Float(0.55)), (D - beat, Float(0.8)), (D, Float(1))]
        var old = [(D - beat, Float(1)), (D, Float(turn ? 0.3 : 0.55)), (T, Float(turn ? 0.1 : 0.3))]
        if sour {
            // Только на последнем ударе мелодии чуть перетекают одна в другую: щелчка нет, а фальши ещё не слышно.
            fresh = [(0, Float(0.04)), (D - beat, Float(0.06)), (D - snap, Float(0.35)), (D, Float(1))]
            old = [(D - beat, Float(1)), (D - snap, Float(0.75)), (D, Float(0.08))]
        }
        return [
            L(toDeck: true, param: DJ_FADER, points: [(0, 0), (soon, 0.45), (mid + beat, 0.65), (D - beat, 0.85), (D, 1)]),
            L(toDeck: true, param: DJ_LOW, points: swell(D, beat, up: true, sharp: sour)),
            L(toDeck: true, param: DJ_MID, points: fresh),
            L(toDeck: false, param: DJ_LOW, points: swell(D, beat, up: false, sharp: sour)),
            L(toDeck: false, param: DJ_MID, points: old),
            L(toDeck: false, param: DJ_FILTER, points: [(D - snap, 0), (D, 0.3), (T, 0.5)]),
            L(toDeck: false, param: DJ_FADER, points: [(D - snap, 1), (D, 0.65), (min(T, D + beat), 0)]),
        ]
    }

    /// Обе песни меняются ролями по мягкой дуге. Сначала слышны только верх и середина нового, бас переходит к нему один раз, на границе фразы.
    /// `sour`: мелодии спорят, середину нового держим тихо. `bare`: голос нового не отделён, и до припева он поёт лишнее.
    static func smoothLanes(_ D: Double, _ T: Double, _ beat: Double, sour: Bool = false, bare: Bool = false, open: Double = 0, swap: Double? = nil) -> [TransitionPlan.Lane] {
        typealias L = TransitionPlan.Lane
        let under: Float = bare ? 0.24 : sour ? 0.12 : 0.5
        return [
            L(toDeck: true, param: DJ_FADER, points: rise(0, swiftly(D), 0, 1)),
            L(toDeck: true, param: DJ_LOW, points: swell(swap ?? D, beat, up: true, sharp: sour)),
            L(toDeck: true, param: DJ_MID, points: bare ? [(open - 0.35, under), (open, Float(1))] : sour ? [(D - beat, under), (D, Float(1))] : ease(D / 2, D, under, 1)),
            L(toDeck: false, param: DJ_LOW, points: swell(swap ?? D, beat, up: false, sharp: sour)),
            L(toDeck: false, param: DJ_MID, points: ease(D - beat * 4, D + min(beat * 2, (T - D) / 2), 1, sour ? 0.1 : 0.4)),
            L(toDeck: false, param: DJ_FADER, points: ease(D - beat * 2, T, 1, 0)),
        ]
    }

    static func cutLanes(_ style: MixStyle, _ T: Double, _ beat: Double) -> [TransitionPlan.Lane] {
        typealias L = TransitionPlan.Lane
        if style == .echo {
            return [
                // Сначала трек долго уходит вверх фильтром, и только последние четыре удара тонут в эхе.
                L(toDeck: false, param: DJ_FILTER, points: [(0, 0), (T - beat * 4, 0.2), (T, 0.38)]),
                L(toDeck: false, param: DJ_ECHO, points: [(T - beat * 4, 0), (T - beat * 2, 0.35), (T - beat, 0.9), (T, 0.9)]),
                L(toDeck: false, param: DJ_LOW, points: [(T - beat * 2, 1), (T - beat * 0.5, 0.3)]),
                L(toDeck: false, param: DJ_FADER, points: [(T - beat * 0.6, 1), (T - 0.03, 0.4), (T, 0)]),
            ]
        }
        return [
            L(toDeck: false, param: DJ_VINYL, points: [(0, 1), (T * 0.45, 0.55), (T, 0)]),
            L(toDeck: false, param: DJ_FADER, points: [(T * 0.7, 1), (T, 0)]),
        ]
    }
}
