import Foundation

/// Место, с которого новый трек вступает по желанию человека.
public struct Door: Sendable, Equatable {
    /// Начало такта: сюда должна прийти смена.
    public var bar: Double
    /// Первый звук голоса. Бывает чуть раньше такта: это затакт, его нельзя обрезать.
    public var sing: Double
    /// Выбрали строчку текста: важно, с какого слова новую песню станет слышно. Иначе выбрали место, где она становится главной.
    public var line = false
    public init(bar: Double, sing: Double, line: Bool = false) { self.bar = bar; self.sing = sing; self.line = line }
}

/// Строчка уходящего трека, после которой он должен уйти: когда её начинают петь и когда начинается следующая.
public struct Leave: Sendable, Equatable {
    public var line: Double, next: Double
    /// Выбрали не слова, а мелодию: она доиграет, и до следующих слов песня уйдёт.
    public var melody: Bool
    /// Выбрали не строчку, а место на дорожке: песня уйдёт ровно на этом такте.
    public var bar: Double?
    /// С первого звука этой строки заменить вокал, сохранив музыку.
    public var replace = false
    public init(line: Double, next: Double, melody: Bool = false, replace: Bool = false) {
        self.line = line; self.next = next; self.melody = melody; self.replace = replace
    }
    public init(bar: Double) { line = bar; next = bar; melody = false; self.bar = bar }
}

extension MixTrack {
    /// Последний звук строчки: по отделённому голосу, а без него по тексту.
    public func end(of l: Leave) -> Double {
        if let bar = l.bar { return bar }
        let next = min(l.next, analysis.duration)
        if let w = words.last(where: { $0.lowerBound > l.line - 0.3 && $0.lowerBound < next - 0.25 }) { return min(w.upperBound, next + 0.3) }
        return vocals.first { $0.lowerBound < l.line + 0.3 && $0.upperBound > l.line + 0.3 }.map { min($0.upperBound, next) } ?? next
    }

    /// Такты, на которых можно уйти после этой строчки, и насколько каждый хорош.
    func marks(after l: Leave) -> [(time: Double, strength: Double)] {
        if let bar = l.bar { return [(bar, 0.8)] }
        if l.melody {
            // Следующая строчка начаться не должна, а голос слышен чуть раньше её времени.
            let stop = min(l.next, analysis.duration) - 0.4, g = analysis.grid(at: max(0, stop)), last = g.firstDownbeat + ((stop - g.firstDownbeat) / g.bar).rounded(.down) * g.bar
            return (0..<3).map { (time: last - Double($0) * g.bar, strength: 0.8 - Double($0) * 0.1) }.filter { $0.time > l.line + 0.3 && $0.time < analysis.duration - 0.5 }
        }
        let end = end(of: l), g = analysis.grid(at: min(end, analysis.duration - 1)), k = ((end - g.firstDownbeat) / g.bar).rounded(.down)
        let before = g.firstDownbeat + k * g.bar, after = before + g.bar
        // Чуть опоздавшее слово допоётся поверх нового трека, если голос отделён. Ждать лишний такт и слушать чужую строчку хуже.
        var out = [(time: after, strength: 0.8 - max(0, after - l.next - 0.2) * 0.4)]
        // Уйти раньше последнего слова можно, только если голос один дотянет ровно до конца строчки. Слитный рэп так не допеть.
        func reaches(_ t: Double) -> Bool { end - t < 0.3 || stem && t + (closing(at: t, within: g.beat * 2.5) ?? -9) > end - 0.3 }
        if reaches(before) { out.append((before, 0.8 - (end - before) * 0.1)) }
        let half = before + g.bar / 2
        if reaches(half) { out.append((half, 0.45)) }
        return out.filter { $0.time > l.line + 0.3 && $0.time < analysis.duration - 0.5 }
    }
}

extension TrackAnalysis {
    /// Человек нажал на строчку текста: вступаем с такта, в котором она начинается.
    /// Если голос заходит в самом конце такта, смена приходится на следующий, а голос слышно чуть раньше.
    public func door(line t: Double) -> Door {
        let g = grid(at: t + 0.1), n = (t - g.firstDownbeat) / g.bar, f = n - n.rounded(.down)
        var bar = g.firstDownbeat + (f > 0.6 ? n.rounded(.up) : n.rounded(.down)) * g.bar
        while bar < 0 { bar += g.bar }
        return Door(bar: bar, sing: t, line: true)
    }

    /// Человек поставил иглу на дорожке: берём ближайший такт.
    public func door(near t: Double) -> Door {
        let g = grid(at: t + 0.1)
        var bar = g.barTime(g.barIndex(t))
        while bar < 0 { bar += g.bar }
        return Door(bar: bar, sing: bar)
    }

    /// Такт, на котором песне уйти, если показали сюда. Не с самого начала и не в последнюю секунду.
    public func exitBar(near t: Double) -> Double {
        let end = duration - 2, g = grid(at: min(max(0, t), end)), bar = g.barTime(g.barIndex(t))
        return min(max(bar, g.barTime(4)), g.barTime(Int(((end - g.firstDownbeat) / g.bar).rounded(.down))))
    }

    /// Позже вступать нет смысла: песня почти кончилась.
    public var lastDoor: Double { duration - 25 }
}
