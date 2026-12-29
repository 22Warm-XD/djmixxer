import DJKit
import SwiftUI

/// Две волны едут навстречу игле. Обе в одном масштабе времени: если биты сведены, линии совпадают.
struct WaveView: View {
    let model: AppModel
    @State private var zoom: CGFloat = 105 // точек на секунду
    @State private var grab: (deck: DeckModel, from: Double)?
    /// Тянут место ухода, а не саму песню: где оно было и где тогда была игла.
    @State private var flag: (from: Double, at: Double)?

    /// Под мышкой черта, где песня уйдёт, её флажок или отсчёт у правого края.
    private func onExit(_ p: CGPoint, _ size: CGSize) -> Bool {
        let d = model.current, h = size.height / 2, y = p.y - CGFloat(d.index) * h
        guard model.phase != 2, d.prepared != nil, d.scrub == nil, y >= 0, y < h, let mark = model.leaveAt else { return false }
        let x = size.width / 2 + (mark - d.clock.position) * zoom / max(0.05, Double(d.clock.state.params.7))
        if x >= size.width { return y < 28 && p.x > size.width - 170 }
        return abs(p.x - x) < 11 || y < 28 && p.x > x - 11 && p.x < x + 80
    }

    /// Песня играет дальше, двигается только место, где она уйдёт. Встаёт оно всегда на такт.
    private func pull(_ v: DragGesture.Value, _ size: CGSize) {
        let d = model.current
        guard model.phase != 2, let a = d.prepared?.analysis, let flag else { return }
        let bar = a.exitBar(near: flag.from + d.clock.position - flag.at + v.translation.width / zoom * max(0.05, Double(d.clock.state.params.7)))
        if d.quitDrag != bar { d.quitDrag = bar }
    }

    /// Волну можно тащить: слова и части видны сразу, а музыка перейдёт туда, когда отпустишь.
    private func drag(_ v: DragGesture.Value, _ h: CGFloat) {
        guard model.phase != 2 else { return }
        if grab == nil {
            let d = model.decks[v.startLocation.y < h / 2 ? 0 : 1]
            guard d.prepared != nil else { return }
            grab = (d, model.point(d))
        }
        guard let grab, let a = grab.deck.prepared?.analysis else { return }
        grab.deck.scrub = min(a.duration - 1, max(0, grab.from - v.translation.width / zoom * (model.waiting(grab.deck) ? model.plan?.tempo ?? 1 : 1)))
    }

    var body: some View {
        WaveBars(model: model, zoom: zoom)
        .overlay {
            VStack(spacing: 0) { ForEach(model.decks, id: \.index) { d in Color.clear.overlay { empty(d) } } }
        }
        .contentShape(Rectangle())
        .overlay {
            GeometryReader { g in
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { h in
                        if case .active(let p) = h, onExit(p, g.size) { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                    }
                    .gesture(DragGesture(minimumDistance: 3).onChanged { v in
                        if grab == nil, flag == nil, onExit(v.startLocation, g.size), let from = model.leaveAt { flag = (from, model.current.clock.position) }
                        if flag != nil { pull(v, g.size) } else { drag(v, g.size.height) }
                    }.onEnded { v in
                        if flag != nil { flag = nil; model.current.release(model); return }
                        drag(v, g.size.height)
                        if let grab { model.drop(grab.deck) }
                        grab = nil
                    })
            }
        }
        .simultaneousGesture(MagnifyGesture().onChanged { zoom = min(260, max(40, 105 * $0.magnification)) })
        .accessibilityLabel("Волны обоих треков")
    }

    @ViewBuilder private func empty(_ d: DeckModel) -> some View {
        if d.prepared == nil {
            Text(d.loading ? "Скачиваю и разбираю трек…" : d.error ?? (d.index == model.active ? "Выбери первый трек снизу" : "Сюда ляжет следующий трек"))
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.dim)
        }
    }
}

extension TrackAnalysis.Section.Kind {
    var title: String {
        switch self {
        case .intro: "Вступление"
        case .calm: "Куплет"
        case .chorus: "Припев"
        case .drop: "Дроп"
        case .breakdown: "Проигрыш"
        case .outro: "Концовка"
        }
    }
}

