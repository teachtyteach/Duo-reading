import SwiftUI
import UIKit

extension UIColor {
    convenience init(rgb hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        if s.count == 6 {
            self.init(red: CGFloat((value >> 16) & 0xff) / 255,
                      green: CGFloat((value >> 8) & 0xff) / 255,
                      blue: CGFloat(value & 0xff) / 255, alpha: 1)
        } else {
            self.init(white: 0.2, alpha: 1)
        }
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", c(r), c(g), c(b))
    }

    /// Blends toward another color. `t` = 0 is this color, 1 is the other.
    func mixed(with other: UIColor, _ t: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: a1 + (a2 - a1) * t)
    }

    var luminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

extension Color {
    init(rgb hex: String) { self.init(uiColor: UIColor(rgb: hex)) }
}

/// The look of Duo Reader outside the page.
enum DR {
    static let cream = Color(rgb: "#f3ecd9")
    static let brass = Color(rgb: "#c9a25a")
    static let gold = Color(rgb: "#e9c983")
    static let uiCream = UIColor(rgb: "#f3ecd9")
    static let uiBrass = UIColor(rgb: "#c9a25a")
    static let uiGold = UIColor(rgb: "#e9c983")

    static func display(_ size: CGFloat, italic: Bool = false) -> Font {
        .custom(italic ? "InstrumentSerif-Italic" : "InstrumentSerif-Regular", fixedSize: size)
    }

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("InstrumentSans-Regular", fixedSize: size).weight(weight)
    }

    static func uiDisplay(_ size: CGFloat, italic: Bool = false) -> UIFont {
        UIFont(name: italic ? "InstrumentSerif-Italic" : "InstrumentSerif-Regular", size: size)
            ?? UIFont.systemFont(ofSize: size).withDesign(.serif)
    }

    static func uiSans(_ size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        if let f = UIFont(name: "InstrumentSans-Regular", size: size) {
            return f.withVariation(weight: weight)
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }

    /// Background for a book's world: its cloth color, deepened.
    static func ground(for hex: String) -> (top: Color, mid: Color, bottom: Color) {
        let base = UIColor(rgb: hex)
        let light = base.mixed(with: .white, 0.10)
        let deep = base.mixed(with: .black, 0.45)
        let deepest = base.mixed(with: .black, 0.72)
        return (Color(uiColor: light), Color(uiColor: deep), Color(uiColor: deepest))
    }
}

extension UIFont {
    func withDesign(_ design: UIFontDescriptor.SystemDesign) -> UIFont {
        guard let d = fontDescriptor.withDesign(design) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }

    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let d = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(traits)) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }

    /// For variable fonts: sets the weight axis directly.
    func withVariation(weight: UIFont.Weight) -> UIFont {
        let css: CGFloat
        switch weight {
        case .ultraLight: css = 200
        case .thin: css = 250
        case .light: css = 300
        case .medium: css = 500
        case .semibold: css = 600
        case .bold: css = 700
        case .heavy: css = 800
        case .black: css = 900
        default: css = 400
        }
        let key = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let wght = 0x7767_6874 // 'wght'
        let d = fontDescriptor.addingAttributes([key: [wght: css]])
        return UIFont(descriptor: d, size: pointSize)
    }
}

// MARK: - Page themes

struct ReaderTheme: Identifiable, Equatable {
    let id: String
    let name: String
    let paper: UIColor
    let ink: UIColor
    let muted: UIColor
    let isDark: Bool

    static let all: [ReaderTheme] = [
        ReaderTheme(id: "paper", name: "Paper", paper: UIColor(rgb: "#f2f3ee"), ink: UIColor(rgb: "#1c2420"), muted: UIColor(rgb: "#6d756f"), isDark: false),
        ReaderTheme(id: "cream", name: "Cream", paper: UIColor(rgb: "#f4ecdb"), ink: UIColor(rgb: "#33271b"), muted: UIColor(rgb: "#85735e"), isDark: false),
        ReaderTheme(id: "stone", name: "Stone", paper: UIColor(rgb: "#d9dad4"), ink: UIColor(rgb: "#1f2421"), muted: UIColor(rgb: "#5f6661"), isDark: false),
        ReaderTheme(id: "dusk", name: "Dusk", paper: UIColor(rgb: "#25292a"), ink: UIColor(rgb: "#d9d6cc"), muted: UIColor(rgb: "#8e918a"), isDark: true),
        ReaderTheme(id: "night", name: "Night", paper: UIColor(rgb: "#0b0d0c"), ink: UIColor(rgb: "#b9bbb3"), muted: UIColor(rgb: "#6c706a"), isDark: true)
    ]

    static func named(_ id: String) -> ReaderTheme { all.first { $0.id == id } ?? all[0] }

