import DJKit
import SwiftUI

extension DeckModel {
    /// Флажок ухода отпустили: на этом такте песня и уйдёт.
    @MainActor func release(_ model: AppModel) {
        guard let t = quitDrag else { return }
        model.quit(self, at: t)
        quitDrag = nil
    }
}

/// Когда играющая песня уйдёт и кнопки «раньше» и «позже». Для песен, у которых не нажать на строчку. Сама песня не перематывается.
struct ExitSteps: View {
    let model: AppModel
    let deck: DeckModel
    let tint: Color
    var body: some View {
        HStack(spacing: 6) {
            Live(fps: 6, read: { () -> String in
                guard let t = model.leaveAt else { return "Жми на часть, после которой уйти" }
                return (deck.picked ? "Уйдёт в " : model.leaving ? "Сама уйдёт в " : "Лучше уйти в ") + clockText(t) + (model.plan == nil && deck.picked ? ", жду следующую песню" : "")
            }) { t in
                Text(t).font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(tint).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
            if deck.picked {
                Button("Сбросить") { model.quitAnywhere(deck) }
                    .buttonStyle(.tap).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.dim).help("Пусть программа сама выберет, когда уйти")
            }
            step("chevron.left", "Раньше", -4)
            step("chevron.right", "Позже", 4)
        }
        .frame(height: 20)
    }

    private func step(_ icon: String, _ title: String, _ bars: Int) -> some View {
        Button { model.quit(deck, shift: bars) } label: {
            HStack(spacing: 3) {
                if bars < 0 { Image(systemName: icon) }
                Text(title)
                if bars > 0 { Image(systemName: icon) }
            }
            .font(.system(size: 11, weight: .semibold)).padding(.horizontal, 8).frame(height: 20)
            .background(Capsule().fill(.white.opacity(0.1))).contentShape(Capsule())
        }
        .buttonStyle(.tap).help("Уйти \(title.lowercased()) на четыре такта. Точнее можно флажком на дорожке")
    }
}

/// Слов у песни нет: вместо строчек её части. Играющая уйдёт после выбранной, следующая с выбранной вступит.
struct PartsPicker: View {
    let model: AppModel
    let deck: DeckModel
    let tint: Color
    @State private var now = -1
    /// К какой части сейчас прокручен список.
    @State private var seen = -1

    private var parts: [TrackAnalysis.Section] { deck.prepared?.analysis.sections ?? [] }
    private func part(at t: Double) -> Int { parts.lastIndex { $0.start <= t + 0.3 } ?? 0 }
    private var next: Bool { deck.index != model.active }
    /// Часть, после которой песня уйдёт или с которой вступит.
    private var chosen: Int? {
        if next { return model.waiting(deck) ? part(at: model.point(deck)) : nil }
        return model.leaveAt.map { t in parts.lastIndex { $0.end < t + 2.5 } ?? 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if next { Text(model.waiting(deck) ? "Текста нет. Жми на часть, с которой вступить" : "Текста нет").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint).lineLimit(1).frame(height: 20) }
            else { ExitSteps(model: model, deck: deck, tint: tint) }
            GeometryReader { g in
                let h = min(26, g.size.height / CGFloat(LineRow.shown))
                ScrollViewReader { to in
                    ScrollView {
                        OnChange(look: { [chosen ?? -1, deck.picked ? 1 : 0] }) { rows(h) }
                    }
                    .scrollIndicators(.never)
                    .task {
                        while !Task.isCancelled {
                            // Тащат флажок: показываем часть, на которой он стоит. Яркой остаётся та, что играет.
                            let k = part(at: model.point(deck)), see = deck.quitDrag == nil ? k : chosen ?? k
                            if k != now || see != seen {
                                seen = see
                                // Прокрутка посреди прошлой прокрутки может потеряться, поэтому за флажком идём без разгона.
                                withAnimation(deck.quitDrag == nil ? .smooth(duration: 0.35) : nil) { now = k; to.scrollTo(max(0, see - 1), anchor: .top) }
                            }
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func rows(_ h: CGFloat) -> some View {
        let chosen = chosen, picked = next ? deck.enterAt != nil : deck.picked
        return VStack(spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { k, s in
                let text = s.kind.title + (next ? " с " + clockText(s.start) : " до " + clockText(s.end))
                PickRow(row: LineRow(line: .init(time: s.start, text: text, hook: s.kind.hot), on: k == now, tint: tint), flag: k == chosen ? (picked ? 1 : 0.45) : nil,
                        height: h, off: next ? !model.waiting(deck) || s.start > (deck.prepared?.analysis.lastDoor ?? 0) : k < now, key: now,
                        title: next ? "Вступить с части «\(text)»" : "Уйти после части «\(text)»") {
                    if next { model.seek(deck.index, s.start) } else { model.quit(deck, at: s.end) }
                }.equatable().id(k)
            }
        }
    }
}