/// Весь трек целиком: щелчок перематывает.
struct Overview: View {
    let model: AppModel
    let deck: DeckModel
    @State private var held = false
    /// Взялись за флажок ухода, а не за саму дорожку.
    @State private var flag = false
    private func onExit(_ x: CGFloat, _ width: CGFloat, _ length: Double) -> Bool {
        guard deck.index == model.active, model.phase != 2, let t = model.leaveAt else { return false }
        return abs(x - width * t / length) < 10
    }
    /// Поют ли хотя бы половину этой полоски. Пустой список значит, что мы этого не знаем.
    private func sung(_ t: Double, _ long: Double, _ places: [ClosedRange<Double>]) -> Bool {
        places.isEmpty || places.reduce(0) { $0 + max(0, min(t + long, $1.upperBound) - max(t, $1.lowerBound)) } >= long / 2
    }
    private struct Spot: Equatable { var x: Double, mark: Double?, mine: Bool, leaving: Bool }
    var body: some View {
        if let a = deck.prepared?.analysis {
            let tint = Theme.tint(deck.index)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Canvas { ctx, size in
                        let n = Int(size.width / 3)
                        // Ярко там, где поют, цветом припевы. Где поют, неизвестно: ярко всё, как раньше.
                        let places = deck.prepared?.singing ?? []
                        var normal = Path(), hot = Path(), calm = Path(), calmHot = Path()
                        for i in 0..<n {
                            let t0 = Double(i) / Double(n) * a.duration
                            let k0 = i * a.waveLow.count / n, k1 = max(k0 + 1, (i + 1) * a.waveLow.count / n)
                            var v = 0
                            for k in k0..<min(k1, a.waveLow.count) { v += Int(a.waveLow[k]) + Int(a.waveMid[k]) }
                            let h = max(2, CGFloat(v) / CGFloat((k1 - k0) * 510) * size.height * 1.7)
                            let r = CGRect(x: CGFloat(i) * 3, y: (size.height - min(h, size.height)) / 2, width: 2, height: min(h, size.height))
                            if a.sections.first(where: { t0 >= $0.start && t0 < $0.end })?.kind.hot == true {
                                if sung(t0, a.duration / Double(n), places) { hot.addRect(r) } else { calmHot.addRect(r) }
                            } else if places.isEmpty || !sung(t0, a.duration / Double(n), places) { calm.addRect(r) } else { normal.addRect(r) }
                        }
                        ctx.fill(calm, with: .color(.white.opacity(places.isEmpty ? 0.34 : 0.2)))
                        ctx.fill(calmHot, with: .color(tint.opacity(0.36)))
                        ctx.fill(normal, with: .color(.white.opacity(0.85)))
                        ctx.fill(hot, with: .color(tint))
                    }
                    Live(fps: held ? 30 : 6, read: { () -> Spot in
                        let mine = deck.index == model.active, at = mine ? model.leaveAt : model.plan.map { model.waiting(deck) ? model.point(deck) : $0.arrive }
                        return Spot(x: half(geo.size.width * max(0, model.needle(deck)) / a.duration), mark: at.map { half(geo.size.width * min(1, $0 / a.duration)) }, mine: mine, leaving: mine && model.leaving)
                    }) { s in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Theme.ink.opacity(0.6)).frame(width: max(0, s.x))
                            Capsule().fill(.white).frame(width: 2).offset(x: s.x)
                            if let m = s.mark {
                                if s.mine { exit(geo.size, m, tint, s.leaving) } else {
                                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 8)).foregroundStyle(.white)
                                        .offset(x: m - 4, y: -geo.size.height / 2 - 1)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                    .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onContinuousHover { h in
                    if case .active(let p) = h, onExit(p.x, geo.size.width, a.duration) { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if !held { held = true; flag = onExit(g.startLocation.x, geo.size.width, a.duration) }
                    if flag {
                        // Просто нажали на флажок: ничего не двигаем.
                        if model.phase != 2, abs(g.translation.width) > 2 || deck.quitDrag != nil {
                            let bar = a.exitBar(near: max(0, min(1, g.location.x / geo.size.width)) * a.duration)
                            if deck.quitDrag != bar { deck.quitDrag = bar }
                        }
                    } else if model.phase != 2 { deck.scrub = max(0, min(1, g.location.x / geo.size.width)) * a.duration }
                }.onEnded { _ in held = false; if flag { flag = false; deck.release(model) } else { model.drop(deck) } })
            }
            .accessibilityLabel("Трек целиком, щелчок перематывает, флажок двигает место ухода")
            .help(deck.index == model.active ? "Ярко там, где поют, цветом припевы. Щелчок перематывает, флажок показывает, где песня уйдёт: его можно тянуть" : "Ярко там, где поют, цветом припевы. Щелчок выбирает, откуда песня вступит")
        } else {
            Capsule().fill(.white.opacity(0.06)).frame(height: 2)
        }
    }

    /// Где песня уйдёт: яркая черта с флажком. Дальше её уже не услышат, поэтому хвост притушен.
    @ViewBuilder private func exit(_ s: CGSize, _ x: CGFloat, _ tint: Color, _ leaving: Bool) -> some View {
        if leaving { Rectangle().fill(Theme.ink.opacity(0.62)).frame(width: max(0, s.width - x)).offset(x: x) }
        Capsule().fill(Theme.ink).frame(width: 7).offset(x: x - 3.5)
        Capsule().fill(tint).frame(width: 3, height: s.height + 6).frame(height: s.height).offset(x: x - 1.5, y: -1)
        Image(systemName: "arrowtriangle.down.fill").font(.system(size: 12)).foregroundStyle(tint)
            .offset(x: x - 6.5, y: -s.height / 2 - 3)
    }
}
