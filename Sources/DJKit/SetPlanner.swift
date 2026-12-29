import Foundation

/// Паспорт трека для подбора: то, что можно сравнивать МЕЖДУ песнями.
/// `barEnergy` и `Section.energy` для этого не годятся: они отсчитываются от самой песни, поэтому у медляка тоже есть «1.0».
/// Считается из готового разбора, пересчитывать треки не нужно.
public struct TrackProfile: Sendable, Hashable {
    /// Темп, под который двигаются: рэп на 154 ощущается как 77.
    public var felt: Double
    /// 0...1: насколько ровно бочка бьёт в каждую долю. От 0.8 это танцевальный бит, ниже 0.7 рэп и трэп.
    public var pulse: Double
    /// 0...1: сколько энергии трек даёт танцполу.
    public var level: Double
    public var dance: Bool { pulse >= 0.78 }

    public init(felt: Double, pulse: Double, level: Double) { self.felt = felt; self.pulse = pulse; self.level = level }

    public init(_ a: TrackAnalysis) {
        let g = a.main, low = a.waveLow, w = TrackAnalysis.waveRate
        var hit = [0.0, 0, 0, 0], n = 0.0
        for (k, t) in a.barStarts.enumerated() where k < a.barEnergy.count && a.barEnergy[k] > 0.6 && t >= g.start - 0.05 && t < g.end {
            let at = (0..<4).map { Int((t + Double($0) * g.beat) * w) }
            guard at[0] >= 2, at[3] + 9 < low.count else { continue }
            for b in 0..<4 { hit[b] += Double(low[(at[b] - 2)..<(at[b] + 9)].max() ?? 0) }
            n += 1
        }
        let top = hit.max() ?? 0
        pulse = n > 3 && top > 0 ? (hit.min() ?? 0) / top : 0.6
        let even = pulse >= 0.78
        felt = !even && g.bpm > 140 ? g.bpm / 2 : g.bpm
        func part(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(1, max(0, (x - lo) / (hi - lo))) }
        level = 0.45 * part(felt, 75, 132) + 0.35 * part(pulse, 0.5, 0.92) + 0.2 * part(a.loudness, -12, -5)
    }
}

/// Одна песня в списке для подбора.
public struct SetItem: Sendable, Identifiable {
    public var track: Track
    public var analysis: TrackAnalysis
    public var profile: TrackProfile
    /// 0...1: насколько песню знают. Чарт, лайки, заказ из зала.
    public var known: Double
    public var id: String { track.id }
    public init(track: Track, analysis: TrackAnalysis, known: Double = 0.5) {
        self.track = track; self.analysis = analysis; self.known = known
        profile = TrackProfile(analysis)
    }
    var lead: String { track.artist.components(separatedBy: ", ")[0].lowercased() }
}

public enum SetPlanner {
    /// Как сойдутся два трека по темпу.
    public struct Step: Sendable {
        /// 0...1, где 1 = ложится бит в бит без заметного растяжения.
        public var tempo: Double
        public var harmony: Double
        /// Наибольшее растяжение одного из треков. nil = бит в бит не свести, нужен резкий переход.
        public var stretch: Double?
        public var good: Bool { tempo >= 0.6 }
        /// Тональность важна, только если треки звучат вместе.
        public var score: Double { stretch == nil ? tempo : tempo * (0.72 + 0.28 * harmony) }
    }

    /// Диджеи почти не тянут треки: в 86% реальных сведений меньше 5%, в 94,5% меньше 10% (Kim и др., ISMIR 2020).
    public static func ease(_ stretch: Double) -> Double {
        let p: [(Double, Double)] = [(0, 1), (0.03, 0.97), (0.05, 0.8), (0.07, 0.5), (0.09, 0.25)]
        guard stretch < 0.09 else { return 0.2 }
        let i = p.lastIndex { $0.0 <= stretch }!
        guard i + 1 < p.count else { return p[i].1 }
        return p[i].1 + (p[i + 1].1 - p[i].1) * (stretch - p[i].0) / (p[i + 1].0 - p[i].0)
    }

