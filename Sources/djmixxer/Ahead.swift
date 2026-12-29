import DJKit
import SwiftUI

/// Сведение заранее в наушниках: какое место слушать, когда начать заново и когда замолчать. Сам звук считает `Phones`, зала он не касается.
@MainActor @Observable
final class AheadModel {
    /// Готовится или уже звучит.
    private(set) var on = false
    /// Что воткнуто в разъём мака.
    private(set) var jack: Speaker.Out?
    /// Играть каждое сведение самому, как только оно решено.
    var auto = UserDefaults.standard.bool(forKey: "aheadAuto") { didSet { UserDefaults.standard.set(auto, forKey: "aheadAuto"); if auto { heard = nil } } }
    var volume: Float = 0.7 { didSet { phones.volume = volume; UserDefaults.standard.set(volume, forKey: "aheadVolume") } }

    @ObservationIgnored let phones = Phones()
    @ObservationIgnored private unowned var model: AppModel!
    /// Какое сведение звучит, какое уже слушали и какое появилось только что.
    @ObservationIgnored private var playing: Key?
    @ObservationIgnored private var heard: Key?
    @ObservationIgnored private var fresh: (key: Key, at: Date)?
    /// Только для проверок: вместо разъёма мака.
    @ObservationIgnored var stand: Speaker.Out?

    /// Два плана с одинаковым ключом звучат одинаково.
    private struct Key: Equatable {
        var from: String, to: String, style: MixStyle, exit: Int, entry: Int, length: Int, drop: Int, tempo: Int
        init(_ p: TransitionPlan, _ a: String, _ b: String) {
            func ms(_ x: Double) -> Int { Int((x * 1000).rounded()) }
            from = a; to = b; style = p.style; exit = ms(p.exit); entry = ms(p.entry); length = ms(p.length); drop = ms(p.drop); tempo = ms(p.tempo)
        }
    }

    /// Что в сведении выбрал человек. Пока это не менялось, новый план появился только потому, что время идёт.
    private struct Choice: Equatable { var style: MixStyle?, moment: Int, line: Double?, enter: Double?, last: Double?, quit: Double?, replacing: Bool, tempo: Double }
    @ObservationIgnored private var chosen: Choice?
    private var choice: Choice {
        let a = model.current, b = model.next
        return Choice(style: model.style, moment: model.momentPicks, line: b.line, enter: b.enterAt, last: a.last, quit: a.quitAt, replacing: a.replacing, tempo: a.userTempo)
    }

    func begin(_ m: AppModel) {
        model = m
        if let v = UserDefaults.standard.object(forKey: "aheadVolume") as? Float { volume = v }
        phones.volume = volume
    }

    /// Что написать под отсчётом, пока звучит.
    var line: String? {
        guard on else { return nil }
        let n = phones.now
        if n.stage != .on { return "Готовлю для наушников" }
        return n.left > 0.1 ? "В наушниках: смена через " + clockText(n.left.rounded(.up)) : "В наушниках: уже новая песня"
    }

    // MARK: Пульс

    func look() {
        let s = model.mixer.sound, now = stand ?? s.jack
        if jack != now {
            let was = jack
            jack = now
            if now == nil { stop(); if was != nil { model.message = "Наушники вынуты" } }
            else { model.message = s.outs.contains { $0.uid == s.uid && $0.kind == .mac } ? "Наушники только для тебя, зал играет через мак. Если это колонки: «Звук» → «Вся музыка в разъём»" : "Наушники только для тебя, зал играет через «\(s.name)». Послушать сведение заранее: L" }
        }
        if on {
            let n = phones.now
            if n.stage == .off { on = false; playing = nil; if let t = n.trouble { model.message = t } }
        }
        // Зал начал сводить: заранее слушать уже нечего, а два сведения сразу только путают.
        guard model.phase != 2, let p = model.plan, let k = key(p) else { if on { stop() }; return }
        if on, let was = playing, was != k {
            // План сменил человек, а не время: место, которое слушаем, ещё впереди. Даём плану устояться и начинаем заново.
            guard was.from == k.from, was.to == k.to else { return stop() }
            guard Double(was.exit) / 1000 > model.current.clock.position + 1 else { return }
            // Ближайшее место подъехало, и программа взяла следующее. Дослушиваем начатое, иначе прослушка идёт по кругу без конца.
            guard chosen != choice else { fresh = nil; return }
            if fresh?.key != k { fresh = (k, .now) } else if Date.now.timeIntervalSince(fresh!.at) > 0.25 { start(p, k) }
        } else { fresh = nil }
        if auto, !on, jack != nil, model.armed != nil, heard != k, s.uid != jack?.uid, model.wait(p.exit) > 5 { start(p, k) }
    }

    private func key(_ p: TransitionPlan) -> Key? {
        guard let a = model.current.track, let b = model.next.track, model.current.prepared != nil, model.next.prepared != nil else { return nil }
        return Key(p, a.id, b.id)
    }

    // MARK: Кнопка

    func toggle() { on ? stop() : play() }

