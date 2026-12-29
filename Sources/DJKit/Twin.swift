import Foundation

/// Одна спетая строчка: когда начинается, когда следующая и из каких слов. Нужна, чтобы искать общие слова двух песен.
public struct SungLine: Sendable {
    public var time: Double, next: Double, words: [String], hook: Bool
}

/// Общее слово двух песен. Старая поёт его в строчке, новая с него начинает. Диджеи так и подбирают связки:
/// слово зацикливают, круги становятся всё короче, и на том же слове вступает новая песня.
public struct Twin: Sendable, Equatable {
    /// Как показать человеку.
    public var word: String
    /// Строчка старой песни и начало следующей.
    public var line: Double, next: Double
    /// Слово стоит в начале строчки. Иначе она им кончается.
    public var head: Bool
    /// Строчка новой песни, которая начинается с этого слова.
    public var sing: Double
    /// 0...1: насколько слово заметное.
    public var weight: Double
}

extension Lyrics {
    /// Строчки по словам. Без времени строк связку не построить.
    public func sungLines(_ duration: Double) -> [SungLine] {
        guard synced else { return [] }
        let l = lines.filter { !$0.silent }
        return l.indices.map { i in
            SungLine(time: l[i].time, next: i + 1 < l.count ? l[i + 1].time : min(duration, l[i].time + 6), words: Twin.split(l[i].text), hook: l[i].hook)
        }
    }
}

extension Twin {
    /// Слова, которые есть в каждой песне: связка на них никого не удивит.
    private static let common: Set<String> = Set("""
        если когда только чтобы потом может этот этого этой была были было будет будешь есть меня тебя тебе мной тобой себя себе него ними нами вами твой твоя твои твою мой моя мою мои \
        очень просто даже больше опять тоже уже надо нету нет так как что это кто где там тут все всё мы ты он она они или для без над под про при ещё еще если вот ведь пусть пока через \
        your youre with that this what when just have like dont cant wont they them then than from been were will gonna wanna there here some know yeah and the for you are but not all out
        cause come take tell look back theres youve weve ive right still keep hold lets aint over well make made even much more very been going into only every everybody everywhere give gave say said \
        теперь каждый каждую здесь сейчас чтоб такой такая такие между делать буду будем своих свои своей свою своё весь вся всю всего всем который которые кто-то что-то где-то снова-то зачем почему \
        хочу давай скажи please
        сегодня знаешь знаю хочешь можно можешь могу никто ничего некому тогда такое этом эти того тому чего кого ведь ладно
        """.split { $0 == " " || $0 == "\n" }.map { plain(String($0)) })

    static func plain(_ s: String) -> String { s.lowercased().replacing("ё", with: "е").filter { $0.isLetter || $0.isNumber } }
    /// Подпевки в скобках поёт другой голос, поэтому их не считаем.
    static func split(_ s: String) -> [String] {
        s.replacing(/[\(\[].*?[\)\]]/, with: " ").split { $0.isWhitespace || $0 == "-" || $0 == "—" || $0 == "," || $0 == "." }.map { plain(String($0)) }.filter { !$0.isEmpty }
    }
    private static func value(_ w: String) -> Double { w.count < 4 || common.contains(w) || Lyrics.isRude(w) ? 0 : min(0.9, 0.55 + 0.07 * Double(w.count - 4)) }

    /// Все связки: `a` уходит, `b` вступает. Сначала самые заметные.
    public static func find(_ a: [SungLine], _ b: [SungLine], until: Double) -> [Twin] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var heads: [String: [(SungLine, Double)]] = [:]
        for l in b where l.time < until && !l.words.isEmpty {
            heads[l.words[0], default: []].append((l, 1))
            // «Я никогда», «и снова»: короткое слово впереди не мешает.
            if l.words.count > 1, l.words[0].count <= 2 { heads[l.words[1], default: []].append((l, 0.85)) }
        }
        var out: [Twin] = []
        for x in a {
            guard let first = x.words.first, let last = x.words.last else { continue }
            for (w, head) in first == last || x.words.count == 1 ? [(last, false)] : [(last, false), (first, true)] {
                guard let same = heads[w], case let v = value(w), v > 0 else { continue }
                for (l, share) in same {
                    var weight = v * share + (l.hook ? 0.1 : 0) + (x.hook ? 0.05 : 0), show = w
                    // Совпали сразу два слова: это уже цитата.
                    if !head, x.words.count > 1, l.words.count > 1, share < 1, l.words[0] == x.words[x.words.count - 2] { weight += 0.15; show = l.words[0] + " " + w }
                    if head, x.words.count > 1, l.words.count > 1, share == 1, l.words[1] == x.words[1] { weight += 0.15; show = w + " " + l.words[1] }
                    out.append(Twin(word: show, line: x.time, next: x.next, head: head, sing: l.time, weight: min(1, weight)))
                }
            }
        }
        return out.sorted { ($0.weight, -$0.line) > ($1.weight, -$1.line) }
    }
}

extension MixTrack {
    /// Лучшие связки с песней `b`, до которых ещё можно успеть.
    public func twins(with b: MixTrack, after t: Double = 0) -> [Twin] {
        Twin.find(sheet.filter { $0.next > t }, b.sheet, until: b.analysis.duration * 0.65)
    }
}
