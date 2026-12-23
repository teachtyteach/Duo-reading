import SwiftUI
import CoreMotion

// MARK: - Glass

/// Liquid Glass where the system has it, frosted material before that.
struct GlassBackground<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(tint.map { shape.fill($0.opacity(0.35)) })
                .overlay(shape.stroke(Color.white.opacity(0.22), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        }
    }
}

extension View {
    func glass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        modifier(GlassBackground(shape: shape, tint: tint))
    }
}

// MARK: - Cloth grain

enum Grain {
    /// A small tile of noise, made once.
    static let image: UIImage = {
        let size = 160
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        var rng = SystemRandomNumberGenerator()
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { ctx in
            for _ in 0..<(size * size / 2) {
                let x = Int.random(in: 0..<size, using: &rng), y = Int.random(in: 0..<size, using: &rng)
                let v = CGFloat.random(in: 0...1, using: &rng)
                UIColor(white: v, alpha: 0.55).setFill()
                ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
    }()
}

struct GrainOverlay: View {
    var opacity: Double = 0.14

    var body: some View {
        Image(uiImage: Grain.image)
            .resizable(resizingMode: .tile)
            .opacity(opacity)
            .blendMode(.overlay)
            .allowsHitTesting(false)
    }
}

// MARK: - Covers

/// A clothbound cover for books without art: an all-over foil pattern of the book's own
/// motif, with the title stamped on a plain band.
struct GeneratedCover: View {
    let book: BookRecord
    var footer: String? = nil
    var foil: AnyShapeStyle? = nil
    /// Keeps the title clear of anything covering the left edge (like a case).
    var contentInset: CGFloat = 0

    var body: some View {
        let gold = foil ?? AnyShapeStyle(DR.gold)
        let brass = foil ?? AnyShapeStyle(DR.brass)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let s = w / 268
            let cloth = UIColor(rgb: book.clothHex)
            ZStack {
                LinearGradient(colors: [Color(uiColor: cloth.mixed(with: .white, 0.07)),
                                        Color(uiColor: cloth),
                                        Color(uiColor: cloth.mixed(with: .black, 0.28))],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                MotifPattern(symbol: book.motif, cell: max(14, 34 * s))
                    .foregroundStyle(gold)
                    .opacity(0.30)
                GrainOverlay(opacity: 0.22)

                VStack(spacing: 0) {
                    Spacer(minLength: 0).frame(height: h * 0.2)
                    // The stamped band.
                    VStack(spacing: 9 * s) {
                        if !book.author.isEmpty {
                            Text(book.author.uppercased())
                                .font(DR.sans(max(5, 8 * s), weight: .medium))
                                .tracking(2.2 * s)
                                .foregroundStyle(gold)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                        }
                        Text(book.title)
                            .font(DR.display((book.title.count > 22 ? 30 : 36) * s))
                            .foregroundStyle(DR.cream)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .minimumScaleFactor(0.5)
                    }
                    .padding(.horizontal, 16 * s)
                    .padding(.vertical, 16 * s)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: cloth.mixed(with: .black, 0.12)))
                    .overlay(alignment: .top) { Rectangle().fill(brass).frame(height: max(0.5, 1.2 * s)) }
                    .overlay(alignment: .bottom) { Rectangle().fill(brass).frame(height: max(0.5, 1.2 * s)) }
                    .padding(.horizontal, 14 * s)
                    .padding(.leading, contentInset)
                    Spacer(minLength: 0)
                    if let footer {
                        Text(footer)
                            .font(DR.display(12 * s, italic: true))
                            .foregroundStyle(gold)
                            .padding(.horizontal, 12 * s)
                            .padding(.vertical, 6 * s)
                            .background(Color(uiColor: cloth.mixed(with: .black, 0.12)))
                            .overlay(Rectangle().stroke(DR.brass.opacity(0.7), lineWidth: max(0.5, 0.8 * s)))
                            .padding(.bottom, 22 * s)
                    }
                }
            }
            .frame(width: w, height: h)
        }
    }
}