    func play() {
        guard let jack else { model.message = "Воткни наушники в мак: сведение заранее услышишь только ты"; return }
        guard model.phase != 2 else { model.message = "Уже свожу. Заранее послушаешь следующее"; return }
        guard model.mixer.sound.uid != jack.uid else { model.message = "Сейчас вся музыка идёт в этот разъём. Поменять: «Звук» → «Наушники только мне»"; return }
        guard model.next.prepared != nil, let p = model.plan, let k = key(p) else {
            model.message = model.next.track == nil ? "Сначала выбери следующую песню" : "Сведение ещё не готово, подожди пару секунд"
            return
        }
        // Место так близко, что послушать его не успеть. Пока ничего не решено, берём следующее.
        if model.armed == nil, model.playing[model.active], !model.current.picked, !model.current.replacing, model.wait(p.exit) < Phones.Take.wait(p) + 5,
           let later = model.plans.filter({ $0.exit > p.exit + 5 && model.wait($0.exit) > Phones.Take.wait($0) + 5 }).min(by: { $0.exit < $1.exit }), let q = key(later) {
            model.setMoment(later.moment)
            model.message = "Ближайшее место послушать не успеть, взял «\(later.moment.title)»"
            return start(later, q)
        }
        start(p, k)
    }

    func stop() {
        guard on else { return }
        on = false; playing = nil; fresh = nil
        phones.stop()
    }

    private func start(_ p: TransitionPlan, _ k: Key) {
        guard let jack, let a = model.current.prepared, let b = model.next.prepared else { return }
        // Немного старой песни перед сведением. Если зал уже близко, меньше: важнее успеть дослушать до смены.
        let spare = model.playing[model.active] ? model.wait(p.exit) - Phones.Take.wait(p) - 2 : 3
        let lead = max(2, min(3, spare)), i = p.from
        var trims = [Float](repeating: 1, count: 2), echoes = [0.3, 0.3]
        for (d, x) in [(i, a), (1 - i, b)] { trims[d] = x.analysis.trim; echoes[d] = x.analysis.main.beat * 0.75 }
        phones.play(.init(plan: p, start: p.exit - lead, tempo: model.current.userTempo, knobs: model.mixer.deck(i), trims: trims, echoes: echoes), from: model.mixer, to: jack.uid)
        on = true; playing = k; heard = k; chosen = choice; fresh = nil
    }
}

/// Круглая кнопка рядом с главной.
struct AheadButton: View {
    let model: AppModel
    var body: some View {
        let a = model.ahead, can = a.jack != nil && model.phase != 2 && model.next.prepared != nil
        Button(action: a.toggle) {
            Image(systemName: a.on ? "stop.fill" : "headphones").font(.system(size: 17, weight: .semibold)).contentTransition(.symbolEffect(.replace)).frame(width: 50, height: 50)
        }
        .buttonStyle(.tap).foregroundStyle(a.on ? Theme.ink : Theme.text.opacity(can ? 1 : 0.35))
        .glassEffect(.regular.tint(a.on ? Theme.tint(1 - model.active).mix(with: .white, by: 0.45).opacity(0.9) : .white.opacity(0.08)).interactive(), in: .circle)
        .help(a.on ? "Замолчать. Клавиша L" : a.jack == nil ? "Воткни наушники в мак, чтобы услышать сведение заранее" : "Послушать это сведение в наушниках. В зале не слышно. Клавиша L")
        .accessibilityLabel(a.on ? "Остановить наушники" : "Послушать сведение в наушниках")
    }
}

/// Часть окошка «Звук»: через что играет зал и что в наушниках.
struct AheadPanel: View {
    let model: AppModel
    let close: () -> Void
    var body: some View {
        let a = model.ahead, s = model.mixer.sound, halls = s.outs.filter { $0.kind != .jack }
        if halls.count > 1 {
            title("Зал играет через")
            ForEach(halls, id: \.uid) { o in ChoiceRow(title: o.name, icon: o.kind == .mac ? "laptopcomputer" : "hifispeaker.fill", on: o.uid == s.uid) { model.mixer.hall(o.uid); close() } }
        }
        title("Наушники в разъёме мака")
        if let j = a.jack {
            let mine = j.uid != s.uid
            ChoiceRow(title: "Наушники только мне", hint: "Слышно будущее сведение, зал играет как играл. Клавиша L", icon: "headphones", on: mine) { if !mine { model.mixer.jack(mine: true) }; close() }
            ChoiceRow(title: "Вся музыка в разъём", hint: "Если туда воткнуты колонки", icon: "speaker.wave.2.fill", on: !mine) { a.stop(); model.mixer.jack(mine: false); close() }
            if mine {
                ChoiceRow(title: "Играть мне каждое сведение", hint: "Само, как только пойдёт отсчёт", icon: "arrow.trianglehead.clockwise", on: a.auto) { a.auto.toggle() }
                HStack(spacing: 10) {
                    Image(systemName: "headphones").font(.system(size: 12)).foregroundStyle(Theme.dim).frame(width: 20)
                    VolumeBar(title: "Громкость в наушниках", tint: Theme.text.opacity(0.7), read: { a.volume }, write: { a.volume = $0 })
                }.padding(.horizontal, 10)
            }
        } else {
            Text("Не воткнуты. Воткни, и услышишь сведение раньше зала").font(.system(size: 12)).foregroundStyle(Theme.dim).padding(.horizontal, 10).padding(.bottom, 6)
        }
    }
    private func title(_ t: String) -> some View { Text(t).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.dim).padding(.horizontal, 10).padding(.top, 6) }
}
