import DJKit
import QuartzCore
import SwiftUI

/// Центр экрана: две обложки в стекле и одна главная кнопка.
struct MixView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            Drops(model: model).frame(maxHeight: .infinity)
            info
            moments
            HStack(spacing: 8) {
                mainButton
                AheadButton(model: model)
                Button(action: model.panic) {
                    HStack(spacing: 5) { Text("Сразу").font(.system(size: 14, weight: .semibold)); KeyHint("S") }.frame(width: 96, height: 50)
                }
                .buttonStyle(.tap).foregroundStyle(.white)
                .glassEffect(.regular.tint(.red.opacity(0.5)).interactive(), in: .capsule)
                .disabled(model.next.prepared == nil || model.phase == 2).opacity(model.next.prepared == nil || model.phase == 2 ? 0.4 : 1)
                .help("Сменить трек прямо сейчас, не дожидаясь красивого места")
            }
        }
        .padding(16)
        .panel()
    }

    private var mainButton: some View {
        Button(action: model.mixButton) {
            HStack(spacing: 7) { Text(title).font(.system(size: 18, weight: .bold)); if model.phase != 2 { KeyHint("⏎") } }
                .frame(maxWidth: .infinity).frame(height: 50)
        }
        .buttonStyle(.tap)
        .foregroundStyle(model.phase == 0 ? Theme.ink : Theme.text)
        .glassEffect(.regular.tint(model.phase == 0 ? Theme.tint(model.active).mix(with: .white, by: 0.5).opacity(0.88) : Theme.tint(1 - model.active).opacity(0.45)).interactive(), in: .capsule)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    private var enabled: Bool { model.phase == 1 || (model.phase == 0 && model.current.prepared != nil && (!model.playing[model.active] || model.plan != nil)) }

    private var title: String {
        if model.phase == 2 { return "Свожу…" }
        if model.phase == 1 || model.armed != nil { return "Отменить" }
        if model.current.prepared != nil, !model.playing[model.active] { return "Играть" }
        return "Свести"
    }

    /// Когда и как сводить, в одну строку. Работает и во время отсчёта, а когда песни уже сводятся, гаснет: менять поздно.
    private var moments: some View {
        // Место ухода выбрал человек: «Скоро» и остальные тут уже ничего не решают.
        let late = model.phase == 2, mine = model.current.picked || model.current.replacing
        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(MixMoment.allCases, id: \.self) { m in
                    let on = !mine && (model.plan?.moment ?? model.moment) == m, can = !late && !mine && model.plans.contains { $0.moment == m }
                    Button { model.setMoment(m) } label: {
                        Text(m.title).font(.system(size: 12, weight: on ? .semibold : .medium)).lineLimit(1).fixedSize()
                            .padding(.horizontal, 6).frame(height: 30)
                            .background(Capsule().fill(.white.opacity(on ? 0.2 : 0))).contentShape(Capsule())
                    }
                    .buttonStyle(.tap).help(mine ? "Место ты выбрал сам. Чтобы выбрать тут, нажми «Сбросить» у песни" : m.hint)
                    .disabled(!can).opacity(can ? 1 : 0.4)
                }
            }
            .padding(2).background(Capsule().fill(.white.opacity(0.07)))
            Spacer(minLength: 0)
            Choice(width: 640) { close in
                StyleMenu(model: model, close: close)
            } label: { HStack(spacing: 4) { Image(systemName: model.style?.symbol ?? "sparkles"); Text("Стиль") }.font(.system(size: 12, weight: .medium)).fixedSize()
                    .padding(.horizontal, 9).frame(height: 34).background(Capsule().fill(.white.opacity(0.12))) }
                .buttonStyle(.tap).disabled(late).opacity(late ? 0.4 : 1).help(late ? "Уже свожу, стиль поменяешь для следующей песни" : "Как сводить")
        }
    }

    private var info: some View {
        // Место под две строчки постоянное, сами слова меняются отдельно от окна.
        VStack(spacing: 2) { Text(" ").font(.system(size: 17, weight: .semibold)); Text(" ").font(.system(size: 12)) }
            .frame(maxWidth: .infinity).hidden()
            .overlay {
                Live(fps: 8, read: words) { w in
                    let _ = Film.said(2, w.top)
                    VStack(spacing: 2) {
                        Group { if let n = Int(w.top) { Beats(n: n) } else { Text(w.top) } }
                            .font(.system(size: 17, weight: .semibold)).monospacedDigit().foregroundStyle(w.live ? Theme.text : Theme.dim).lineLimit(1).minimumScaleFactor(0.75)
                        Text(w.low).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
    }

    private struct Words: Equatable { var top: String, low: String, live: Bool }
    private func words() -> Words {
        if let ahead = model.ahead.line, let p = model.plan { return Words(top: line(p), low: ahead, live: true) }
        if let hint = model.replacementHint {
            let title = model.replacementIssue != nil ? "Переход через эхо" : model.style == .over ? "Смена бита" : "Замена голоса"
            return Words(top: title, low: hint, live: true)
        }
        if let p = model.plan, p.replacesLine {
            if p.style == .echo { return Words(top: line(p), low: p.reasons.first ?? "Новая песня с твоей строки", live: true) }
            if model.phase != 2, let t = model.cleanerLine {
                return Words(top: "Начало плохо отделилось", low: "Чище на " + clockText(t) + ". Твоя строка сохранена", live: true)
            }
            if model.phase != 2, let pace = model.replacementTempo(p) {
                return Words(top: pace, low: p.reasons.first ?? "", live: true)
            }
        }
        if let p = model.plan, model.playing[model.active] || model.phase == 2 { return Words(top: line(p), low: p.reasons.joined(separator: " · "), live: true) }
        return Words(top: model.current.prepared == nil ? "Выбери трек" : model.next.prepared == nil ? "Выбери следующий трек" : "Нажми «Играть»",
                     low: model.current.prepared != nil && model.next.prepared == nil ? "Или возьми из советов справа" : " ", live: false)
    }

    private func line(_ p: TransitionPlan) -> String {
        if p.replacesLine && p.style == .echo {
            if model.phase != 2 { return "Эхо после строки" }
            let left = p.drop - model.mixer.mix.elapsed
            return left > 0.1 ? "Новая песня через " + clockText(left.rounded(.up)) : "Новая песня в эфире"
        }
        if p.replacesLine && p.style == .over {
            let time = model.wait(p.leave), left = p.drop - model.mixer.mix.elapsed
            if time > 0.1 { return "Новый бит через " + clockText(time.rounded(.up)) }
            return left > 0.1 ? "Второй голос через " + clockText(left.rounded(.up)) : "Новый трек в эфире"
        }
        if p.replacesLine {
            let time = model.wait(p.leave)
            if time > 0.1 { return "Смена голоса через " + clockText(time.rounded(.up)) }
            let beat = p.drop - model.mixer.mix.elapsed
            return beat > 0.1 ? "Бит сменится через " + clockText(beat.rounded(.up)) : "Новый трек в эфире"
        }
        if model.phase == 2 {
            let left = p.drop - model.mixer.mix.elapsed, wait = model.starts(p), new = model.next.clock
            if left <= 0 { return "Новый трек в эфире" }
            // Говорим то, что слышно: новая ещё молчит, уже играет под старой, уже поёт.
            if wait > 0.3 || model.waiting(model.next) { return "Новая начнётся через " + clockText(max(0, wait).rounded(.up)) }
            if let voice = p.voiceFrom, p.style == .voice, left >= (p.drums.map { 60 / $0.bpmTo } ?? p.beat) * 4.05 {
                let sings = (voice - new.position) / max(0.05, Double(new.state.params.7))
                return (sings > 0.5 ? "Запоёт через " : "Уже поёт, её бит через ") + clockText((sings > 0.5 ? sings : left).rounded(.up))
            }
            let beat = p.drums.map { 60 / $0.bpmTo } ?? p.beat
            return left < beat * 4.05 ? "\(max(1, Int((left / beat).rounded(.up))))" : "Выйдет вперёд через \(clockText(left.rounded(.up)))"
        }
        // Место выбрал человек: считаем до него, а не до «лучшего».
        if model.current.picked { return "Уйдёт через " + clockText(max(0, model.wait(p.leave)).rounded(.up)) }
        let left = max(0, model.wait(p.exit))
        return (model.armed != nil ? "Начну через " : "Лучшее место через ") + clockText(left.rounded(.up))
    }
}

/// Отсчёт «4 3 2 1»: старая цифра сжимается и гаснет, новая садится сверху.
/// Готовая смена цифр от Apple размывает их на процессоре и перед самым вступлением занимала почти весь кадр.
private struct Beats: View {
    let n: Int
    var body: some View {
        ZStack { ForEach(1..<6, id: \.self) { k in Text("\(k)").opacity(k == n ? 1 : 0).scaleEffect(k == n ? 1 : k > n ? 0.5 : 1.7) } }
            .animation(.snappy(duration: 0.22), value: n)
            .accessibilityElement(children: .ignore).accessibilityLabel("\(n)")
    }
}

extension MixMoment {
    var hint: String {
        switch self {
        case .soon: "Ближайшее место, где песню не жалко сменить"
        case .afterChorus: "Допоём припев и сменим"
        case .ending: "Доиграть почти до конца"
        }
    }
}

func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let d = n % 10, h = n % 100
    if d == 1 && h != 11 { return one }
    return (2...4).contains(d) && !(12...14).contains(h) ? few : many
}

/// Положение капель живёт на пружинах: что бы ни случилось с переходом, картинка не прыгает.
@MainActor final class DropMotion {
    struct Spring {
        var x = 0.0, v = 0.0
        mutating func step(_ target: Double, _ k: Double, _ c: Double, _ dt: Double) {
            let n = max(1, Int(dt / 0.008))
            for _ in 0..<n { let h = dt / Double(n); v += (k * (target - x) - c * v) * h; x += v * h }
        }
    }
    /// Один кадр. Всё, что рисуется, берёт положение отсюда, поэтому кольцо и обложка не расходятся.
    struct Pose { var x = [0.0, 0.0], size = [1.0, 1.0], show = [1.0, 1.0], kick = [0.0, 0.0], liquid = 0.0, pull = 0.0, flow = 0.0, run = 0.0 }

    private var x = [Spring(), Spring()], size = [Spring(), Spring()], show = [Spring(), Spring()], liquid = Spring()
    private var kick = [0.0, 0.0]
    private var last = 0.0
    /// Сколько уже протекло. Копим по кадрам, чтобы капли плыли ровно, когда поток ускоряется.
    private var flow = 0.0
    private var fresh = true
    /// Насколько лента видна. После отмены капли тают, а не пропадают.
    private var run = Spring()
    private var flowing = false, began = 0.0
    /// Сколько повторов слова уже прозвучало: на каждый обложка вздрагивает.
    private var struck = 0

    func update(_ m: AppModel, now: Double) -> Pose {
        let dt = min(0.05, now - last), lead = m.lead, mix = m.mixer.mix
        let before = m.phase == 2 && lead == m.active, after = m.phase == 2 && lead != m.active
        let q = before ? min(1, mix.elapsed / max(0.1, m.armed?.drop ?? 1)) : 0
        let near = q * q * (3 - 2 * q)
        // Смену заказали, но её время ещё не пришло: капли текут уже сейчас, чтобы было видно, что сведение пошло.
        let wait = m.phase != 2 && m.armed != nil && now - m.leadSince > LiquidView.melt, on = before || wait
        if dt > 0.001 || fresh {
            last = now
            // Обложка вздрагивает в ответ на нажатие, первые капли выскакивают быстро.
            if on, !flowing { began = now; size[lead].v += 2.4 }
            flowing = on
            run.step(on ? 1 : 0, 90, 17, dt)
            let said = before ? m.armed?.hits.filter { $0.time <= mix.elapsed }.count ?? 0 : 0
            if said > struck { size[lead].v += 1.9 }
            struck = said
            if after { run = Spring() }
            for i in 0..<2 {
                let on = i == lead, there = m.decks[i].track != nil
                let tx: Double, ts: Double, to: Double, side = i == 0 ? -1.0 : 1.0
                if after {
                    // Новый трек растёт, сдвигается к центру и вбирает старый в себя.
                    tx = on ? side * 0.07 : -side * 0.02; ts = on ? 1.18 : 0.25; to = on ? 1 : 0
                } else {
                    // Обложка всегда со стороны своей деки. Играющая крупнее.
                    tx = side * (on ? 0.27 - 0.09 * near : 0.35 - 0.14 * near)
                    ts = on ? 1 - 0.08 * near : (there ? 0.60 + 0.26 * near : 0.46)
                    to = there ? 1 : on ? 0.8 : 0.35
                }
                if fresh { x[i].x = tx; size[i].x = ts; show[i].x = to } else {
                    x[i].step(tx, after ? 46 : 60, after ? 11 : 13, dt)
                    size[i].step(ts, on ? 95 : 55, on ? 10 : 13, dt)
                    show[i].step(to, 40, 13, dt)
                }
                let b = min(1, Double(m.decks[i].clock.state.bass) * 4.5)
                kick[i] = b > kick[i] ? b : kick[i] + (b - kick[i]) * min(1, dt * 9)
            }
            flow = on || run.x > 0.02 ? flow + dt * (0.13 + 0.17 * q + 1.4 * exp((began - now) * 3)) : 0
            // Набухает быстро, а отпускает медленно, чтобы желе таяло, а не пропадало.
            let wet = m.phase == 2 || wait
            liquid.step(wet ? 1 : 0, wet ? 22 : 4, wet ? 9 : 4, dt)
            fresh = false
        }
        return Pose(x: x.map(\.x), size: size.map { max(0.02, $0.x) }, show: show.map { max(0, min(1, $0.x)) }, kick: kick, liquid: max(0, min(1, liquid.x)), pull: q, flow: flow, run: max(0, min(1, run.x)))
    }
}

/// Что внутри кнопки «Стиль».
struct StyleMenu: View {
    let model: AppModel
    let close: () -> Void
    var body: some View {
        // Два столбца: в один одиннадцать строк на экран ноутбука не помещаются, верх и низ срезало.
        let all: [MixStyle?] = [nil] + MixStyle.allCases
        Grid(horizontalSpacing: 6, verticalSpacing: 2) {
            ForEach(Array(stride(from: 0, to: all.count, by: 2)), id: \.self) { k in
                GridRow(alignment: .top) {
                    row(all[k])
                    if k + 1 < all.count { row(all[k + 1]) } else { Color.clear.frame(height: 1) }
                }
            }
        }
        .disabled(model.phase == 2)
        Divider().padding(.vertical, 4)
        HStack(spacing: 6) {
            ChoiceRow(title: "Отделять голос", hint: model.store.usesHTDemucs ? "Нейросеть готовит песни заранее, пока музыка молчит" : "Нужно трём стилям с голосом. Выключи, если звучит плохо", icon: "person.wave.2", on: model.voiceOn) { model.setVoice(!model.voiceOn) }
            Divider().frame(height: 52)
            VStack(spacing: 5) {
                let fixed = model.current.replacing || model.current.last != nil
                let enabled = !fixed && model.phase != 2 && model.plan != nil
                Text(fixed ? "Переход привязан к строке" : "Сдвиг всего перехода на 1 такт")
                    .font(.system(size: 12, weight: .semibold))
                HStack(spacing: 8) {
                    Button("Раньше") { model.nudge(exit: -1) }
                    Button("Позже") { model.nudge(exit: 1) }
                }
                .buttonStyle(.glass).font(.system(size: 12)).disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
            }.frame(maxWidth: .infinity)
            .help(model.current.replacing || model.current.last != nil ? "Сбрось выбор строки, чтобы сдвинуть переход" : "Сдвинуть начало сведения на четыре удара первой песни. Отделение голоса не изменится.")
        }
    }

    @ViewBuilder private func row(_ s: MixStyle?) -> some View {
        if let s {
            ChoiceRow(title: s.title, hint: s.hint, icon: s.symbol, on: model.style == s) { model.setStyle(s); close() }
        } else {
            ChoiceRow(title: "Подобрать самому", hint: model.style == nil ? model.plan.map { "Сейчас выбран «\($0.style.title)»" } ?? "Программа сама решает, что подойдёт" : "Программа сама решает, что подойдёт", icon: "sparkles", on: model.style == nil) { model.setStyle(nil); close() }
        }
    }
}
