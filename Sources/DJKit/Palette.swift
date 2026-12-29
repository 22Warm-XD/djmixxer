import CoreGraphics
import Foundation

/// Цвета песни, снятые с самой обложки: главный и второй.
public struct Palette: Equatable, Sendable {
    public var main: SIMD3<Float>, second: SIMD3<Float>
    /// Обложка чёрно-белая: своего цвета у неё нет.
    public var gray = false
    public init(main: SIMD3<Float>, second: SIMD3<Float>, gray: Bool = false) { self.main = main; self.second = second; self.gray = gray }

    /// Яндекс для половины песен отдаёт просто серый, поэтому смотрим на картинку сами.
    /// Каждая точка голосует за свой оттенок, сочные и светлые голосуют сильнее, кожа и бежевый слабее.
    public static func from(_ image: CGImage) -> Palette? {
        let n = 40
        var raw = [UInt8](repeating: 0, count: n * n * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: &raw, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .medium
        c.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        return from(pixels: raw)
    }

    public static func from(pixels raw: [UInt8]) -> Palette? {
        let bins = 24, count = raw.count / 4
        guard count > 0 else { return nil }
        var vote = [Float](repeating: 0, count: bins), sum = [SIMD3<Float>](repeating: .zero, count: bins), all = SIMD3<Float>.zero
        for i in 0..<count {
            let p = SIMD3<Float>(Float(raw[i * 4]), Float(raw[i * 4 + 1]), Float(raw[i * 4 + 2])) / 255
            all += p
            let (h, s, v) = hsv(p)
            guard s > 0.16, v > 0.14 else { continue }
            let w = s * s * (0.35 + v) * ((0.02...0.12).contains(h) && s < 0.55 ? 0.35 : 1), b = min(bins - 1, Int(h * Float(bins)))
            vote[b] += w; sum[b] += p * w
        }
        // Соседние оттенки считаем вместе, иначе один цвет делится на границе пополам.
        let wide = (0..<bins).map { vote[$0] + 0.6 * (vote[($0 + 1) % bins] + vote[($0 + bins - 1) % bins]) }
        let top = wide.indices.max { wide[$0] < wide[$1] }!
        guard vote.reduce(0, +) / Float(count) > 0.006, vote[top] > 0 else {
            let g = max(0.72, (all / Float(count)).max()), c = SIMD3<Float>(g * 0.96, g * 0.98, g)
            return Palette(main: c, second: c * 0.8, gray: true)
        }
        func mean(_ b: Int) -> SIMD3<Float> { sum[b] / max(1e-6, vote[b]) }
        func far(_ a: Int, _ b: Int) -> Int { let d = abs(a - b); return min(d, bins - d) }
        let other = wide.indices.filter { far($0, top) >= 4 && vote[$0] > 0 }.max { wide[$0] < wide[$1] }
        let main = mean(top), second = other.flatMap { wide[$0] > wide[top] * 0.12 ? mean($0) : nil } ?? turn(main, 0.07)
        return Palette(main: lively(main), second: lively(second))
    }

    /// Цвет для тёмного окна: сочный, но не кислотный, и достаточно светлый, чтобы на нём читались тёмные буквы.
    public static func lively(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let (h, s, v) = hsv(c)
        var out = rgb(h, min(0.78, max(0.42, s * 1.15)), max(0.92, v))
        for _ in 0..<12 where light(out) < 0.5 { out += (SIMD3<Float>(1, 1, 1) - out) * 0.1 }
        return out
    }
    public static func light(_ c: SIMD3<Float>) -> Float { c.x * 0.30 + c.y * 0.59 + c.z * 0.11 }
    public static func turn(_ c: SIMD3<Float>, _ by: Float) -> SIMD3<Float> { let (h, s, v) = hsv(c); return rgb((h + by + 1).truncatingRemainder(dividingBy: 1), s, v) }
    /// Насколько цвета разные на вид. Меньше 0.3, и две волны уже не различить.
    public static func gap(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = a - b; return (d * d).sum().squareRoot() }

    /// Две песни рядом обязаны различаться: у новой берём второй цвет обложки, а не хватает, сдвигаем оттенок.
    public func apart(from o: SIMD3<Float>) -> Palette {
        if Self.gap(main, o) >= 0.3 { return self }
        if Self.gap(second, o) >= 0.3 { return Palette(main: second, second: main, gray: gray) }
        let vivid = gray ? Self.rgb(0.58, 0.45, 0.95) : main
        for by: Float in [0.12, -0.12, 0.2, -0.2, 0.33, 0.5] { let c = Self.lively(Self.turn(vivid, by)); if Self.gap(c, o) >= 0.3 { return Palette(main: c, second: main, gray: gray) } }
        return self
    }

    public static func hsv(_ c: SIMD3<Float>) -> (Float, Float, Float) {
        let hi = c.max(), lo = c.min(), d = hi - lo
        guard d > 1e-5 else { return (0, 0, hi) }
        let h: Float = hi == c.x ? (c.y - c.z) / d : hi == c.y ? 2 + (c.z - c.x) / d : 4 + (c.x - c.y) / d
        return ((h / 6 + 1).truncatingRemainder(dividingBy: 1), d / hi, hi)
    }
    public static func rgb(_ h: Float, _ s: Float, _ v: Float) -> SIMD3<Float> {
        func f(_ n: Float) -> Float { let k = (n + h * 6).truncatingRemainder(dividingBy: 6); return v - v * s * max(0, min(1, min(k, 4 - k))) }
        return .init(f(5), f(3), f(1))
    }
}

