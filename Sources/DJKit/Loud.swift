import Foundation

/// Общая громкость: где звук чистый, где уже предел, а где защита от перегруза плющит музыку.
/// Пороги сняты с настоящих песен и их сведений: до 0,8 защита вмешивается меньше 5% времени, до 0,9 около 10%, на полной до 20%.
public enum Loud {
    public enum Zone: Int, Sendable { case clean, edge, over }
    public static let edge: Float = 0.8, over: Float = 0.9

    public static func zone(_ v: Float) -> Zone { v <= edge + 0.001 ? .clean : v <= over + 0.001 ? .edge : .over }

    /// Шкала: верх растянут, чтобы у порогов можно было попасть точно.
    public static func place(_ v: Float) -> Double { pow(Double(min(1, max(0, v))), 1.5) }
    public static func value(_ place: Double) -> Float { Float(pow(min(1, max(0, place)), 1 / 1.5)) }

    /// Одним движением в красное не попасть: случайный щелчок не должен оглушить зал. Второе движение, уже от порога, пускает дальше.
    public static func drag(from start: Float, to v: Float) -> Float { start < over - 0.01 ? min(v, over) : v }

    /// Шаг клавишей. Зажатая клавиша останавливается на каждом пороге, дальше только новым нажатием.
    public static func step(_ v: Float, up: Bool, held: Bool) -> Float {
        guard up else { return max(0, v - 0.05) }
        for t in [edge, over] {
            if abs(v - t) < 0.005 { return held ? v : min(1, t + 0.05) }
            if v < t, v + 0.05 > t - 0.005 { return t }
        }
        return min(1, v + 0.05)
    }
    /// Куда убавить, когда перегруз: в зелёное, а если уже в зелёном и песня сама громкая, ещё чуть тише.
    public static func relief(_ v: Float) -> Float { v > edge + 0.001 ? edge : v * 0.85 }

    /// Что показывает шкала прямо сейчас.
    public struct Ear: Sendable {
        /// Пик звука до защиты: видно, насколько он вылез бы за предел.
        public private(set) var peak: Float = 0
        /// Самый громкий пик за последнюю секунду с лишним.
        public private(set) var top: Float = 0
        private var topAt = 0.0, last = 0.0, squeezed = 0.0, alarm = false
        public init() {}

        public mutating func hear(level: Float, limiter: Float, at t: Double) {
            let dt = min(0.5, max(0, t - last)); last = t
            peak = min(1, max(0, level / max(0.1, limiter)))
            if peak >= top || t - topAt > 1.2 { top = peak; topAt = t }
            // Доля времени за последние секунды, когда звук прижат сильнее чем на децибел.
            squeezed += ((limiter < 0.89 ? 1 : 0) - squeezed) * (1 - exp(-dt / 3))
            // Включается и гаснет на разной высоте, чтобы надпись не мигала.
            alarm = squeezed > (alarm ? 0.12 : 0.3)
        }
        /// Надпись: по ручке и по тому, что на самом деле происходит со звуком.
        public func zone(_ v: Float) -> Zone { alarm ? .over : Loud.zone(v) }
    }
}
