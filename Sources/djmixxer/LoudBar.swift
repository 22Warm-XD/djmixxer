import AppKit
import DJKit
import QuartzCore
import SwiftUI

/// Общая громкость и живой уровень в одной стеклянной трубке. Свет в ней: что звучит сейчас, ручка: сколько разрешено.
struct LoudBar: View {
    let read: () -> Float
    let write: (Float) -> Void
    let sound: () -> (level: Float, limiter: Float)
    /// Цвет играющей песни: трубка чуть подкрашена им, как и остальные панели.
    var tint: () -> Color = { Theme.text }
    /// Только для проверок: свет бегает, а звука нет.
    static var fake = false
    @State private var held: Float?
    @State private var start: Float?
    private final class Memory { var ear = Loud.Ear() }
    @State private var memory = Memory()

    private struct Words: Equatable { var percent: Int, zone: Loud.Zone }
    static func color(_ z: Loud.Zone) -> Color {
        switch z {
        case .clean: Color(red: 0.40, green: 0.86, blue: 0.62)
        case .edge: Color(red: 1, green: 0.79, blue: 0.36)
        case .over: Color(red: 1, green: 0.42, blue: 0.38)
        }
    }

    private func look() -> LoudGlass.Look {
        let s = Self.fake ? (level: Float(0.55 + 0.4 * abs(sin(CACurrentMediaTime() * 6))), limiter: Float(1)) : sound(), v = held ?? read()
        memory.ear.hear(level: s.level, limiter: s.limiter, at: CACurrentMediaTime())
        func spot(_ x: Double, _ step: Double) -> Double { (x * step).rounded() / step }
        return .init(peak: spot(Loud.place(memory.ear.peak), 300), top: spot(Loud.place(memory.ear.top), 300), knob: spot(Loud.place(v), 800),
                     zone: memory.ear.zone(v), hand: Loud.zone(v))
    }
    private func words() -> Words { let v = held ?? read(); return .init(percent: Int((v * 100).rounded()), zone: memory.ear.zone(v)) }

    var body: some View {
        let held = held // чтобы ручка шла за мышью сразу, а не со следующим взглядом
        HStack(spacing: 10) {
            Live(fps: 5, read: { _ = held; return (Double(self.held ?? read()) * 6).rounded(.up) / 6 }) { v in
                Image(systemName: v == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: v).font(.system(size: 12.5)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(width: 22, height: 34).accessibilityHidden(true)
            GeometryReader { g in
                Glass(look: look, tint: tint(), held: held != nil)
                    .overlay {
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { d in
                            let from = start ?? read()
                            if start == nil { start = from }
                            let v = Loud.drag(from: from, to: Loud.value((d.location.x - LoudGlass.edge) / max(1, g.size.width - LoudGlass.edge * 2)))
                            // Порог чувствуется пальцем на трекпаде.
                            if Loud.zone(v) != Loud.zone(self.held ?? from) || v == Loud.over && self.held != v { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
                            self.held = v; write(v)
                        }.onEnded { _ in start = nil; self.held = nil })
                    }
            }
            .frame(minWidth: 180, maxWidth: 360)
            .help("Общая громкость, клавиши − и =. Свет: что звучит сейчас. Зелёное: звук чистый. Жёлтое: почти предел. Красное: громче уже не станет, звук плющит. В красное пускает только со второго раза, чтобы не оглушить зал случайно")
            Live(fps: 5, read: { _ = held; return words() }) { label($0) }
                .overlay { Button { if memory.ear.zone(read()) != .clean { write(Loud.relief(read())) } } label: { Color.clear.contentShape(Rectangle()) }.buttonStyle(.plain) }
                .frame(width: 104, height: 34)
                .help("Нажми, когда жёлтое или красное: громкость сама вернётся в зелёное")
        }
        .frame(height: 34)
        .accessibilityElement().accessibilityLabel("Общая громкость").accessibilityValue("\(Int(read() * 100)) процентов")
        .accessibilityAdjustableAction { write(Loud.step(read(), up: $0 == .increment, held: false)) }
    }

    private func label(_ l: Words) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(l.percent == 0 ? "Звук выключен" : ["Звук чистый", "Почти предел", "Перегруз"][l.zone.rawValue]).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(l.percent == 0 ? Theme.dim : Self.color(l.zone))
            Text(l.zone == .over ? "нажми, убавлю" : "громкость \(l.percent)").font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.dim)
        }
        .contentTransition(.opacity).animation(.smooth(duration: 0.25), value: l.zone)
        .lineLimit(1).fixedSize().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private struct Glass: NSViewRepresentable {
        let look: () -> LoudGlass.Look
        let tint: Color
        let held: Bool
        func makeNSView(context: Context) -> LoudGlass { LoudGlass(look) }
        func updateNSView(_ v: LoudGlass, context: Context) { v.set(look, tint: NSColor(tint), held: held) }
        static func dismantleNSView(_ v: LoudGlass, coordinator: ()) { v.stop() }
    }
}

