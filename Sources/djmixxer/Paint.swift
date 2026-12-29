import DJKit
import SwiftUI

/// Краски окна. Кто прочитал отсюда цвет, сам обновится, когда на деку ляжет другая песня.
@MainActor final class Paint {
    /// У каждой деки своя краска, поэтому новая песня на одной не перерисовывает вторую.
    @Observable final class Shade { fileprivate(set) var color: Color; init(_ c: Color) { color = c } }
    static let shared = Paint()
    static let base = [Palette(main: .init(1.0, 0.60, 0.36), second: .init(1.0, 0.45, 0.52)), Palette(main: .init(0.44, 0.85, 0.80), second: .init(0.42, 0.66, 0.95))]
    private(set) var decks = Paint.base
    let shades = Paint.base.map { Shade(Paint.color($0.main)) }
    private var kept: [URL: Palette] = [:], want: [URL?] = [nil, nil], song: [String?] = [nil, nil]

    static func color(_ c: SIMD3<Float>) -> Color { Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }

    /// Зовут на каждом кадре. Работа есть, только когда песня сменилась.
    func follow(_ i: Int, _ t: Track?) {
        guard song[i] != t?.id else { return }
        song[i] = t?.id
        let url = t?.coverURL(200)
        want[i] = url
        guard let url else { put(i, t == nil ? nil : hinted(t)); return }
        if let p = kept[url] { put(i, p); return }
        if let p = hinted(t) { put(i, p) }
        Task {
            guard let image = await Covers.load(url) else { return }
            let p = await Task.detached(priority: .utility) { Palette.from(image) }.value
            guard let p else { return }
            if kept.count > 400 { kept = [:] }
            kept[url] = p
            if want[i] == url { put(i, p) }
        }
    }

    /// Пока обложка не пришла или сети нет: цвет от Яндекса, если он не серый.
    private func hinted(_ t: Track?) -> Palette? {
        guard let hex = t?.color, hex.count == 7, let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        let c = SIMD3<Float>(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255)) / 255
        guard Palette.hsv(c).1 > 0.18 else { return nil }
        let m = Palette.lively(c)
        return Palette(main: m, second: Palette.lively(Palette.turn(m, 0.07)))
    }

    private func put(_ i: Int, _ p: Palette?) {
        let other = song[1 - i] == nil ? nil : decks[1 - i].main
        let new = (p ?? Self.base[i])
        let done = other.map(new.apart) ?? new
        guard decks[i] != done else { return }
        decks[i] = done
        shades[i].color = Self.color(done.main)
    }
}
