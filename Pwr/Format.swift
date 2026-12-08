import Foundation

enum Format {
    static func watts(_ w: Double, signed: Bool = false) -> String {
        let value = abs(w) < 10 ? String(format: "%.1f", abs(w)) : String(format: "%.0f", abs(w))
        guard signed else { return "\(value) W" }
        return (w >= 0 ? "+" : "−") + value + " W"
    }

    /// For small per-app figures: "0.34 W", "<0.01 W", "1.2 W".
    static func smallWatts(_ w: Double) -> String {
        if w < 0.01 { return "<0.01 W" }
        if w < 1 { return String(format: "%.2f W", w) }
        return watts(w)
    }

    static func duration(minutes m: Int) -> String {
        let h = m / 60, min = m % 60
        if h == 0 { return "\(min)m" }
        return min == 0 ? "\(h)h" : "\(h)h \(min)m"
    }

    static func volts(_ v: Double) -> String {
        v.rounded() == v ? String(format: "%.0f V", v) : String(format: "%.1f V", v)
    }

    static func amps(_ a: Double) -> String {
        String(format: "%.1f A", a)
    }
}
