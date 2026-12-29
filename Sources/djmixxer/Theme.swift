import DJKit
import MixCore
import SwiftUI

enum Theme {
    static let ink = Color(red: 0.075, green: 0.08, blue: 0.09)
    static let graphite = Color(red: 0.135, green: 0.142, blue: 0.158)
    static let text = Color(red: 0.94, green: 0.95, blue: 0.96)
    static let dim = Color(red: 0.62, green: 0.64, blue: 0.68)
    static let decks = [Color(red: 1.0, green: 0.60, blue: 0.36), Color(red: 0.44, green: 0.85, blue: 0.80)]

    /// Цвет деки, снятый с обложки её песни.
    @MainActor static func tint(_ i: Int) -> Color { Paint.shared.shades[i].color }

    static func color(_ hex: String?) -> Color? {
        guard let hex, hex.count == 7, let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

func clockText(_ t: Double) -> String {
    let s = max(0, Int(t.rounded(.down)))
    return "\(s / 60):" + String(format: "%02d", s % 60)
}

/// Крутилка: тянешь вверх или вниз, двойной щелчок возвращает в центр.
struct Knob: View {
    let title: String
    let help: String
    let range: ClosedRange<Float>
    let neutral: Float
    let tint: Color
    let read: () -> Float
    let write: (Float) -> Void
    @State private var start: Float?

    var body: some View {
        VStack(spacing: 5) {
            Live(fps: 30, read: { ((read() - range.lowerBound) / (range.upperBound - range.lowerBound) * 500).rounded() / 500 }) { at in
                let k = CGFloat(at)
                let n = CGFloat((neutral - range.lowerBound) / (range.upperBound - range.lowerBound))
                ZStack {
                    Circle().fill(.white.opacity(0.06))
                    Circle().trim(from: 0, to: 0.75).stroke(.white.opacity(0.14), style: .init(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(135))
                    Circle().trim(from: min(k, n) * 0.75, to: max(k, n) * 0.75 + 0.001)
                        .stroke(tint, style: .init(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(135))
                    Capsule().fill(Theme.text).frame(width: 2.5, height: 8).offset(y: -8).rotationEffect(.degrees(-135 + 270 * k))
                }
            }
            .frame(width: 34, height: 34)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.dim).lineLimit(1).fixedSize()
        }
        .frame(width: 37)
        .overlay { grip }
        .help(help)
        .accessibilityElement()
        .accessibilityLabel(help)
        .accessibilityValue(String(format: "%.2f", read()))
        .accessibilityAdjustableAction { d in
            let step = (range.upperBound - range.lowerBound) / 20
            write(min(range.upperBound, max(range.lowerBound, read() + (d == .increment ? step : -step))))
        }
    }

    private var grip: some View {
        Color.clear.contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1).onChanged { g in
            let s = start ?? read()
            start = s
            let span = range.upperBound - range.lowerBound
            var v = s - Float(g.translation.height) / 130 * span
            if abs(v - neutral) < span * 0.025 { v = neutral }
            write(min(range.upperBound, max(range.lowerBound, v)))
        }.onEnded { _ in start = nil })
        .onTapGesture(count: 2) { write(neutral) }
    }
}

extension View {
    /// `glow`: цвет песни мягко ложится сверху панели и к низу сходит на нет.
    func panel(_ radius: CGFloat = 22, glow: Color? = nil) -> some View {
        background { if let glow { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(LinearGradient(colors: [glow.opacity(0.20), glow.opacity(0.04)], startPoint: .top, endPoint: .bottom)) } }
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.black.opacity(0.22)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.07)))
    }
}

/// Подсказка клавиши прямо на кнопке.
struct KeyHint: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(.system(size: 10.5, weight: .bold, design: .rounded)).padding(.horizontal, 5).frame(minWidth: 17, minHeight: 16)
            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(.primary.opacity(0.14))).opacity(0.75)
    }
}

/// Кнопка со списком. Обычное меню macOS замораживает анимации, пока открыто, а такое окошко нет.
struct Choice<Label: View, Content: View>: View {
    var width: CGFloat = 290
    @ViewBuilder var content: (@escaping () -> Void) -> Content
    @ViewBuilder var label: () -> Label
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: { label() }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) { content { open = false } }.padding(8).frame(width: width).foregroundStyle(Theme.text).preferredColorScheme(.dark)
            }
    }
}

struct ChoiceRow: View {
    let title: String
    var hint: String?
    var icon: String?
    var on = false
    let act: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            HStack(spacing: 10) {
                if let icon { Image(systemName: icon).frame(width: 20) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    if let hint { Text(hint).font(.system(size: 11.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 4)
                if on { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(hover ? 0.12 : 0))).contentShape(Rectangle())
        }
        .buttonStyle(.tap).onHover { hover = $0 }
    }
}

/// Полоска громкости. Системный ползунок тоже останавливает анимации, пока его тянут.
struct VolumeBar: View {
    let title: String
    let tint: Color
    let read: () -> Float
    let write: (Float) -> Void
    /// Сама движется только во время смены. В остальное время обновляем редко, чтобы не нагружать Мак.
    var live = false
    var small = false
    @State private var held: Float?
    var body: some View {
        let held = held
        GeometryReader { g in
            Live(fps: live ? 30 : 4, read: { half(max(0, g.size.width - 14) * Double(min(1, max(0, held ?? read())))) }) { x in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12)).frame(height: small ? 3 : 5)
                    Capsule().fill(tint).frame(width: 7 + x, height: small ? 3 : 5)
                    Circle().fill(Theme.text).frame(width: 14, height: 14).scaleEffect(small ? 0.72 : 1).offset(x: x)
                }
                .frame(maxHeight: .infinity)
            }
            .overlay { Color.clear.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { let v = Float(min(1, max(0, ($0.location.x - 7) / max(1, g.size.width - 14)))); self.held = v; write(v) }.onEnded { _ in Task { try? await Task.sleep(for: .milliseconds(300)); self.held = nil } }) }
        }
        .frame(height: small ? 28 : 32).help(title)
        .accessibilityElement().accessibilityLabel(title).accessibilityValue("\(Int(read() * 100)) процентов")
        .accessibilityAdjustableAction { write(min(1, max(0, read() + ($0 == .increment ? 0.05 : -0.05)))) }
    }
}

/// Нажимается вся кнопка и ещё немного вокруг, а не только буквы и значок.
struct TapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle().inset(by: -5))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? 0.12 : 0)
            .animation(.smooth(duration: 0.12), value: configuration.isPressed)
    }
}
extension ButtonStyle where Self == TapStyle { static var tap: TapStyle { .init() } }
