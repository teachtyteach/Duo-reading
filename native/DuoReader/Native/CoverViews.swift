import SwiftUI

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

/// A cloth hardcover drawn for books without cover art.
struct GeneratedCover: View {
    let book: BookRecord
    var footer: String? = nil

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let s = w / 268
            let parts = Self.titleParts(book.title)
            ZStack {
                LinearGradient(colors: [Color(uiColor: UIColor(rgb: book.clothHex).mixed(with: .white, 0.08)),
                                        Color(rgb: book.clothHex),
                                        Color(uiColor: UIColor(rgb: book.clothHex).mixed(with: .black, 0.3))],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                GrainOverlay(opacity: 0.2)
                Rectangle().strokeBorder(DR.brass, lineWidth: max(0.6, 1.4 * s)).padding(13 * s)
                Rectangle().strokeBorder(DR.brass.opacity(0.55), lineWidth: max(0.4, 0.7 * s)).padding(19 * s)

                VStack(spacing: 0) {
                    if !book.author.isEmpty {
                        Text(book.author.uppercased())
                            .font(DR.sans(max(5, 8.5 * s), weight: .medium))
                            .tracking(2.6 * s)
                            .foregroundStyle(DR.gold)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                    }
                    Spacer(minLength: 6 * s)
                    Emblem(seed: book.id)
                        .foregroundStyle(DR.gold)
                        .frame(width: 34 * s, height: 50 * s)
                    Spacer(minLength: 6 * s)
                    VStack(spacing: 4 * s) {
                        if let lead = parts.lead {
                            Text(lead)
                                .font(DR.display(19 * s, italic: true))
                                .lineLimit(2)
                        }
                        Text(parts.main)
                            .font(DR.display((parts.main.count > 26 ? 30 : 40) * s))
                            .lineSpacing(-4 * s)
                            .lineLimit(4)
                    }
                    .foregroundStyle(DR.cream)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.45)
                    Spacer(minLength: 8 * s)
                    if let footer {
                        Rectangle().fill(DR.brass).frame(width: 28 * s, height: max(0.5, 1 * s))
                        Text(footer)
                            .font(DR.display(12.5 * s, italic: true))
                            .foregroundStyle(DR.gold)
                            .padding(.top, 9 * s)
                    }
                }
                .padding(.horizontal, 30 * s)
                .padding(.top, 38 * s)
                .padding(.bottom, (footer == nil ? 44 : 34) * s)
            }
        }
    }

    /// "The Adventures of Sherlock Holmes" → small "The Adventures of" over big "Sherlock Holmes".
    static func titleParts(_ title: String) -> (lead: String?, main: String) {
        if let r = title.range(of: " of ", options: .caseInsensitive) {
            let lead = String(title[..<r.upperBound]).trimmingCharacters(in: .whitespaces)
            let main = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if lead.split(separator: " ").count <= 4, main.split(separator: " ").count <= 3, !main.isEmpty {
                return (lead, main)
            }
        }
        return (nil, title)
    }
}

/// A small brass mark in the middle of a cloth cover.
struct Emblem: View {
    let seed: String

    var body: some View {
        let kind = seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % 4
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let line = max(1, w * 0.07)
            switch seed.contains("holmes") ? 0 : kind {
            case 0: // magnifier
                let r = w * 0.42
                ctx.stroke(Path(ellipseIn: CGRect(x: w / 2 - r, y: 0, width: r * 2, height: r * 2)), with: .foreground, lineWidth: line)
                var handle = Path()
                handle.move(to: CGPoint(x: w / 2, y: r * 2))
                handle.addLine(to: CGPoint(x: w / 2, y: h))
                ctx.stroke(handle, with: .foreground, style: StrokeStyle(lineWidth: line * 1.9, lineCap: .round))
            case 1: // diamond
                var p = Path()
                p.move(to: CGPoint(x: w / 2, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.9, y: h / 2))
                p.addLine(to: CGPoint(x: w / 2, y: h * 0.82))
                p.addLine(to: CGPoint(x: w * 0.1, y: h / 2))
                p.closeSubpath()
                ctx.stroke(p, with: .foreground, lineWidth: line)
                ctx.fill(Path(ellipseIn: CGRect(x: w / 2 - line * 1.4, y: h / 2 - line * 1.4, width: line * 2.8, height: line * 2.8)), with: .foreground)
            case 2: // star
                var p = Path()
                let c = CGPoint(x: w / 2, y: h / 2), R = w * 0.46, r = w * 0.12
                for i in 0..<8 {
                    let a = Double(i) * .pi / 4 - .pi / 2
                    let rr = i % 2 == 0 ? R : r
                    let pt = CGPoint(x: c.x + CGFloat(cos(a)) * rr, y: c.y + CGFloat(sin(a)) * rr)
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                p.closeSubpath()
                ctx.fill(p, with: .foreground)
            default: // rings
                let r = w * 0.4
                ctx.stroke(Path(ellipseIn: CGRect(x: w / 2 - r, y: h / 2 - r, width: r * 2, height: r * 2)), with: .foreground, lineWidth: line)
                let r2 = r * 0.55
                ctx.stroke(Path(ellipseIn: CGRect(x: w / 2 - r2, y: h / 2 - r2, width: r2 * 2, height: r2 * 2)), with: .foreground, lineWidth: line * 0.6)
            }
        }
    }
}

/// The front of a book: its art, or a drawn cloth cover.
struct BookCover: View {
    let book: BookRecord
    var footer: String? = nil
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        if let image = store.coverImage(for: book) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            GeneratedCover(book: book, footer: footer)
        }
    }
}

/// A hardcover sitting on the table: page edges, spine crease, shine and shadow.
struct Book3D: View {
    let book: BookRecord
    let height: CGFloat

    var body: some View {
        let w = (height * 0.667).rounded()
        let edge = max(3, (height * 0.022).rounded())
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                BookCover(book: book)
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
            let gap: CGFloat = weights.count > 40 ? 0 : 3
            let usable = geo.size.width - gap * CGFloat(max(0, weights.count - 1))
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

    private func segments() -> [(width: Double, filled: Double)] {
        let list = weights.isEmpty ? [1] : weights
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