    public static func step(_ a: SetItem, _ b: SetItem) -> Step {
        let x = a.analysis.grid(at: a.analysis.duration * 0.6)
        let y = b.analysis.grid(at: (b.analysis.sections.first { $0.kind.hot }?.start ?? 0) + 0.1)
        let h = Planner.harmony(a.analysis, b.analysis)
        guard let m = Planner.meet(x, rate: 1, y) else {
            // Бит в бит нельзя. Чем ближе ощущаемый темп, тем мягче получится переход через барабаны.
            let far = abs(log(a.profile.felt / b.profile.felt))
            // До 17% разницы ещё спасает приём «Голос на бит»: тянется один голос, а не вся песня.
            let r = [1, 2, 0.5].map { abs(log(x.bpm / (y.bpm * $0))) }.min()!
            return Step(tempo: r < 0.16 && x.confidence > 0.5 && y.confidence > 0.5 ? 0.45 : max(0.05, 0.3 - far * 0.45), harmony: h, stretch: nil)
        }
        let s = max(abs(m.a - 1), abs(m.b - 1))
        var t = ease(s)
        // Биты совпали через половинный темп, но танцевать придётся вдвое быстрее или медленнее.
        let feel = abs(log2(a.profile.felt / b.profile.felt))
        if feel > 0.5 { t *= 0.65 }
        // Ровная бочка и рэп рядом звучат хуже, чем два похожих бита.
        t *= 1 - min(0.2, abs(a.profile.pulse - b.profile.pulse) * 0.35)
        return Step(tempo: t, harmony: h, stretch: s)
    }

    /// Сколько энергии нужно сейчас. `progress` 0...1 это место в вечере, `n` сколько песен уже сыграно.
    /// Вечер идёт волнами: три песни вверх, пик, потом передышка (совет Mixed In Key: пики и долины, а не ровная линия).
    public static func target(progress: Double, n: Int) -> Double {
        let p = min(1, max(0, progress))
        let base = p < 0.15 ? 0.45 + p / 0.15 * 0.15 : p < 0.8 ? 0.6 + (p - 0.15) / 0.65 * 0.12 : 0.74
        return min(0.95, max(0.25, base + [0, 0.06, 0.12, 0.16, -0.14][((n % 5) + 5) % 5]))
    }

    /// Оценка «поставить b после того, что уже играло». `past` от старых к новым, последняя песня играет сейчас.
    /// `n` это сколько песен сыграно всего, если `past` хранит только хвост.
    public static func score(_ b: SetItem, after past: [SetItem], progress: Double, n: Int? = nil, artists: Bool = true) -> (value: Double, why: [String]) {
        guard let a = past.last else { return (1 - abs(b.profile.level - target(progress: progress, n: 0)) + b.known * 0.3, ["начало"]) }
        let s = step(a, b)
        var v = s.score * 1.1, why: [String] = []
        if let k = s.stretch {
            why.append(k <= 0.03 ? "бит в бит" : k <= 0.06 ? "темп рядом" : "темп подтянуть")
            if s.harmony >= 0.9 { why.append("в тон") }
        } else { why.append("резкая смена") }

        // Похожесть на то, что играло последним: жанр, годы, язык, темп. Сбивает с толку не одна перемена, а все сразу.
        let alike = Similar.toSet(b, after: past)
        v += 0.7 * (alike - 0.5)
        if alike > 0.75 { why.append("похожа на то, что играет") }

        // Энергия: держимся волны, но без ям и скачков.
        let want = target(progress: progress, n: n ?? past.count), jump = b.profile.level - a.profile.level
        v += 0.45 * (1 - abs(b.profile.level - want) / 0.45)
        if jump < -0.35 { v -= 0.25 } else if jump > 0.45 { v -= 0.12 }
        if jump > 0.08 { why.append("поднимет") } else if jump < -0.08 { why.append("передышка") }

        // Две-три спокойных подряд это передышка, дальше люди садятся. С каждой следующей штраф растёт.
        let calm = past.reversed().prefix { $0.profile.level < 0.5 }.count
        if b.profile.level < 0.5, calm >= 2 { v -= 0.3 * Double(min(calm, 5) - 1) }
        // Вечер заканчивают сильной песней.
        if progress > 0.85, b.profile.level < 0.5 { v -= 0.6 }
        // Четыре одинаковых по темпу и биту подряд сливаются в одну песню.
        let same = past.suffix(4).filter { abs(log($0.profile.felt / b.profile.felt)) < 0.03 && $0.profile.dance == b.profile.dance }.count
        if same >= 4 { v -= 0.15 }

        // Один артист подряд, потом через одну и через две песни.
        if artists { for (i, x) in past.suffix(3).reversed().enumerated() where x.lead == b.lead { v -= [0.5, 0.25, 0.12][i]; break } }

        // Две-три новинки подряд можно, дальше нужен хит. Правило «6-7 хитов на 2-3 новинки».
        v += 0.25 * b.known
        if b.known < 0.4, past.suffix(2).filter({ $0.known < 0.4 }).count == 2 { v -= 0.25; why.append("давно без хита") }
        return (v, why)
    }