/// Сама трубка. Собрана из слоёв Core Animation: программа пятнадцать раз в секунду говорит, куда прийти свету,
/// а плавное движение между этими местами рисует система. Процессор почти не занят, в тишине не занят совсем.
final class LoudGlass: NSView {
    struct Look: Equatable { var peak: Double, top: Double, knob: Double, zone: Loud.Zone, hand: Loud.Zone }
    /// От края до середины ручки в крайнем положении.
    static let edge = 8.0
    private static let thick = 14.0, fps = 15.0

    private var look: () -> Look, shown: Look?
    private var held = false, timer: Timer?, hum = false, alarm = false
    private let tube = CALayer(), stain = CAGradientLayer(), rest = CAGradientLayer(), light = CALayer(), glow = CAGradientLayer(), head = CAGradientLayer(), sheen = CAGradientLayer()
    private let shine = CAGradientLayer(), marks = [CALayer(), CALayer()], top = CALayer(), rim = CALayer()
    private let knob = CALayer(), face = CAGradientLayer(), grip = CALayer()

    init(_ look: @escaping () -> Look) {
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        func white(_ a: Double) -> CGColor { NSColor.white.withAlphaComponent(a).cgColor }
        func black(_ a: Double) -> CGColor { NSColor.black.withAlphaComponent(a).cgColor }

        tube.backgroundColor = black(0.34); tube.masksToBounds = true
        stain.startPoint = .init(x: 0, y: 0.5); stain.endPoint = .init(x: 1, y: 0.5)
        for g in [rest, glow] { g.startPoint = .init(x: 0, y: 0.5); g.endPoint = .init(x: 1, y: 0.5) }
        rest.opacity = 0.20
        light.masksToBounds = true; light.anchorPoint = .init(x: 0, y: 0.5)
        head.type = .radial; head.startPoint = .init(x: 0.5, y: 0.5); head.endPoint = .init(x: 1, y: 1); head.colors = [white(0.75), white(0)]
        sheen.startPoint = .init(x: 0, y: 0.5); sheen.endPoint = .init(x: 1, y: 0.5); sheen.colors = [white(0), white(0.32), white(0)]; sheen.isHidden = true
        // Стекло: светлая полоска сверху, тень под ней, отсвет у нижнего края.
        shine.startPoint = .init(x: 0.5, y: 1); shine.endPoint = .init(x: 0.5, y: 0)
        shine.colors = [white(0.34), white(0.10), black(0.10), white(0.07)]; shine.locations = [0, 0.38, 0.55, 1]
        rim.borderWidth = 1; rim.borderColor = white(0.16)
        for m in marks { m.backgroundColor = black(0.45) }
        top.backgroundColor = white(0.85); top.cornerRadius = 1
        light.addSublayer(glow); light.addSublayer(sheen); light.addSublayer(head)
        for l in [stain, rest, light, top] + marks + [shine] { tube.addSublayer(l) }

        face.startPoint = .init(x: 0.5, y: 1); face.endPoint = .init(x: 0.5, y: 0)
        face.colors = [white(1), NSColor(white: 0.90, alpha: 0.96).cgColor, NSColor(white: 0.74, alpha: 0.94).cgColor]; face.locations = [0, 0.45, 1]
        face.borderWidth = 0.75; face.borderColor = white(0.9)
        knob.shadowColor = .black; knob.shadowOpacity = 0.5; knob.shadowRadius = 4; knob.shadowOffset = .init(width: 0, height: -1.5)
        knob.addSublayer(face); knob.addSublayer(grip)
        for l in [tube, rim, knob] { layer?.addSublayer(l) }
        for l in [tube, stain, rest, light, glow, head, sheen, shine, rim, top, knob, face, grip] + marks { l.contentsScale = 2 }
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Нажатия ловит то, что сверху.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ look: @escaping () -> Look, tint: NSColor, held: Bool) {
        self.look = look
        let c = tint.usingColorSpace(.sRGB) ?? .white
        CATransaction.begin(); CATransaction.setAnimationDuration(0.6)
        stain.colors = [c.withAlphaComponent(0.30).cgColor, c.withAlphaComponent(0.10).cgColor]
        CATransaction.commit()
        if held != self.held {
            self.held = held
            // Ручка чуть подрастает под пальцем и пружинит обратно.
            let a = CASpringAnimation(keyPath: "transform.scale"); a.fromValue = knob.presentation()?.value(forKeyPath: "transform.scale") ?? 1; a.toValue = held ? 1.14 : 1
            a.stiffness = 420; a.damping = 20; a.duration = a.settlingDuration
            CATransaction.begin(); CATransaction.setDisableActions(true); knob.setAffineTransform(.init(scaleX: held ? 1.14 : 1, y: held ? 1.14 : 1)); CATransaction.commit()
            knob.add(a, forKey: "рост")
        }
        step()
    }

