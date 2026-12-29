import Foundation

/// Где в песне поют, для глаз: на дорожках эти места яркие, а музыка без слов спокойная.
public enum Singing {
    /// Отдельные слова сливаются в куски: щели короче четверти секунды на дорожке только рябят.
    public static func joined(_ r: [ClosedRange<Double>], gap: Double = 0.25) -> [ClosedRange<Double>] {
        r.filter { $0.lowerBound.isFinite && $0.upperBound.isFinite }.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { out, x in
            if let l = out.last, x.lowerBound < l.upperBound + gap { out[out.count - 1] = l.lowerBound...max(l.upperBound, x.upperBound) } else { out.append(x) }
        }
    }

    /// Текст знает только начало строчки, а где её допели, считает наугад. Если macOS слышала голос, лишнее отрезаем.
    /// Когда они расходятся слишком сильно, верим тексту: пусть лучше горит чуть дольше, чем пропадёт строчка.
    public static func trimmed(_ lines: [ClosedRange<Double>], heard: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        func total(_ r: [ClosedRange<Double>]) -> Double { r.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        let both = lines.flatMap { l in heard.compactMap { h in
            let a = max(l.lowerBound, h.lowerBound - 0.3), b = min(l.upperBound, h.upperBound + 0.3)
            return b > a + 0.1 ? a...b : nil
        } }
        return total(both) >= total(lines) * 0.6 ? both : lines
    }

    /// 0...1: насколько ярко место `t`. Края мягкие. `k` помнит кусок с прошлого раза: полоски идут слева направо, и искать каждый раз заново не надо.
    @inline(__always) public static func level(_ t: Double, _ r: UnsafeBufferPointer<ClosedRange<Double>>, _ k: inout Int) -> Double {
        while k < r.count, r[k].upperBound + 0.06 < t { k += 1 }
        guard k < r.count else { return 0 }
        return max(0, min(1, (min(t - r[k].lowerBound, r[k].upperBound - t) + 0.06) / 0.12))
    }
}

extension Prepared {
    /// nil: где поют, неизвестно, и выделять нечего. Пусто не бывает: песня совсем без слов тоже даёт nil.
    func voicePlaces() -> [ClosedRange<Double>]? {
        let m = mix
        if !m.words.isEmpty { return Singing.joined(m.words) }
        guard !m.voiceUnknown, !m.vocals.isEmpty else { return nil }
        let heard = map == nil && lyrics?.synced == true ? ear?.voice.filter { $0.end > $0.start }.map { $0.start...$0.end } ?? [] : []
        return Singing.joined(heard.isEmpty ? m.vocals : Singing.trimmed(m.vocals, heard: heard))
    }
}
