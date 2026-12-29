import DJKit
import SwiftUI

/// Кусочек экрана, который меняется часто: время, громкость, бегунок.
/// Раньше каждый такой кусочек заставлял SwiftUI пересчитывать всё окно, и это съедало половину ядра даже на паузе.
/// Здесь он живёт отдельно: сам следит за своим числом и перерисовывает только себя и только когда оно изменилось.
struct Live<Value: Equatable, Content: View>: NSViewRepresentable {
    /// Сколько раз в секунду смотреть на число.
    var fps: Double = 5
    let read: () -> Value
    @ViewBuilder let content: (Value) -> Content

    func makeNSView(context: Context) -> LiveHost<Value, Content> { LiveHost(read, content) }
    func updateNSView(_ v: LiveHost<Value, Content>, context: Context) { v.set(fps, read, content) }
    static func dismantleNSView(_ v: LiveHost<Value, Content>, coordinator: ()) { v.stop() }
    /// Место всегда даёт окно вокруг, поэтому смена числа не двигает соседей.
    func sizeThatFits(_ p: ProposedViewSize, nsView: LiveHost<Value, Content>, context: Context) -> CGSize? { p.replacingUnspecifiedDimensions(by: .zero) }
}

final class LiveHost<Value: Equatable, Content: View>: NSView {
    private var read: () -> Value
    private var content: (Value) -> Content
    private var shown: Value
    private var fps = 0.0
    private var timer: Timer?
    private let host: NSHostingView<Content>

    init(_ read: @escaping () -> Value, _ content: @escaping (Value) -> Content) {
        self.read = read; self.content = content
        shown = read()
        host = NSHostingView(rootView: content(shown))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Нажатия ловит то, что вокруг.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ fps: Double, _ read: @escaping () -> Value, _ content: @escaping (Value) -> Content) {
        self.read = read; self.content = content
        shown = read()
        host.rootView = content(shown)
        guard fps != self.fps else { return }
        self.fps = fps
        start()
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); start() }

    private func start() {
        stop()
        guard window != nil, fps > 0 else { return }
        let t = Timer(timeInterval: 1 / fps, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 0.2 / fps // пусть система собирает такие проверки вместе
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() { timer?.invalidate(); timer = nil }

    private func look() {
        guard LiquidView.always || window?.occlusionState.contains(.visible) == true else { return }
        let v = read()
        guard v != shown else { return }
        shown = v
        host.rootView = content(v)
    }
}

/// До половины точки: мельче на экране всё равно не видно.
func half(_ x: Double) -> Double { x.isFinite ? (x * 2).rounded() / 2 : 0 }

/// Смотрит пять раз в секунду, а перерисовывает, только когда увиденное поменялось.
struct OnChange<Key: Equatable, Content: View>: View {
    let look: () -> Key
    @ViewBuilder let content: () -> Content
    @State private var seen: Key?
    /// Слежка живёт дольше одной песни, поэтому каждый раз берёт свежий вопрос, а не тот, с которого началась.
    private final class Eye { var look: (() -> Key)? }
    @State private var eye = Eye()
    var body: some View {
        let _ = seen, _ = (eye.look = look)
        content().task {
            while !Task.isCancelled {
                if let k = eye.look?(), k != seen { seen = k }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}

/// Строчка длинного списка. Ближние строятся сразу, дальние чуть погодя и по одной: когда песня встаёт на деку,
/// весь её текст разом подвешивал картинку. Место под строчку задано заранее, поэтому прокрутка не сбивается.
/// Совсем далёкие не держим вовсе: сотня живых строчек задерживала картинку на каждой новой строчке песни.
struct Soon<Content: View>: View {
    /// Дальше этого строчку не видно и не скоро станет видно.
    static var reach: Int { 10 }
    /// Сколько строчек до той, что на экране.
    let away: Int
    @ViewBuilder let content: () -> Content
    @State private var ready = false
    var body: some View {
        if away > Self.reach { Color.clear } else if ready || away <= 3 { content() } else {
            Color.clear.task {
                try? await Task.sleep(for: .milliseconds(80 + away * 12))
                if !Task.isCancelled { ready = true }
            }
        }
    }
}

private struct Hovering: ViewModifier {
    @Binding var on: Bool
    private final class Wait { var task: Task<Void, Never>? }
    @State private var wait = Wait()
    func body(content: Content) -> some View {
        content.onHover { over in
            wait.task?.cancel()
            guard over else { if on { on = false }; return }
            wait.task = Task { try? await Task.sleep(for: .milliseconds(50)); if !Task.isCancelled { on = true } }
        }
    }
}

extension View {
    /// Пока этот список листают, тяжёлый счёт в фоне замирает и не отбирает процессор у картинки.
    func easing() -> some View { onScrollGeometryChange(for: Int.self) { Int($0.contentOffset.y / 24) } action: { _, _ in Voice.ease() } }

    /// Курсор задержался, а не пролетел мимо: при прокрутке строки под ним не перестраиваются на каждом шаге.
    func hovering(_ on: Binding<Bool>) -> some View { modifier(Hovering(on: on)) }
}

/// Очередь кадров к экрану. Если видеокарта раз запнулась, очередь забивается, и дальше главный поток ждёт экран на каждом кадре:
/// движение секундами идёт рвано. Поэтому после долгого ожидания один кадр пропускаем, и очередь снова свободна.
struct Line {
    private var skip = false, last = 0.0
    var free: Bool { mutating get { defer { skip = false }; return !skip } }
    mutating func wait<T>(_ take: () -> T) -> T {
        let from = CACurrentMediaTime(), got = take(), now = CACurrentMediaTime()
        // Не чаще четырёх раз в секунду: если видеокарта занята всерьёз, пропуски не помогут.
        if now - from > 0.004, now - last > 0.25 { skip = true; last = now }
        return got
    }
}

/// Столбик строчек для прокрутки. Ленивый столбик прикидывает свою высоту на глаз. Когда песен столько, что они почти
/// влезают, полоса прокрутки из-за этого то появляется, то пропадает, и окно зависает намертво. Поэтому короткий список строится
/// целиком, а ленивый остаётся для длинного: он всегда выше окна.
struct Pile<Content: View>: View {
    let count: Int
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    var body: some View {
        if count > 60 { LazyVStack(alignment: .leading, spacing: spacing, content: content) }
        else { VStack(alignment: .leading, spacing: spacing, content: content).frame(maxWidth: .infinity, alignment: .leading) }
    }
}