/// The book's motif repeated across the cloth, rows offset like printed wallpaper.
struct MotifPattern: View {
    let symbol: String
    let cell: CGFloat

    var body: some View {
        Canvas { ctx, size in
            var image = ctx.resolve(Image(systemName: symbol))
            image.shading = .foreground
            let glyph = cell * 0.42
            var row = 0
            var y = cell * 0.25
            while y < size.height + cell {
                var x = row % 2 == 0 ? cell * 0.25 : cell * 0.75
                while x < size.width + cell {
                    ctx.draw(image, in: CGRect(x: x - glyph / 2, y: y - glyph / 2, width: glyph, height: glyph))
                    x += cell
                }
                y += cell * 0.62
                row += 1
            }
        }
        .allowsHitTesting(false)
    }
}

extension BookRecord {
    /// A symbol that fits the book, for its clothbound cover.
    var motif: String {
        let builtins: [String: String] = [
            "classlib:callwild": "pawprint.fill", "classlib:alice": "hare.fill", "classlib:timemachine": "hourglass",
            "classlib:oz": "tornado", "classlib:garden": "leaf.fill", "classlib:holmes": "magnifyingglass",
            "storylib:gift": "gift.fill", "storylib:lastleaf": "leaf.fill", "storylib:reform": "key.fill",
            "storylib:anthem": "music.note", "storylib:auto": "car.fill", "storylib:hearts": "heart.fill",
            "storylib:paw": "hand.raised.fill", "storylib:window": "sparkles", "storylib:storyteller": "book.closed.fill",
            "storylib:camel": "sun.max.fill", "storylib:armadillos": "tortoise.fill", "storylib:cat": "cat.fill"
        ]
        if let m = builtins[id] { return m }
        let t = title.lowercased()
        let words: [(String, String)] = [
            ("dog", "pawprint.fill"), ("wolf", "pawprint.fill"), ("cat", "cat.fill"), ("bird", "bird.fill"),
            ("sea", "water.waves"), ("ocean", "water.waves"), ("whale", "water.waves"), ("river", "water.waves"),
            ("night", "moon.stars.fill"), ("moon", "moon.stars.fill"), ("dark", "moon.stars.fill"), ("ghost", "moon.stars.fill"),
            ("dead", "moon.stars.fill"), ("star", "star.fill"), ("sun", "sun.max.fill"), ("fire", "flame.fill"),
            ("burn", "flame.fill"), ("king", "crown.fill"), ("queen", "crown.fill"), ("prince", "crown.fill"),
            ("love", "heart.fill"), ("heart", "heart.fill"), ("war", "shield.fill"), ("key", "key.fill"),
            ("time", "hourglass"), ("garden", "leaf.fill"), ("rose", "leaf.fill"), ("tree", "leaf.fill"),
            ("murder", "magnifyingglass"), ("mystery", "magnifyingglass"), ("detective", "magnifyingglass")
        ]
        for (word, symbol) in words where t.split(whereSeparator: { !$0.isLetter }).contains(Substring(word)) {
            return symbol
        }
        let fallback = ["sparkle", "star.fill", "seal.fill", "diamond.fill", "leaf.fill", "moon.stars.fill"]
        let n = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return fallback[n % fallback.count]
    }
}

/// The front of a book: its art, or a drawn cloth cover. With `shimmer`, the gold catches
/// the light as you tilt the phone.
struct BookCover: View {
    let book: BookRecord
    var footer: String? = nil
    var shimmer = false
    /// How tall it's shown, to load the art at the right size.
    var height: CGFloat = 400
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        if let image = store.coverImage(for: book, size: height < 170 ? .small : .large) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .overlay { if shimmer { Sheen() } }
        } else if shimmer {
            ShimmerCover(book: book, footer: footer)
        } else {
            StillCover(book: book)
        }
    }
}

/// A drawn cover that isn't moving, kept as a finished picture. Drawing every tiny pattern again
/// for each frame is what made the shelf heavy to scroll.
struct StillCover: View {
    let book: BookRecord
    @Environment(\.displayScale) private var displayScale
    @State private var made = ""

