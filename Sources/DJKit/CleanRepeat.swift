import Foundation

extension MixTrack {
    /// Где те же слова начинаются отчётливее. Только совет, выбор строки не меняется.
    public func cleanerRepeat(for t: Double) -> Double? {
        guard stem, !words.isEmpty, t.isFinite, t >= 0,
              let line = sheet.first(where: { abs($0.time - t) < 0.025 }),
              line.words.count >= 2, line.next > t + 0.8,
              let late = words.first(where: { $0.upperBound > t + 0.04 }),
              late.lowerBound >= t + 0.50, late.lowerBound < min(t + 1.6, line.next - 0.15)
        else { return nil }

        // У одинаковых строк метка может гулять на долю секунды. На надёжной
        // сетке сравниваем начало в той же фазе такта, иначе берём время текста.
        let grid = analysis.grid(at: t)
        var best: Double?
        for other in sheet where abs(other.time - t) > 0.8 && other.words == line.words {
            let at = other.time
            guard abs((other.next - at) - (line.next - t)) <= 0.45,
                  let hit = words.first(where: { $0.lowerBound >= at - 0.20 }),
                  hit.lowerBound <= at + 0.15, hit.upperBound >= at + 0.09,
                  accent(hit.lowerBound...min(hit.upperBound, hit.lowerBound + 0.3)) > -8 else { continue }
            let distance = t - at
            let bars = (distance / grid.bar).rounded() * grid.bar
            let aligned = grid.confidence > 0.5 && at >= grid.start && at < grid.end && abs(bars - distance) < 0.30
            let shift = aligned ? bars : distance
            let onset = hit.lowerBound + shift, tail = late.lowerBound - shift
            guard abs(onset - t) <= 0.30, late.lowerBound - onset > 0.4,
                  accent(hit.lowerBound...(hit.lowerBound + 0.35)) > accent(onset...(onset + 0.35)) + 4,
                  words.contains(where: { $0.upperBound > tail + 0.08 && $0.lowerBound < tail + 0.18 }),
                  words.contains(where: { $0.upperBound > tail + 0.3 && $0.lowerBound < tail + 0.5 })
            else { continue }
            if abs(at - t) < abs((best ?? .infinity) - t) { best = at }
        }
        return best
    }

    public func cleanerRepeatHint(for t: Double) -> String? {
        guard let other = cleanerRepeat(for: t) else { return nil }
        let seconds = Int(other)
        return String(format: "Начало плохо отделилось. Чище на %d:%02d", seconds / 60, seconds % 60)
    }
}