    /// Расставить песни так, чтобы соседние сводились, а энергия шла волнами. Первая остаётся на месте, если `keepFirst`.
    /// Сначала поиск лучом: держим несколько лучших начал и продлеваем каждое. Он жадный и оставляет неудобные песни на конец,
    /// поэтому потом переставляем куски по 1–5 песен, пока общая оценка растёт.
    public static func order(_ items: [SetItem], after past: [SetItem] = [], from: Double = 0, to: Double = 1, keepFirst: Bool = false, width: Int = 48) -> [SetItem] {
        guard items.count > 2 else { return items }
        typealias Way = (used: Set<Int>, list: [Int], value: Double)
        let n = items.count
        var ways: [Way] = keepFirst ? [([0], [0], 0)] : items.indices.map {
            ([$0], [$0], score(items[$0], after: past, progress: from).value)
        }
        while ways[0].list.count < n {
            var next: [Way] = []
            for w in ways {
                let tail = Array(past.suffix(4)) + w.list.map { items[$0] }
                let progress = from + (to - from) * Double(w.list.count) / Double(n)
                for i in items.indices where !w.used.contains(i) {
                    // Плохой стык штрафуем отдельно: одна яма портит вечер сильнее, чем радует одно идеальное сведение.
                    let s = score(items[i], after: tail, progress: progress, n: past.count + w.list.count).value - (step(tail.last!, items[i]).good ? 0 : 0.25)
                    next.append((w.used.union([i]), w.list + [i], w.value + s))
                }
            }
            next.sort { $0.value > $1.value }
            // Не держим одинаковые по составу и концу варианты.
            var seen = Set<[Int]>(), kept: [Way] = []
            for w in next {
                let key = w.used.sorted() + [w.list.last!]
                if seen.insert(key).inserted { kept.append(w) }
                if kept.count == width { break }
            }
            ways = kept
        }
        var best = ways[0].list, value = total(best.map { items[$0] }, after: past, from: from, to: to)
        let first = keepFirst ? 1 : 0, stop = Date.now.addingTimeInterval(1.5)
        var better = true
        while better, Date.now < stop {
            better = false
            var pick = best
            for i in first..<n { for len in 1...min(5, n - i) {
                var rest = best
                let part = Array(rest[i..<(i + len)])
                rest.removeSubrange(i..<(i + len))
                guard rest.count >= first else { continue }
                for j in first...max(first, rest.count) where j <= rest.count {
                    for p in len > 1 ? [part, part.reversed()] : [part] where j != i || p != part {
                        var way = rest
                        way.insert(contentsOf: p, at: j)
                        let v = total(way.map { items[$0] }, after: past, from: from, to: to)
                        if v > value + 1e-6 { value = v; pick = way; better = true }
                    }
                }
                if Date.now > stop { break }
            } }
            best = pick
        }
        return best.map { items[$0] }
    }

    /// Оценка всего порядка целиком.
    static func total(_ list: [SetItem], after past: [SetItem], from: Double, to: Double) -> Double {
        var tail = Array(past.suffix(5)), sum = 0.0
        for (k, x) in list.enumerated() {
            sum += score(x, after: tail, progress: from + (to - from) * Double(k) / Double(max(1, list.count)), n: past.count + k).value
            if let a = tail.last, !step(a, x).good { sum -= 0.25 }
            tail.append(x)
            if tail.count > 6 { tail.removeFirst() }
        }
        return sum
    }

    /// Хотят песню с другим темпом: какие одна-две песни поставить между, чтобы не рвать музыку. Пусто = можно сразу или мост не поможет.
    public static func bridge(from a: SetItem, to b: SetItem, using pool: [SetItem]) -> [SetItem] {
        let direct = step(a, b).score
        guard direct < 0.6 else { return [] }
        let free = pool.filter { $0.id != a.id && $0.id != b.id }
        var best: (list: [SetItem], value: Double) = ([], direct + 0.15)
        for x in free {
            // Мост нужен, только если каждый его шаг лучше прямого прыжка.
            let one = min(step(a, x).score, step(x, b).score)
            if one > best.value { best = ([x], one) }
        }
        if best.value >= 0.6, !best.list.isEmpty { return best.list }
        let first = free.map { ($0, step(a, $0).score) }.filter { $0.1 > 0.6 }.sorted { $0.1 > $1.1 }.prefix(12)
        let last = free.map { ($0, step($0, b).score) }.filter { $0.1 > 0.6 }.sorted { $0.1 > $1.1 }.prefix(12)
        for (x, u) in first { for (y, v) in last where x.id != y.id {
            let two = min(u, v, step(x, y).score) - 0.05
            if two > best.value { best = ([x, y], two) }
        } }
        return best.list
    }

    /// Сколько секунд держать песню. Куплет, припев и ещё немного; хит до второго припева; на пике короче.
    public static func dwell(known: Double, level: Double, progress: Double) -> ClosedRange<Double> {
        let peak = progress > 0.4 && progress < 0.9
        let short = peak ? 65.0 : 80, long = (known > 0.7 ? 165.0 : 130) + (level < 0.35 ? 20 : 0)
        return short...long
    }
}