    /// The book's cloth color, adjusted so it reads well on this paper.
    func accent(for clothHex: String) -> UIColor {
        let cloth = UIColor(rgb: clothHex)
        if isDark {
            return cloth.luminance < 0.35 ? cloth.mixed(with: UIColor(rgb: "#e9c983"), 0.62) : cloth
        }
        return cloth.luminance > 0.3 ? cloth.mixed(with: .black, 0.4) : cloth
    }

    var brass: UIColor { isDark ? UIColor(rgb: "#b8975a") : UIColor(rgb: "#b8914a") }
}

// MARK: - Reading settings

struct ReaderFont: Identifiable, Equatable {
    let id: String
    let name: String

    static let all: [ReaderFont] = [
        ReaderFont(id: "literata", name: "Literata"),
        ReaderFont(id: "newyork", name: "New York"),
        ReaderFont(id: "iowan", name: "Iowan"),
        ReaderFont(id: "georgia", name: "Georgia"),
        ReaderFont(id: "palatino", name: "Palatino"),
        ReaderFont(id: "baskerville", name: "Baskerville"),
        ReaderFont(id: "sf", name: "San Francisco")
    ]

    static func named(_ id: String) -> ReaderFont { all.first { $0.id == id } ?? all[0] }

    func font(size: CGFloat, italic: Bool = false, bold: Bool = false) -> UIFont {
        var base: UIFont
        switch id {
        case "literata":
            if let f = UIFont(name: italic ? "Literata-Italic" : "Literata-Regular", size: size) {
                let key = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
                let wght = 0x7767_6874, opsz = 0x6f70_737a
                let axes: [Int: CGFloat] = [wght: bold ? 640 : 400, opsz: min(72, max(7, size))]
                let d = f.fontDescriptor.addingAttributes([key: axes])
                return UIFont(descriptor: d, size: size)
            }
            base = UIFont.systemFont(ofSize: size).withDesign(.serif)
        case "newyork": base = UIFont.systemFont(ofSize: size).withDesign(.serif)
        case "iowan": base = UIFont(name: "IowanOldStyle-Roman", size: size) ?? .systemFont(ofSize: size)
        case "georgia": base = UIFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
        case "palatino": base = UIFont(name: "Palatino-Roman", size: size) ?? .systemFont(ofSize: size)
        case "baskerville": base = UIFont(name: "Baskerville", size: size) ?? .systemFont(ofSize: size)
        default: base = UIFont.systemFont(ofSize: size)
        }
        var traits: UIFontDescriptor.SymbolicTraits = []
        if italic { traits.insert(.traitItalic) }
        if bold { traits.insert(.traitBold) }
        return traits.isEmpty ? base : base.withTraits(traits)
    }
}

struct ReaderStyle: Codable, Equatable {
    var themeID = "paper"
    var fontID = "literata"
    var size: Double = 17
    var spacing: Double = 1.5
    var margin: Double = 1
    var justify = true

    var theme: ReaderTheme { ReaderTheme.named(themeID) }
    var font: ReaderFont { ReaderFont.named(fontID) }

    /// Changes when the page layout would change (theme alone doesn't change pages).
    var layoutKey: String { "\(fontID)|\(size)|\(spacing)|\(margin)|\(justify)" }

    static func load() -> ReaderStyle {
        guard let data = UserDefaults.standard.data(forKey: "nativeReaderStyle"),
              let s = try? JSONDecoder().decode(ReaderStyle.self, from: data) else { return ReaderStyle() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "nativeReaderStyle") }
    }
}

// MARK: - Reading time

/// Counts minutes read today and the daily streak (the widgets and Siri read these).
enum ReadingClock {
    static func stats() -> (today: Int, goal: Int, streak: Int) {
        let d = UserDefaults.standard
        let today = d.string(forKey: "statsDay") == Reminders.dayKey(Date()) ? d.integer(forKey: "todayMin") : 0
        let goal = d.integer(forKey: "goal") > 0 ? d.integer(forKey: "goal") : 15
        return (today, goal, d.integer(forKey: "streak"))
    }

    /// Adds reading time. Sessions longer than 3 minutes without a page turn don't count past that.
    static func add(seconds: TimeInterval) {
        guard seconds > 5 else { return }
        let d = UserDefaults.standard
        let todayKey = Reminders.dayKey(Date())
        var carry = d.double(forKey: "nativeSecondsCarry")
        if d.string(forKey: "statsDay") != todayKey {
            let yesterday = Reminders.dayKey(Date().addingTimeInterval(-86_400))
            let streak = d.string(forKey: "statsDay") == yesterday ? d.integer(forKey: "streak") + 1 : 1
            d.set(streak, forKey: "streak")
            d.set(todayKey, forKey: "statsDay")
            d.set(0, forKey: "todayMin")
            carry = 0
        }
        carry += seconds
        let whole = Int(carry / 60)
        carry -= Double(whole * 60)
        d.set(d.integer(forKey: "todayMin") + whole, forKey: "todayMin")
        d.set(carry, forKey: "nativeSecondsCarry")
    }
}