    var body: some View {
        GeometryReader { geo in
            let key = "\(book.id)|\(book.title)|\(book.clothHex)|\(Int(geo.size.width))x\(Int(geo.size.height))"
            ZStack {
                if let picture = CoverPress.picture(key) {
                    Image(uiImage: picture).resizable()
                } else {
                    GeneratedCover(book: book)
                }
            }
            .id(made == key)
            .task(id: key) {
                guard CoverPress.picture(key) == nil, geo.size.width > 4, geo.size.height > 4 else { return }
                CoverPress.make(book, size: geo.size, scale: displayScale, key: key)
                made = key
            }
        }
    }
}

@MainActor
enum CoverPress {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 60 * 1024 * 1024
        return c
    }()

    static func picture(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }

    static func make(_ book: BookRecord, size: CGSize, scale: CGFloat, key: String) {
        let renderer = ImageRenderer(content: GeneratedCover(book: book).frame(width: size.width, height: size.height))
        renderer.scale = scale
        renderer.isOpaque = true
        guard let image = renderer.uiImage else { return }
        cache.setObject(image, forKey: key as NSString, cost: Int(size.width * size.height * scale * scale) * 4)
    }
}

/// Follows how the phone is tilted, for light on foil and glossy covers.
@MainActor
final class Tilt: ObservableObject {
    static let shared = Tilt()
    @Published private(set) var x: Double = 0
    @Published private(set) var y: Double = 0
    private let motion = CMMotionManager()
    private var users = 0

    func start() {
        users += 1
        guard users == 1, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                let x = max(-1, min(1, data.attitude.roll / 0.5))
                let y = max(-1, min(1, (data.attitude.pitch - 0.7) / 0.5))
                // Held still, nothing needs redrawing.
                if abs(x - self.x) > 0.012 { self.x = x }
                if abs(y - self.y) > 0.012 { self.y = y }
            }
        }
    }

    func stop() {
        users = max(0, users - 1)
        if users == 0 { motion.stopDeviceMotionUpdates() }
    }

    /// Gold with a bright band that slides as the phone tilts.
    func foil() -> AnyShapeStyle {
        let shift = x * 0.55, lift = y * 0.25
        return AnyShapeStyle(LinearGradient(stops: [
            .init(color: Color(rgb: "#9c7a3c"), location: 0),
            .init(color: Color(rgb: "#e9c983"), location: 0.32),
            .init(color: Color(rgb: "#fff3d0"), location: 0.5),
            .init(color: Color(rgb: "#e9c983"), location: 0.68),
            .init(color: Color(rgb: "#9c7a3c"), location: 1)
        ], startPoint: UnitPoint(x: -0.7 + shift, y: -0.2 + lift), endPoint: UnitPoint(x: 1.7 + shift, y: 1.2 + lift)))
    }
}

struct ShimmerCover: View {
    let book: BookRecord
    var footer: String? = nil
    var contentInset: CGFloat = 0
    @ObservedObject private var tilt = Tilt.shared

    var body: some View {
        GeneratedCover(book: book, footer: footer, foil: tilt.foil(), contentInset: contentInset)
            .overlay { Sheen(strength: 0.5) }
            .onAppear { tilt.start() }
            .onDisappear { tilt.stop() }
    }
}

/// A soft glossy band that moves with the tilt of the phone.
struct Sheen: View {
    var strength: Double = 1
    @ObservedObject private var tilt = Tilt.shared

    var body: some View {
        LinearGradient(stops: [
            .init(color: .white.opacity(0), location: 0),
            .init(color: .white.opacity(0.16 * strength), location: 0.5),
            .init(color: .white.opacity(0), location: 1)
        ], startPoint: UnitPoint(x: -0.4 + tilt.x * 0.6, y: 0), endPoint: UnitPoint(x: 0.6 + tilt.x * 0.6, y: 1))
        .blendMode(.softLight)
        .allowsHitTesting(false)
        .onAppear { tilt.start() }
        .onDisappear { tilt.stop() }
    }
}

