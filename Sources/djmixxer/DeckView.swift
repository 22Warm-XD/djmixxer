import DJKit
import MixCore
import SwiftUI

struct DeckView: View {
    let model: AppModel
    let deck: DeckModel
    @State private var target = false
    @AppStorage("knobs") private var knobs = false
    private var i: Int { deck.index }
    private var tint: Color { Theme.tint(i) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            Overview(model: model, deck: deck).frame(height: 34)
            LyricsView(model: model, deck: deck, tint: tint).frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 11)
        .panel(glow: deck.track == nil ? nil : tint)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(tint.opacity(target ? 0.9 : 0), lineWidth: 2))
        .dropDestination(for: Track.self) { t, _ in if let f = t.first { model.load(f, on: i) }; return true } isTargeted: { target = $0 }
        .dropDestination(for: URL.self) { u, _ in model.addFiles(u, toDeck: i); return true } isTargeted: { target = $0 }
    }

    var header: some View {
        HStack(spacing: 12) {
            Cover(url: deck.track?.coverURL(200), tint: tint)
                .frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(deck.track?.fullTitle ?? (i == model.active ? "Первый трек" : "Следующий трек"))
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(deck.track == nil ? Theme.dim : Theme.text).lineLimit(1)
                if let t = deck.track {
                    Button { model.openArtist(of: t) } label: { Text(t.artist).font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1) }.buttonStyle(.tap).help("Открыть артиста")
                } else { Text("Щёлкни дважды по треку в списке").font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1) }
                if deck.prepared?.lyrics?.rude == true || deck.track?.explicit == true || deck.rude && model.hides(deck) {
                    if deck.rude {
                        let hidden = model.hides(deck)
                        Button { model.setBlur(!hidden, only: deck) } label: {
                            HStack(spacing: 5) {
                                if deck.blurring { ProgressView().controlSize(.mini) } else { Image(systemName: hidden ? "eye.slash.fill" : "exclamationmark.triangle.fill") }
                                Text(!hidden ? "Вырезать мат" : deck.blurring ? "Ищу мат…" : deck.shaky ? "Мат мог остаться" : deck.patches?.isEmpty == true ? "Мат не нашёл" : "Мат вырезан")
                            }
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(hidden ? Theme.text : .yellow)
                            .padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill((hidden ? Color.white : .yellow).opacity(0.14)))
                        }
                        .buttonStyle(.tap).help("Только эта песня: убирает голос на русском мате. Для всех песен сразу есть кнопка у поиска и клавиша B")
                    } else {
                        Label("Есть мат", systemImage: "exclamationmark.triangle.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(.yellow)
                    }
                }
            }
            Spacer(minLength: 4)
            if deck.loading { ProgressView().controlSize(.small) }
            if let a = deck.prepared?.analysis {
                VStack(alignment: .trailing, spacing: 2) {
                    // Невидимая строчка держит место, поверх неё живут настоящие цифры.
                    left(a.duration >= 600 ? "00:00" : "0:00").hidden().overlay {
                        Live(read: { clockText(a.duration - deck.clock.position) }) { t in left(t).fixedSize().frame(maxWidth: .infinity, alignment: .trailing) }
                    }
                    HStack(spacing: 5) { arrow(1); tempo(a.main.bpm * 1.08 > 99.9 ? 100 : 90, a.key) }.hidden().overlay {
                        Live(read: { Pace(bpm: (a.grid(at: deck.clock.position).bpm * Double(deck.clock.state.params.7) * 10).rounded() / 10, trend: deck.clock.trend) }) { p in
                            HStack(spacing: 5) {
                                if p.trend != 0 { arrow(p.trend) }
                                tempo(p.bpm, a.key)
                            }.fixedSize().frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                }
                .help("Темп и тональность. Зелёная стрелка: темп растёт, красная: падает. Соседние номера тональностей хорошо звучат вместе")
            }
        }
    }

    private struct Pace: Equatable { var bpm: Double, trend: Int }
    private func arrow(_ trend: Int) -> some View {
        Image(systemName: trend > 0 ? "arrow.up" : "arrow.down").font(.system(size: 13, weight: .heavy)).foregroundStyle(trend > 0 ? Color.green : .red)
            .accessibilityLabel(trend > 0 ? "Темп растёт" : "Темп падает")
    }
    private func left(_ t: String) -> some View { Text("−" + t).font(.system(size: 20, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text) }
    private func tempo(_ v: Double, _ key: String) -> some View { Text("\(v, specifier: "%.1f") уд/мин · \(key)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.dim) }

    @ViewBuilder private var controls: some View {
        if knobs { allControls } else {
            HStack(spacing: 12) {
                Button { model.togglePlay(i) } label: {
                    PlayIcon(on: model.playing[i]).font(.system(size: 13, weight: .semibold)).frame(width: 52, height: 28)
                }
                .buttonStyle(.tap).glassEffect(.regular.tint(tint.opacity(model.playing[i] ? 0.55 : 0.2)).interactive(), in: .capsule)
                .disabled(model.phase == 2 && !model.playing[i]).help(model.playing[i] ? "Пауза" : model.phase == 2 ? "Сейчас начнётся сама" : "Включить эту песню прямо сейчас, без сведения").accessibilityLabel(model.playing[i] ? "Пауза" : "Играть")
                Image(systemName: "speaker.wave.2.fill").font(.system(size: 10)).foregroundStyle(Theme.dim).padding(.trailing, -5)
                VolumeBar(title: "Громкость этого трека", tint: tint, read: { deck.clock.state.params.0 }, write: { model.mixer.set(i, DJ_FADER, $0) }, live: model.phase == 2, small: true)
                    .frame(width: 130)
                Spacer(minLength: 0)
            }
            .disabled(deck.prepared == nil).opacity(deck.prepared == nil ? 0.4 : 1)
        }
    }

    private var allControls: some View {
        HStack(alignment: .center, spacing: 10) {
            Button { model.togglePlay(i) } label: {
                PlayIcon(on: model.playing[i]).font(.system(size: 18, weight: .semibold)).frame(width: 46, height: 46)
            }
            .buttonStyle(.tap).glassEffect(.regular.tint(tint.opacity(model.playing[i] ? 0.55 : 0.2)).interactive(), in: .circle)
            .help(model.playing[i] ? "Пауза" : "Играть")

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach([4, 8], id: \.self) { n in
                        chip(on: deck.loopBeats == n, "repeat", "\(n)", "Повторять \(n) \(n == 4 ? "удара" : "ударов")") { model.toggleLoop(i, beats: n) }
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                knob("Бас", DJ_LOW, 0...2, 1, "Бас")
                knob("Серед", DJ_MID, 0...2, 1, "Середина и голос")
                knob("Верх", DJ_HIGH, 0...2, 1, "Верхние частоты")
                knob("Фильтр", DJ_FILTER, -1...1, 0, "Фильтр: влево под воду, вправо как из телефона")
                knob("Эхо", DJ_ECHO, 0...1, 0, "Эхо")
                knob("Звук", DJ_FADER, 0...1, 1, "Громкость деки")
            }
        }
        .disabled(deck.prepared == nil)
        .opacity(deck.prepared == nil ? 0.4 : 1)
    }

    private func chip(on: Bool, _ icon: String, _ text: String?, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) { Image(systemName: icon); if let text { Text(text).monospacedDigit() } }
                .font(.system(size: 11, weight: .semibold)).frame(minWidth: 30, minHeight: 24).padding(.horizontal, 5)
                .foregroundStyle(on ? Theme.ink : Theme.text)
                .background(Capsule().fill(on ? tint : .white.opacity(0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(.tap).help(help).accessibilityLabel(help)
    }

    private func knob(_ title: String, _ p: Param, _ r: ClosedRange<Float>, _ n: Float, _ help: String) -> some View {
        Knob(title: title, help: help, range: r, neutral: n, tint: tint, read: {
            let s = deck.clock.state.params
            return switch p { case DJ_LOW: s.1; case DJ_MID: s.2; case DJ_HIGH: s.3; case DJ_FILTER: s.4; case DJ_ECHO: s.5; default: s.0 }
        }, write: { model.mixer.set(i, p, $0) })
    }
}

/// Пауза и «играть» мягко сменяют друг друга. Готовая анимация значков от Apple полсекунды держала всю картинку, эта ничего не ждёт.
struct PlayIcon: View {
    let on: Bool
    var body: some View {
        ZStack {
            Image(systemName: "play.fill").opacity(on ? 0 : 1).scaleEffect(on ? 0.5 : 1)
            Image(systemName: "pause.fill").opacity(on ? 1 : 0).scaleEffect(on ? 1 : 0.5)
        }
        .animation(.smooth(duration: 0.25), value: on)
    }
}

/// Строчка, на которую можно нажать. Пока в ней самой ничего не поменялось, заново она не собирается, сколько бы раз ни пересчитали план.
struct PickRow: View, Equatable {
    let row: LineRow
    /// Значок «отсюда уйдёт» и насколько он яркий.
    var flag: Double?
    var dim = false
    let height: CGFloat
    let off: Bool
    /// От чего ещё зависит нажатие.
    var key: Int?
    let title: String
    let act: () -> Void
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.row == b.row && a.flag == b.flag && a.dim == b.dim && a.height == b.height && a.off == b.off && a.key == b.key && a.title == b.title
    }
    var body: some View {
        Button(action: act) {
            row.padding(.leading, flag == 1 ? 8 : 0).padding(.trailing, flag == nil ? 0 : 26)
                .overlay(alignment: .trailing) {
                    if let flag { Image(systemName: "rectangle.portrait.and.arrow.right").font(.system(size: 12, weight: .bold)).foregroundStyle(row.tint).opacity(flag).padding(.trailing, flag == 1 ? 6 : 0) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).frame(height: height)
        // Место, которое выбрал человек, видно с первого взгляда.
        .background { if flag == 1 { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(row.tint.opacity(0.26)).padding(.vertical, 1) } }
        .opacity(dim ? 0.5 : 1).disabled(off).accessibilityLabel(title)
    }
}

/// Текст песни: текущая строчка крупно, припев цветом деки.
struct LyricsView: View {
    let model: AppModel
    let deck: DeckModel
    let tint: Color
    var body: some View {
        if let l = deck.prepared?.sheet, l.synced, model.canPickEntry(deck) {
            EntryPicker(model: model, deck: deck, lyrics: l, arrive: model.plan?.enters ?? deck.line ?? deck.clock.position, tint: tint).id(deck.track?.id)
        } else if let l = deck.prepared?.sheet, l.synced, deck.index == model.active, model.phase != 2 {
            ExitPicker(model: model, deck: deck, lyrics: l, tint: tint).id(deck.track?.id)
        } else if let l = deck.prepared?.sheet, l.synced, model.phase == 2, let p = model.plan {
            let view = MixingLyrics(model: model, deck: deck, lyrics: l, plan: p, tint: tint)
            // Момент передаём внутрь: без него текст для SwiftUI «тот же самый», и он застывал на начале сведения.
            OnChange(look: { view.moment }) { MixingLyrics(model: model, deck: deck, lyrics: l, plan: p, tint: tint, seen: view.moment) }
        } else if let l = deck.prepared?.sheet, l.synced {
            OnChange(look: { [l.index(at: model.point(deck) + (model.waiting(deck) ? 0.3 : 0)) ?? -1, model.waiting(deck) ? 1 : 0] }) {
                let isNext = deck.index != model.active, p = model.plan
                // Следующий трек стоит: показываем слова, с которых он вступит.
                let waiting = model.waiting(deck)
                let now = l.index(at: model.point(deck) + (waiting ? 0.3 : 0)) ?? -1
                VStack(alignment: .leading, spacing: 5) {
                    if let p, model.phase != 2 {
                        let line = l.near(isNext ? p.enters : p.leave, start: isNext)
                        Text(isNext ? (waiting ? "Вступит с этих слов" : "Вступит на «\(line)»") : "Уйдёт после «\(line)»")
                            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint).lineLimit(1)
                    }
                    // Четыре строчки: та, что была, та, что поют, и две следующие.
                    let first = max(0, min(now - 1, l.lines.count - LineRow.shown))
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(first..<min(l.lines.count, first + LineRow.shown), id: \.self) { k in
                            LineRow(line: l.lines[k], on: k == now, tint: tint, length: l.length(k, deck.prepared?.analysis.duration ?? 0)).frame(maxHeight: 26)
                                .transition(.asymmetric(insertion: .move(edge: .bottom), removal: .move(edge: .top)).combined(with: .opacity))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(.smooth(duration: 0.35), value: now)
                .clipped()
            }
        } else if let l = deck.prepared?.lyrics, !l.lines.isEmpty {
            // Таймкодов нет ни в одной базе: показываем сам текст, листать его можно рукой.
            VStack(alignment: .leading, spacing: 4) {
                if deck.index == model.active, model.phase != 2 { ExitSteps(model: model, deck: deck, tint: tint) }
                else if model.phase == 2 { Stage(model: model, deck: deck, tint: tint) }
                else { Text("Время строк неизвестно, листай сам").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.dim) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(l.lines.enumerated()), id: \.offset) { _, line in
                            Text(line.text.isEmpty ? " " : line.text).font(.system(size: 14, weight: .medium)).foregroundStyle(line.hook ? tint : Theme.text)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if deck.prepared != nil {
            if model.phase != 2 { PartsPicker(model: model, deck: deck, tint: tint).id(deck.track?.id) }
            else {
                VStack(alignment: .leading, spacing: 5) {
                    Stage(model: model, deck: deck, tint: tint)
                    Text("Текста нет").font(.system(size: 13)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        } else { Color.clear }
    }
}

/// Что сейчас с песней во время сведения, если текста у неё нет. С текстом то же самое пишет `MixingLyrics`.
struct Stage: View {
    let model: AppModel
    let deck: DeckModel
    let tint: Color
    var body: some View {
        Live(fps: 6, read: { () -> String in
            guard let p = model.plan else { return " " }
            if deck.index == p.from {
                let left = model.wait(p.leave)
                return left > 0.3 ? "Уйдёт через " + clockText(left.rounded(.up)) : "Уходит"
            }
            if model.waiting(deck) { return "Начнёт играть через " + clockText(max(0, model.starts(p)).rounded(.up)) }
            let left = p.drop - model.mixer.mix.elapsed
            return left > 0.3 ? "Выйдет вперёд через " + clockText(left.rounded(.up)) : "Новая песня в эфире"
        }) { t in
            let _ = Film.said(deck.index, t + " / -")
            Text(t).font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(tint).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16)
    }
}

/// Одна строчка текста. Главная крупная, остальные приглушены.
struct LineRow: View, Equatable {
    nonisolated static let shown = 4
    let line: LyricLine
    let on: Bool
    let tint: Color
    var length = 0.0
    /// Не поют, но строчка выбрана: читаться должна сразу.
    var lit = false
    var body: some View {
        Text(!line.silent ? line.text : length < 4 ? "♪" : "♪ мелодия без слов, \(Int(length.rounded())) с")
            // Жирность меняется сразу, а не плавно: иначе буквы рисуются заново на каждом кадре. Плавно идут размер и яркость, это даром.
            .font(.system(size: 17, weight: on ? .bold : .medium)).animation(nil, value: on).scaleEffect(on ? 1 : 0.8, anchor: .leading)
            .foregroundStyle(line.hook ? tint : Theme.text).opacity(on || lit ? 1 : 0.45)
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Текст, пока одна песня сменяет другую. Голос каждой то слышен, то убран, и на экране должно быть то же самое.
struct MixingLyrics: View {
    let model: AppModel
    let deck: DeckModel
    let lyrics: Lyrics
    let plan: TransitionPlan
    let tint: Color
    var seen: [Int] = []
    /// Всё, от чего зависит картинка: строчка, играет ли песня, слышен ли голос и целые секунды до смены.
    var moment: [Int] {
        let at = deck.clock.position, rate = max(0.05, Double(deck.clock.state.params.7)), now = lyrics.index(at: at) ?? -1
        let goal = deck.line.flatMap { lyrics.row($0) } ?? lyrics.opens(at: plan.enters) ?? max(0, now)
        func left(_ t: Double) -> Int { let l = (t - at) / rate; return l > 0.3 ? Int(min(9999, l.rounded(.up))) : 0 }
        let still = model.waiting(deck)
        return [now, model.hushed(deck) ? 1 : 0, goal, left(sings(goal)), left(plan.leave), still ? 1 : 0, Int(max(0, still ? model.starts(plan) : plan.drop - model.mixer.mix.elapsed).rounded(.up))]
    }
    /// Когда новая запоёт: голос открывается не раньше своего места, а строчка может начаться и позже него.
    private func sings(_ goal: Int) -> Double {
        if plan.replacesLine { return plan.enters }
        return deck.line == nil ? max(plan.enters, lyrics.lines[goal].time) : lyrics.lines[goal].time
    }
    var body: some View {
        // Кто новый, решает само сведение: в миг, когда оно кончилось, играющей уже считается новая песня.
        let isNext = deck.index != plan.from, hushed = model.hushed(deck), at = deck.clock.position, rate = max(0.05, Double(deck.clock.state.params.7))
        let now = lyrics.index(at: at) ?? -1, total = deck.prepared?.analysis.duration ?? 0
        // Строчка, с которой новая песня запоёт: выбранная рукой или программой.
        let goal = deck.line.flatMap { lyrics.row($0) } ?? lyrics.opens(at: plan.enters) ?? max(0, now)
        let left = ((isNext ? sings(goal) : plan.leave) - at) / rate
        let still = model.waiting(deck), early = isNext && !still && hushed && left > 0.3
        let ahead = plan.drop - model.mixer.mix.elapsed
        let title: String = {
            if plan.replacesLine && plan.style == .echo {
                if !isNext { return left > 0.1 ? "Допевает строку" : "Эхо" }
                return ahead > 0.1 ? "Твоя строка через " + clockText(ahead.rounded(.up)) : "Новая песня в эфире"
            }
            if plan.replacesLine && plan.style == .over {
                if ahead <= 0.1 { return isNext ? "Новая песня в эфире" : "Уходит" }
                if isNext { return "Второй голос через " + clockText(ahead.rounded(.up)) }
                return left > 0.1 ? "Бит меняется" : "Допевает на новом бите"
            }
            if plan.replacesLine {
                let time = model.wait(plan.leave)
                if time > 0.1 { return (isNext ? "Запоёт через " : "Голос сменится через ") + clockText(time.rounded(.up)) }
                if ahead > 0.1 { return isNext ? "Поёт на бите первой песни" : "Играет только музыка" }
                return isNext ? "Новая песня в эфире" : "Уходит"
            }
            return still ? "Начнёт играть через " + clockText(max(0, model.starts(plan)).rounded(.up))
                : isNext && deck.prepared?.stem != true && ahead > 0.3 ? "Выйдет вперёд через " + clockText(ahead.rounded(.up))
                : isNext ? (left > 0.3 ? (deck.line != nil ? "Твоя строчка через " : "Запоёт через ") + clockText(left.rounded(.up)) : hushed ? "Уже играет, голос пока убран" : "Новая песня в эфире")
                : left > 0.3 ? "Уйдёт через " + clockText(left.rounded(.up)) : "Уходит"
        }()
        let _ = Film.said(deck.index, title + " / " + (now >= 0 && !hushed && !still ? lyrics.lines[now].text : "-"))
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint).lineLimit(1).monospacedDigit()
            let first = early || still ? goal : max(0, min(now - 1, lyrics.lines.count - LineRow.shown)), rows = LineRow.shown - (early ? 1 : 0)
            VStack(alignment: .leading, spacing: 0) {
                if early { LineRow(line: .init(time: -1, text: "♪ пока только музыка"), on: true, tint: tint).frame(maxHeight: 26).transition(.opacity) }
                ForEach(first..<max(first, min(lyrics.lines.count, first + rows)), id: \.self) { k in
                    LineRow(line: lyrics.lines[k], on: k == now && !hushed && !still, tint: tint, length: lyrics.length(k, total)).frame(maxHeight: 26)
                        .transition(.asymmetric(insertion: .move(edge: .bottom), removal: .move(edge: .top)).combined(with: .opacity))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.smooth(duration: 0.35), value: early ? -2 : now)
        .clipped()
    }
}

/// Текст играющей песни едет сам за певцом. Нажал на строчку, и песня уйдёт, когда её допоют.
struct ExitPicker: View {
    let model: AppModel
    let deck: DeckModel
    let lyrics: Lyrics
    let tint: Color
    @State private var position = ScrollPosition()
    /// Какую строчку поют.
    @State private var now = -1
    /// К какой строчке текст привёл флажок. Пока он тут, к певцу не возвращаемся.
    @State private var held: Int?
    /// Где текст стоит на самом деле, в половинках строчки. Экран от этого не пересобирается.
    private final class Spot { var half = 0, nudge = 0.0 }
    @State private var spot = Spot()
    /// Когда текст последний раз листали рукой: какое-то время он не уезжает обратно.
    @State private var touched = Date.distantPast
    /// До этого момента текст едет сам, а не от руки.
    @State private var auto = Date.distantFuture
    /// Какие строчки сейчас перед глазами, с шагом в четыре.
    @State private var eye = 0

    private func words(_ k: Int) -> Bool { !lyrics.lines[k].silent }
    private var total: Double { deck.prepared?.analysis.duration ?? 0 }
    /// Нажать можно на слова и на длинную мелодию.
    private func pickable(_ k: Int) -> Bool { words(k) || lyrics.length(k, total) >= 4 }
    /// Где стоит флажок ухода, если место выбрали на дорожке. Пока его тащат, время меняется на ходу.
    private var flag: Double? { deck.quitDrag ?? deck.quitAt.map { model.plan?.leave ?? $0 } }
    /// Строчка, после которой песня уйдёт: выбранная рукой или программой.
    private var last: Int? {
        if let t = flag { return lyrics.lines.indices.last { pickable($0) && lyrics.lines[$0].time < t - 0.5 } }
        if let t = deck.last { return lyrics.row(t) }
        guard !deck.replacing, let t = model.plan?.leave else { return nil }
        return lyrics.lines.indices.last { words($0) && lyrics.lines[$0].time < t - 0.5 }
    }
    /// Что будет на экране над текстом: когда песня уйдёт и на каких словах.
    private func title(_ last: Int?) -> String {
        if let label = model.replacementLabel(deck) { return label }
        if let t = flag {
            guard let k = last else { return "Уйдёт в \(clockText(t))" }
            if !words(k) { return "Уйдёт в \(clockText(t)), пока играет мелодия" }
            let cut = deck.prepared?.singing?.contains { $0.lowerBound < t - 0.4 && $0.upperBound > t + 0.6 } == true
            return "Уйдёт в \(clockText(t)) \(cut ? "на строчке" : "после") «\(lyrics.lines[k].text)»"
        }
        if deck.last != nil { return last.map { !words($0) } ?? false ? "Уйдёт после мелодии" : "Уйдёт после твоей строчки" }
        return last.flatMap { model.leaving ? "Жми на строчку, или уйдёт после «\(lyrics.lines[$0].text)»" : nil } ?? "Жми на строчку, после которой уйти"
    }

    var body: some View {
        let last = last, mine = deck.picked || deck.quitDrag != nil, near = now >= 0 ? now : lyrics.index(at: model.point(deck)) ?? 0
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if model.phase != 2 {
                    Picker("Смена голоса", selection: Binding(get: { deck.replacing }, set: { model.setReplacement($0) })) {
                        Text("После").tag(false)
                        Text(model.style == .over ? "На новом бите" : "Вместо").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                    .help(model.style == .over ? "На новом бите — первый певец поёт эту строку на музыке второй песни, потом вступает второй голос." : "После — первый певец допоёт эту строку. Вместо — с её начала поёт второй, музыка остаётся первой.")
                }
                Text(title(last)).font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if deck.picked, !deck.replacing, model.plan == nil {
                    Text("жду следующую").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.dim).fixedSize().help("Песня уйдёт, когда на второй плеер ляжет следующая")
                }
                if mine {
                    Button("Сбросить") { touched = .distantPast; model.quitAnywhere(deck) }
                        .buttonStyle(.tap).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.dim).help("Пусть программа сама выберет, когда уйти")
                }
            }
            GeometryReader { g in
                let h = min(26, g.size.height / CGFloat(LineRow.shown))
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(lyrics.lines.indices, id: \.self) { k in
                            Soon(away: min(abs(k - near), abs(k - (last ?? near)), max(0, abs(k - eye) - 2))) {
                                // То, чего зал уже не услышит, притушено.
                                PickRow(row: LineRow(line: lyrics.lines[k], on: k == now, tint: tint, length: lyrics.length(k, total), lit: mine && k == last), flag: k == last ? (mine ? 1 : 0.45) : nil, dim: mine && last.map { k > $0 } ?? false,
                                        height: h, off: k < now || !pickable(k) || (deck.replacing && !words(k)), title: (deck.replacing ? (model.style == .over ? "Спеть на новом бите" : "Заменить голос со строчки") : "Уйти после строчки") + " «\(lyrics.lines[k].text)»") { touched = .now; model.quit(deck, after: lyrics.lines[k].time) }.equatable()
                            }.frame(height: h)
                        }
                    }
                    // Как и раньше: сверху спетая строчка, потом та, что поют, и две следующие.
                    .padding(.top, h).padding(.bottom, h * 2)
                }
                .scrollIndicators(.never).scrollPosition($position)
                .frame(height: h * CGFloat(LineRow.shown))
                .onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.y / max(1, h) * 2).rounded()) } action: { _, k in
                    spot.half = k
                    if Date.now > auto, k != held.map({ max(0, $0) * 2 }) { touched = .now; held = nil }
                }
                .onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.y / max(1, h) / 4).rounded()) * 4 } action: { _, k in eye = k }
                .task(id: h) {
                    now = lyrics.index(at: model.point(deck)) ?? -1
                    show(h, deck.quitDrag == nil ? now : self.last ?? now, smooth: false)
                    var seen = now, away = false
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(200))
                        let k = lyrics.index(at: model.point(deck)) ?? -1
                        if k != now { withAnimation(.smooth(duration: 0.35)) { now = k } }
                        // Листают рукой: не мешаем, через пять секунд возвращаемся к певцу.
                        let waits = deck.quitDrag != nil || Date.now.timeIntervalSince(touched) < 5
                        // Прокрутка могла потеряться, если её попросили посреди прошлой: проверяем, туда ли встал текст.
                        func check(_ goal: Int) { if Date.now > auto, spot.half != max(0, goal) * 2 { show(h, goal, smooth: false) } }
                        if waits { if let held { check(held) }; away = true; continue }
                        held = nil
                        if away || k != seen { away = false; seen = k; show(h, k) } else { check(k) }
                    }
                }
                // Тащат флажок по дорожке: текст едет к словам, на которых он стоит. Отпустили, пять секунд ещё видно, потом назад к певцу.
                .onChange(of: deck.quitDrag == nil ? nil : last) { _, k in if let k { held = k; show(h, k, smooth: false) } }
                .onChange(of: deck.quitDrag == nil) { _, _ in touched = .now }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func show(_ h: CGFloat, _ k: Int, smooth: Bool = true) {
        auto = .now + (smooth ? 0.5 : 0.15)
        // Крошечный сдвиг, чтобы повторная просьба не сошла за прежнюю.
        spot.nudge = spot.nudge == 0 ? 0.01 : 0
        withAnimation(smooth ? .smooth(duration: 0.35) : nil) { position.scrollTo(y: CGFloat(max(0, k)) * h + spot.nudge) }
    }
}

/// Текст следующей песни листается, как у песни в сторис: с яркой строчки она и вступит. Можно и просто нажать на строчку.
struct EntryPicker: View {
    let model: AppModel
    let deck: DeckModel
    let lyrics: Lyrics
    /// Где песня вступит сейчас.
    let arrive: Double
    let tint: Color
    @State private var position = ScrollPosition()
    /// Какая строчка сейчас яркая.
    @State private var focus = 0
    /// До этого момента текст едет сам, а не от руки.
    @State private var auto = Date.distantFuture
    @State private var settle: Task<Void, Never>?
    /// Какие строчки сейчас перед глазами, с шагом в четыре.
    @State private var eye = 0

    private func words(_ k: Int) -> Bool { !lyrics.lines[k].silent }
    private var total: Double { deck.prepared?.analysis.duration ?? 0 }
    /// Нажать можно на слова и на длинную мелодию.
    private func pickable(_ k: Int) -> Bool { words(k) || (!model.current.replacing && lyrics.length(k, total) >= 4) }
    private var chosen: Int? {
        if let t = deck.line { return lyrics.row(t) }
        if model.current.replacing { return nil }
        return lyrics.opens(at: arrive)
    }

    var body: some View {
        let chosen = chosen, last = deck.prepared?.analysis.lastDoor ?? 0
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(model.replacementLabel(deck) ?? (deck.line != nil ? "Вступит с твоей строчки" : "Листай: вступит с яркой строчки")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint).lineLimit(1)
                Spacer(minLength: 0)
                if deck.line != nil {
                    Button("Сбросить") { settle?.cancel(); model.enterAnywhere(deck) }
                        .buttonStyle(.tap).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.dim).help("Пусть программа сама выберет, откуда вступить")
                }
            }
            GeometryReader { g in
                let h = min(26, g.size.height / CGFloat(LineRow.shown))
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(lyrics.lines.indices, id: \.self) { k in
                            Soon(away: min(abs(k - focus), abs(k - (chosen ?? 0)), max(0, abs(k - eye) - 2))) {
                                PickRow(row: LineRow(line: lyrics.lines[k], on: k == focus, tint: tint, length: lyrics.length(k, total)), dim: lyrics.lines[k].time >= last,
                                        height: h, off: !pickable(k), key: chosen, title: "Вступить со строчки «\(lyrics.lines[k].text)»") { pick(k, h) }.equatable()
                            }.frame(height: h)
                        }
                    }
                    // Яркая строчка всегда вторая: сверху видно, что было до неё, снизу две следующие.
                    .padding(.top, h).padding(.bottom, h * 2)
                }
                .scrollIndicators(.never).scrollPosition($position).scrollTargetBehavior(Rows(height: h))
                .frame(height: h * CGFloat(LineRow.shown))
                .onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.y / max(1, h)).rounded()) } action: { _, k in
                    let k = max(0, min(lyrics.lines.count - 1, k))
                    guard k != focus, Date.now > auto else { return }
                    withAnimation(.smooth(duration: 0.2)) { focus = k }
                    // Палец остановился: с этой строчки и вступаем.
                    settle?.cancel()
                    settle = Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        if !Task.isCancelled { pick(k, h) }
                    }
                }
                .onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.y / max(1, h) / 4).rounded()) * 4 } action: { _, k in eye = k }
                .onAppear { show(chosen ?? 0, h, smooth: false) }
                .onChange(of: chosen) { _, k in if let k, k != focus, settle == nil || settle!.isCancelled { show(k, h) } }
                .onChange(of: h) { _, h in show(focus, h, smooth: false) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onDisappear { settle?.cancel() }
    }

    /// Совсем короткий проигрыш выбрать нельзя: берём ближайшую строчку.
    private func pick(_ k: Int, _ h: CGFloat) {
        settle?.cancel()
        settle = nil
        guard let n = lyrics.lines.indices.filter(pickable).min(by: { abs($0 - k) < abs($1 - k) }) else { return }
        model.enter(deck, line: lyrics.lines[n].time)
        // Слишком близко к концу песни: возвращаемся туда, откуда она вступит.
        show(deck.line == lyrics.lines[n].time ? n : chosen ?? n, h)
    }

    private func show(_ k: Int, _ h: CGFloat, smooth: Bool = true) {
        auto = .now + (smooth ? 0.5 : 0.15)
        withAnimation(smooth ? .smooth(duration: 0.35) : nil) { focus = k; position.scrollTo(y: CGFloat(k) * h) }
    }

    /// Текст всегда останавливается ровно на строчке.
    private struct Rows: ScrollTargetBehavior {
        let height: CGFloat
        func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            guard height > 0 else { return }
            target.rect.origin.y = (target.rect.origin.y / height).rounded() * height
        }
    }
}
