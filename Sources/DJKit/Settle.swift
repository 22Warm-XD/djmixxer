import Foundation

/// Где музыка меняется на самом деле. Разбор ищет части по тактам и иногда промахивается на такт: припев помечен, а бит бьёт только через четыре удара.
/// Тогда сведение приходит в пустоту. Поэтому каждую границу ещё раз сверяем с самой музыкой.
struct Turns {
    private let sums: [[UInt32]], tops: [Double]

    init(_ a: TrackAnalysis) {
        let waves = [a.waveLow, a.waveMid, a.waveHigh]
        sums = waves.map { w in var s: UInt32 = 0; return [0] + w.map { s += UInt32($0); return s } }
        tops = waves.map { w in
            var count = [Int](repeating: 0, count: 256), left = w.count / 20
            for x in w { count[Int(x)] += 1 }
            for v in stride(from: 255, through: 1, by: -1) { left -= count[v]; if left <= 0 { return Double(v) + 1 } }
            return 1
        }
    }

    private func mean(_ k: Int, _ from: Double, _ to: Double) -> Double {
        let s = sums[k], i = max(0, Int(from * TrackAnalysis.waveRate)), j = min(s.count - 1, Int(to * TrackAnalysis.waveRate))
        return j > i ? Double(s[j] - s[i]) / Double(j - i) / tops[k] : 0
    }
    /// Насколько музыка после `t` непохожа на музыку до него. 0 = такая же, около единицы = бит включился или пропал.
    func size(at t: Double, over d: Double) -> Double {
        (0..<3).reduce(0) { $0 + abs(mean($1, t, t + d) - mean($1, t - d, t)) }
    }
}

extension TrackAnalysis {
    /// Граница части переезжает на соседний такт, если музыка заметно сильнее меняется там.
    func edged() -> TrackAnalysis {
        guard sections.count > 1, !waveLow.isEmpty else { return self }
        var out = self
        let turns = Turns(self)
        for i in 1..<sections.count {
            let t = sections[i].start, g = grid(at: t + 0.1)
            // На стыке двух темпов и вне сетки двигать нечего.
            guard g.confidence > 0.5, t > g.start + g.bar * 2, abs(t - g.barTime(g.barIndex(t))) < 0.05 else { continue }
            let here = turns.size(at: t, over: g.bar)
            guard let best = [-g.bar, g.bar].map({ (t + $0, turns.size(at: t + $0, over: g.bar)) }).max(by: { $0.1 < $1.1 }), best.1 > here * 1.5 + 0.08,
                  best.0 - out.sections[i - 1].start >= g.bar * 1.9, sections[i].end - best.0 >= g.bar * 1.9 else { continue }
            out.sections[i].start = best.0
            out.sections[i - 1].end = best.0
        }
        return out
    }

    /// Первый удар такта. Музыка почти всегда меняется именно на него, но такие перемены бывают и посреди такта, поэтому нужен второй голос:
    /// начала строчек или мнение macOS. Одного голоса мало: на 1047 песнях он ошибался почти в половине случаев.
    func counted(_ ear: Ear?, _ lyrics: Lyrics?) -> TrackAnalysis {
        let g = main, n = Int((g.end - g.firstDownbeat) / g.beat)
        guard grids.count == 1, g.confidence > 0.5, n > 64, !waveLow.isEmpty else { return self }
        let turns = Turns(self), size = (0..<n).map { turns.size(at: g.firstDownbeat + Double($0) * g.beat, over: g.beat * 2) }
        var vote = [0.0, 0, 0, 0]
        for i in 8..<(n - 8) where size[i] > 0.3 && size[i] == size[(i - 3)...(i + 3)].max()! { vote[i % 4] += size[i] * size[i] }
        let all = vote.reduce(0, +), k = vote.indices.max { vote[$0] < vote[$1] }!
        guard k != 0, all > 0.8, vote[k] > all * 0.6 else { return self }
        func place(_ t: Double) -> Int { let b = Int(((t - g.firstDownbeat) / g.beat).rounded()); return ((b % 4) + 4) % 4 }
        var agreed = false
        if let bars = ear?.bars.filter({ $0 >= 0 && $0 <= duration + 1 }), bars.count > 10 {
            let same = Double(bars.count { place($0) == k }) / Double(bars.count), mine = Double(bars.count { place($0) == 0 }) / Double(bars.count)
            if mine > 0.7 { return self }
            agreed = same > 0.7
        }
        if !agreed, let l = lyrics?.fitted(to: duration), l.synced {
            let sung = l.lines.filter { !$0.text.isEmpty }.map(\.time).filter { $0 > g.start && $0 < g.end }
            func near(_ q: Int) -> Double { Double(sung.count { let x = ($0 - g.firstDownbeat) / g.beat - Double(q), p = x - (x / 4).rounded(.down) * 4; return p > 2.9 || p < 0.6 }) / Double(max(1, sung.count)) }
            agreed = sung.count >= 12 && near(k) > near(0) + 0.15 && (0..<4).allSatisfy { near($0) <= near(k) + 0.05 }
        }
        guard agreed else { return self }
        var out = self, first = g.firstDownbeat + Double(k) * g.beat
        while first > g.bar * 0.99 { first -= g.bar }
        out.grids[0].firstDownbeat = first
        return out.rebarred()
    }
}
