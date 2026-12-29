import Foundation

/// Где на самом деле припев. Громкость об этом говорит плохо: многие песни одинаково громкие от начала до конца.
/// Текст говорит точно: припев это куплет, который повторяется в разных местах песни.
extension Lyrics {
    public var hooks: [ClosedRange<Double>] {
        guard synced, lines.count > 5 else { return [] }
        let sung = lines.indices.filter { !lines[$0].text.isEmpty && lines[$0].text != "♪" }
        guard sung.count > 5 else { return [] }
        let words = sung.map { i in Set(lines[i].text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let times = sung.map { lines[$0].time }
        func same(_ a: Int, _ b: Int) -> Bool {
            let x = words[a], y = words[b]
            guard !x.isEmpty, !y.isEmpty else { return false }
            return Double(x.intersection(y).count) / Double(x.union(y).count) >= 0.6
        }
        let n = sung.count
        // Сколько раз эта строчка вместе с соседней звучит в другом месте песни, дальше 20 секунд.
        var far = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var places: [Double] = []
            for j in 0..<n where abs(times[i] - times[j]) > 20 && same(i, j) {
                let pair = (i + 1 < n && j + 1 < n && same(i + 1, j + 1)) || (i > 0 && j > 0 && same(i - 1, j - 1))
                if pair, places.allSatisfy({ abs($0 - times[j]) > 20 }) { places.append(times[j]) }
            }
            far[i] = places.count
        }
        let length = lines.last!.time - lines[0].time
        func end(_ i: Int) -> Double {
            let k = sung[i]
            return min(k + 1 < lines.count ? lines[k + 1].time : times[i] + 5, times[i] + 7)
        }
        func blocks(_ need: Int) -> [ClosedRange<Double>] {
            var out: [ClosedRange<Double>] = []
            var i = 0
            while i < n {
                guard far[i] >= need else { i += 1; continue }
                var j = i
                // Одна чужая строчка внутри припева его не разрывает.
                while j + 1 < n, times[j + 1] - end(j) < 6, far[j + 1] >= need || (j + 2 < n && far[j + 2] >= need && times[j + 2] - end(j + 1) < 6) { j += 1 }
                if j > i, end(j) - times[i] >= 5 { out.append(times[i]...end(j)) }
                i = j + 1
            }
            return out
        }
        // Если повторяется почти всё, оставляем то, что повторяется чаще.
        for need in 1...4 {
            let b = blocks(need)
            if b.isEmpty { return [] }
            if b.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) <= length * 0.55 { return b }
        }
        return []
    }

    /// Цветом подсвечиваем только строчки припева.
    func marked() -> Lyrics {
        var l = self
        let h = hooks
        if synced, !h.isEmpty { for i in l.lines.indices { l.lines[i].hook = h.contains { $0.lowerBound - 0.1 <= l.lines[i].time && l.lines[i].time < $0.upperBound - 0.1 } } }
        return l
    }
}

extension TrackAnalysis {
    /// Разметка частей с учётом текста. Цветным может быть не больше примерно половины песни.
    /// `parts`: где, по мнению macOS, начинаются части. Нужно только песням без текста.
    public func shaped(_ lyrics: Lyrics?, parts: [Double] = []) -> TrackAnalysis { parted(lyrics, parts).edged() }