/// A hardcover sitting on the table: page edges, spine crease, shine and shadow.
struct Book3D: View {
    let book: BookRecord
    let height: CGFloat
    var shimmer = false
    @EnvironmentObject private var store: LibraryStore

    /// Real cover art keeps its own shape, so nothing gets cropped. Drawn covers are 2:3.
    private var aspect: CGFloat {
        guard let size = store.coverImage(for: book, size: .small)?.size, size.height > 0 else { return 0.667 }
        return min(0.8, max(0.55, size.width / size.height))
    }

    var body: some View {
        let w = (height * aspect).rounded()
        let edge = max(3, (height * 0.022).rounded())
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                BookCover(book: book, shimmer: shimmer, height: height)
                    .frame(width: w, height: height)
                    .clipped()
                // Spine crease.
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.42), location: 0),
                    .init(color: .white.opacity(0.13), location: 0.35),
                    .init(color: .black.opacity(0.18), location: 0.6),
                    .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing)
                .frame(width: max(6, w * 0.075))
                // Shine.
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.13), location: 0),
                    .init(color: .clear, location: 0.38),
                    .init(color: .clear, location: 0.7),
                    .init(color: .black.opacity(0.22), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .frame(width: w, height: height)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 1.5, bottomLeadingRadius: 1.5,
                                               bottomTrailingRadius: max(2, height * 0.008), topTrailingRadius: max(2, height * 0.008)))
            PageEdge()
                .frame(width: edge, height: height * 0.965)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.5), radius: height * 0.045, x: height * 0.014, y: height * 0.035)
        .background(alignment: .bottom) {
            // Contact shadow on the table.
            Ellipse()
                .fill(.black.opacity(0.55))
                .frame(width: w * 0.95, height: max(4, height * 0.035))
                .blur(radius: height * 0.02)
                .offset(y: height * 0.012)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(book.title)\(book.author.isEmpty ? "" : ", by \(book.author)")")
    }
}

/// The stacked page block seen on the side of a closed book.
struct PageEdge: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(rgb: "#e9e1cc")))
            var y: CGFloat = 0.5
            var i = 0
            while y < size.height {
                let shade = i % 3 == 0 ? 0.16 : 0.07
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)), with: .color(.black.opacity(shade)))
                y += 1.5
                i += 1
            }
            ctx.fill(Path(CGRect(x: size.width - 0.8, y: 0, width: 0.8, height: size.height)), with: .color(.black.opacity(0.25)))
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 1.5, topTrailingRadius: 1.5))
    }
}

// MARK: - Progress by chapter

/// A thin bar cut into chapter-sized pieces, filled up to where you are.
struct ChapterSegments: View {
    let weights: [Int]
    let progress: Double
    var fill: Color = DR.gold
    var track: Color = .white.opacity(0.16)

    var body: some View {
        GeometryReader { geo in
            let count = pieces.count
            let gap: CGFloat = count > 1 ? 3 : 0
            let usable = geo.size.width - gap * CGFloat(max(0, count - 1))
            HStack(spacing: gap) {
                ForEach(Array(segments().enumerated()), id: \.offset) { item in
                    ZStack(alignment: .leading) {
                        Capsule().fill(track)
                        Capsule().fill(fill).frame(width: max(0, usable * CGFloat(item.element.width) * CGFloat(item.element.filled)))
                    }
                    .frame(width: max(1, usable * CGFloat(item.element.width)))
                }
            }
        }
        .frame(height: 3)
    }

    /// Up to 14 chapters show as separate pieces; more than that reads as noise, so it's one bar.
    private var pieces: [Int] {
        if weights.isEmpty { return [1] }
        if weights.count > 14 { return [max(1, weights.reduce(0, +))] }
        return weights
    }

    private func segments() -> [(width: Double, filled: Double)] {
        let list = pieces
        let sum = Double(list.reduce(0, +))
        var start = 0.0
        return list.map { w -> (width: Double, filled: Double) in
            let width = Double(w) / sum
            let filled = min(1, max(0, (progress - start) / max(width, 0.0001)))
            start += width
            return (width, filled)
        }
    }
}