    // MARK: Размер

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let w = bounds.width, r = CGRect(x: 0, y: (bounds.height - Self.thick) / 2, width: w, height: Self.thick), inside = CGRect(origin: .zero, size: r.size)
        tube.frame = r; rim.frame = r; tube.cornerRadius = Self.thick / 2; rim.cornerRadius = Self.thick / 2
        for l in [stain, rest, shine] { l.frame = inside }
        light.cornerRadius = Self.thick / 2; light.position = .init(x: 0, y: Self.thick / 2); glow.frame = inside
        head.bounds = .init(x: 0, y: 0, width: 44, height: 30); sheen.frame = .init(x: -90, y: 0, width: 90, height: Self.thick)
        // Цвета сходятся у порогов мягко, но на самом пороге уже новый.
        func at(_ v: Float) -> NSNumber { NSNumber(value: w > 0 ? spot(Loud.place(v)) / w : 0) }
        let c = [Loud.Zone.clean, .edge, .over].map { NSColor(LoudBar.color($0)).cgColor }
        for g in [rest, glow] { g.colors = [c[0], c[0], c[1], c[1], c[2], c[2]]; g.locations = [0, at(Loud.edge - 0.025), at(Loud.edge + 0.005), at(Loud.over - 0.02), at(Loud.over + 0.005), 1] }
        for (m, v) in zip(marks, [Loud.edge, Loud.over]) { m.frame = .init(x: (spot(Loud.place(v)) * 2).rounded() / 2 - 0.5, y: 0, width: 1, height: Self.thick) }
        top.bounds = .init(x: 0, y: 0, width: 2, height: Self.thick - 5)
        let k = CGRect(x: 0, y: 0, width: 14, height: 28)
        knob.bounds = k; face.frame = k; face.cornerRadius = 7; knob.shadowPath = CGPath(roundedRect: k, cornerWidth: 7, cornerHeight: 7, transform: nil)
        grip.frame = .init(x: 5.75, y: 8, width: 2.5, height: 12); grip.cornerRadius = 1.25
        CATransaction.commit()
        shown = nil; step()
    }
    private func spot(_ place: Double) -> Double { Self.edge + place * max(0, bounds.width - Self.edge * 2) }

    // MARK: Движение

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        let t = Timer(timeInterval: 1 / Self.fps, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 0.2 / Self.fps
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() { timer?.invalidate(); timer = nil }
    private func tick() {
        guard LiquidView.always || window?.occlusionState.contains(.visible) == true else { return }
        step()
    }

    private func step() {
        guard bounds.width > 0 else { return }
        let l = look(), old = shown
        guard l != old else { return }
        shown = l
        let y = bounds.height / 2, mid = Self.thick / 2
        CATransaction.begin()
        CATransaction.setDisableActions(old == nil)
        // Свет приходит к новому месту ровно к следующему взгляду, поэтому движется без рывков.
        CATransaction.setAnimationDuration(1.3 / Self.fps); CATransaction.setAnimationTimingFunction(.init(name: .linear))
        let x = l.peak < 0.004 ? 0 : spot(l.peak)
        light.bounds = .init(x: 0, y: 0, width: x, height: Self.thick)
        head.position = .init(x: max(0, x - 5), y: mid); head.opacity = Float(min(1, l.peak * 1.3))
        CATransaction.setAnimationDuration(l.top > (old?.top ?? 0) ? 0.08 : 0.45)
        top.position = .init(x: spot(l.top), y: mid); top.opacity = l.top < 0.02 || l.top - l.peak < 0.015 ? 0 : 0.75
        CATransaction.commit()

        if l.knob != old?.knob {
            let p = CGPoint(x: spot(l.knob), y: y)
            // За мышью идём сразу. Клавиша или «убавлю»: ручка доезжает пружиной.
            if let old, !held, abs(l.knob - old.knob) > 0.004 {
                let a = CASpringAnimation(keyPath: "position.x"); a.fromValue = knob.presentation()?.position.x ?? knob.position.x; a.toValue = p.x
                a.stiffness = 260; a.damping = 24; a.duration = a.settlingDuration
                knob.add(a, forKey: "место")
            } else { knob.removeAnimation(forKey: "место") }
            CATransaction.begin(); CATransaction.setDisableActions(true); knob.position = p; CATransaction.commit()
        }
        if l.hand != old?.hand {
            CATransaction.begin(); CATransaction.setDisableActions(old == nil); CATransaction.setAnimationDuration(0.25)
            grip.backgroundColor = NSColor(LoudBar.color(l.hand)).blended(withFraction: 0.35, of: .black)?.cgColor
            knob.shadowColor = l.hand == .clean ? .black : NSColor(LoudBar.color(l.hand)).cgColor
            CATransaction.commit()
        }
        // Блик плывёт, только пока играет музыка.
        if (l.peak > 0.05) != hum {
            hum.toggle(); sheen.isHidden = !hum
            if hum { let a = CABasicAnimation(keyPath: "position.x"); a.fromValue = -60; a.toValue = bounds.width + 60; a.duration = 5; a.repeatCount = .infinity; a.preferredFrameRateRange = .init(minimum: 24, maximum: 60, preferred: 30); sheen.add(a, forKey: "блик") } else { sheen.removeAllAnimations() }
        }
        // Перегруз: трубка тихо дышит красным краем.
        if (l.zone == .over) != alarm {
            alarm.toggle()
            rim.borderColor = alarm ? NSColor(LoudBar.color(.over)).cgColor : NSColor.white.withAlphaComponent(0.16).cgColor
            if alarm { let a = CABasicAnimation(keyPath: "opacity"); a.fromValue = 1; a.toValue = 0.35; a.duration = 0.6; a.autoreverses = true; a.repeatCount = .infinity; a.preferredFrameRateRange = .init(minimum: 24, maximum: 60, preferred: 30); rim.add(a, forKey: "тревога") } else { rim.removeAnimation(forKey: "тревога") }
        }
    }
}