    private func parted(_ lyrics: Lyrics?, _ parts: [Double]) -> TrackAnalysis {
        var out = self
        let lyrics = lyrics?.fitted(to: duration)
        let loud = sections.filter { $0.kind == .chorus }
        let share = loud.reduce(0) { $0 + $1.end - $1.start } / max(1, duration)
        let hooks = lyrics?.hooks ?? []
        if hooks.isEmpty {
            // Текста со временем нет: припев это то, что в песне повторяется.
            var hot: [(ClosedRange<Double>, Section.Kind)] = []
            for r in repeats(parts: parts) { if let l = hot.last, r.lowerBound <= l.0.upperBound + 0.1 { hot[hot.count - 1].0 = l.0.lowerBound...max(l.0.upperBound, r.upperBound) } else { hot.append((r, .chorus)) } }
            if !hot.isEmpty {
                // Место, где бит ударил после тишины, тоже показываем.
                for s in loud where level(s.start, s.end) - level(s.start - main.bar * 4, s.start) > 0.35 && s.end - s.start > main.bar * 2.5 && !hot.contains(where: { $0.0.lowerBound < s.end - 0.1 && $0.0.upperBound > s.start + 0.1 }) { hot.append((s.start...s.end, .drop)) }
                out.sections = cut(hot.sorted { $0.0.lowerBound < $1.0.lowerBound })
                return out
            }
            guard share > 0.55 else { return self }
            // Всё громкое и подсказки в тексте нет: берём только подъёмы, где после тихого места бьёт со всей силы.
            out.sections = cut(rises(loud, limit: 0.45).map { ($0, .chorus) })
            return out
        }
        // Припевы из текста ставим на границы тактов.
        var hot: [(ClosedRange<Double>, Section.Kind)] = []
        for h in hooks {
            let g = grid(at: h.lowerBound + 0.1)
            let f = (h.lowerBound - g.firstDownbeat) / g.bar
            let start = max(0, g.firstDownbeat + (f - f.rounded(.down) > 0.6 ? f.rounded(.up) : f.rounded(.down)) * g.bar)
            let end = min(duration, max(start + g.bar * 2, g.barTime(g.barIndex(h.upperBound))))
            guard end - start > 0.5 else { continue }
            if let l = hot.last, start <= l.0.upperBound + 0.1 { hot[hot.count - 1].0 = l.0.lowerBound...max(end, l.0.upperBound) } else { hot.append((start...end, .chorus)) }
        }
        if hot.isEmpty { return parted(nil, parts) }
        // Громкие места без голоса это дропы: в них тоже хорошо влетать.
        let vocals = lyrics?.vocals ?? []
        func voice(_ a: Double, _ b: Double) -> Double { vocals.reduce(0) { $0 + max(0, min(b, $1.upperBound) - max(a, $1.lowerBound)) } / max(0.1, b - a) }
        let quiet = loud.flatMap { s -> [Section] in
            // Бит ударил после тишины, а поют мало: это дроп целиком, даже если голос где-то мелькает.
            if level(s.start, s.end) - level(s.start - main.bar * 4, s.start) > 0.35, voice(s.start, s.end) < 0.6,
               !hot.contains(where: { $0.0.lowerBound < s.end - 1 && $0.0.upperBound > s.start + 1 }) { return [s] }
            var parts: [Section] = [], from = s.start
            for v in (vocals + hot.map(\.0)).sorted(by: { $0.lowerBound < $1.lowerBound }) where v.upperBound > from && v.lowerBound < s.end {
                if v.lowerBound - from > main.bar * 3.5 { parts.append(.init(start: from, end: v.lowerBound, kind: .drop, energy: s.energy)) }
                from = max(from, v.upperBound)
            }
            if s.end - from > main.bar * 3.5 { parts.append(.init(start: from, end: s.end, kind: .drop, energy: s.energy)) }
            return parts
        }
        let used = hot.reduce(0) { $0 + $1.0.upperBound - $1.0.lowerBound } / duration
        for r in rises(quiet, limit: max(0, 0.6 - used)) {
            let g = grid(at: r.lowerBound + 0.1)
            let a = g.barTime(g.barIndex(r.lowerBound)), b = g.barTime(g.barIndex(r.upperBound))
            if a >= 0, b - a > g.bar * 2.5, min(b, duration) > a, level(a, b) > 0.7, !hot.contains(where: { $0.0.lowerBound < b - 0.1 && $0.0.upperBound > a + 0.1 }) { hot.append((a...min(b, duration), .drop)) }
        }
        out.sections = cut(hot.sorted { $0.0.lowerBound < $1.0.lowerBound })
        return out
    }

    private func level(_ a: Double, _ b: Double) -> Double {
        let v = zip(barStarts, barEnergy).filter { $0.0 >= a - 0.05 && $0.0 < b - 0.05 }.map { Double($0.1) }
        return v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count)
    }

    /// Самые яркие подъёмы: насколько громче стало по сравнению с четырьмя тактами до. Не длиннее 16 тактов каждый.
    private func rises(_ s: [Section], limit: Double) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = [], used = 0.0
        let bar = main.bar
        let ranked = s.map { x in (x, level(x.start, min(x.end, x.start + bar * 8)) - (x.start < bar ? 0.4 : level(x.start - bar * 4, x.start))) }.sorted { $0.1 > $1.1 }
        for (x, jump) in ranked {
            guard x.end > x.start else { continue }
            let r = x.start...min(x.end, x.start + bar * 16), len = r.upperBound - r.lowerBound
            if (jump > 0.08 || out.isEmpty), used + len <= limit * duration { out.append(r); used += len }
        }
        return out.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Врезает яркие места в разметку. Остальное становится куплетом, проигрышем, вступлением или концовкой.
    private func cut(_ hot: [(ClosedRange<Double>, Section.Kind)]) -> [Section] {
        var out: [Section] = []
        func fill(_ a: Double, _ b: Double) {
            guard b - a > 0.05 else { return }
            var edges = sections.map(\.start).filter { $0 > a + main.bar * 2.5 && $0 < b - main.bar * 2.5 }
            edges = [a] + edges + [b]
            for (x, y) in zip(edges, edges.dropFirst()) {
                let e = level(x, y)
                out.append(.init(start: x, end: y, kind: e < 0.3 ? .breakdown : .calm, energy: Float(e)))
            }
        }
        var at = 0.0
        for (r, kind) in hot {
            fill(at, r.lowerBound)
            out.append(.init(start: r.lowerBound, end: r.upperBound, kind: kind, energy: Float(level(r.lowerBound, r.upperBound))))
            at = r.upperBound
        }
        fill(at, duration)
        out[0].start = 0
        out[out.count - 1].end = duration
        if out.count > 1 {
            if !out[0].kind.hot, out[0].end < duration * 0.3 { out[0].kind = .intro }
            let l = out.count - 1
            if !out[l].kind.hot, out[l].start > duration * 0.6 { out[l].kind = .outro }
        }
        return out
    }
}

extension TrackAnalysis.Section.Kind {
    /// Самые яркие места: сюда целимся вторым треком и их красим цветом.
    public var hot: Bool { self == .chorus || self == .drop }
}

extension Lyrics {
    /// Текст бывает от другой версии песни, длиннее этой. Тогда времени строк верить нельзя: оставляем слова без привязки.
    /// Если за конец вышла только последняя строчка, просто убираем её.
    public func fitted(to duration: Double) -> Lyrics {
        guard synced else { return self }
        var l = self
        if lines.count(where: { $0.time > duration + 3 && !$0.text.isEmpty }) >= 2 { l.synced = false; return l }
        l.lines = lines.filter { $0.time < duration - 0.3 }
        if l.lines.isEmpty { l.lines = lines; l.synced = false }
        return l
    }
}
