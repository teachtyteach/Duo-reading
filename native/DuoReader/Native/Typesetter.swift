import UIKit

extension NSAttributedString.Key {
    static let duoHighlight = NSAttributedString.Key("duoHighlight")
}

/// The size of one page and where the text sits on it.
struct PageGeometry: Equatable {
    var page: CGSize
    var top: CGFloat
    var bottom: CGFloat
    var outer: CGFloat
    var inner: CGFloat

    var textSize: CGSize {
        CGSize(width: max(100, page.width - outer - inner), height: max(100, page.height - top - bottom))
    }

    /// Text frame on a page. Left pages have the gutter on the right.
    func textFrame(leftPage: Bool) -> CGRect {
        CGRect(x: leftPage ? outer : inner, y: top, width: textSize.width, height: textSize.height)
    }

    static func make(container: CGSize, spread: Bool, margin: Double, safeTop: CGFloat) -> PageGeometry {
        let page = CGSize(width: spread ? (container.width / 2).rounded(.down) : container.width, height: container.height)
        let m = CGFloat(margin)
        let outer = (page.width * 0.088 * m).rounded()
        let inner = (page.width * 0.072 * m).rounded()
        let top = max(58, safeTop + 30)
        let bottom: CGFloat = 54
        return PageGeometry(page: page, top: top, bottom: bottom, outer: outer, inner: inner)
    }
}

/// Turns a chapter into styled text for the page.
struct Typesetter {
    let style: ReaderStyle
    let accent: UIColor
    let textHeight: CGFloat

    private var theme: ReaderTheme { style.theme }
    private var size: CGFloat { CGFloat(style.size) }
    private var lineHeight: CGFloat { (size * CGFloat(style.spacing)).rounded() }

    func build(_ chapter: ChapterContent, highlights: [Highlight] = []) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body = style.font.font(size: size)

        // Chapter opener: space at the top, a big numeral, the title in italics, a short brass rule.
        let showTitle = !chapter.title.isEmpty && !Roman.isNumeralLike(chapter.title)
        let hasOpener = !chapter.numeral.isEmpty || showTitle
        if hasOpener {
            let gap = (textHeight * (chapter.blocks.isEmpty ? 0.34 : 0.11)).rounded()
            out.append(spacer(height: gap))
            if !chapter.numeral.isEmpty {
                let numeralFont = DR.uiDisplay(size * 4.4)
                let p = paragraph(lineHeight: (numeralFont.lineHeight * 0.98).rounded(), indent: 0)
                p.alignment = .natural
                out.append(NSAttributedString(string: chapter.numeral + "\n", attributes: [
                    .font: numeralFont, .foregroundColor: accent, .paragraphStyle: p, .kern: size * 0.02
                ]))
            }
            if showTitle {
                let titleFont = DR.uiDisplay(size * 1.62, italic: true)
                let p = paragraph(lineHeight: (titleFont.pointSize * 1.12).rounded(), indent: 0)
                p.alignment = .natural
                p.hyphenationFactor = 0
                p.paragraphSpacingBefore = chapter.numeral.isEmpty ? 0 : size * 0.15
                out.append(NSAttributedString(string: chapter.title + "\n", attributes: [
                    .font: titleFont, .foregroundColor: theme.ink, .paragraphStyle: p
                ]))
            }
            let ruleStyle = paragraph(lineHeight: lineHeight, indent: 0)
            ruleStyle.alignment = .natural
            ruleStyle.paragraphSpacingBefore = (size * 0.55).rounded()
            ruleStyle.paragraphSpacing = (lineHeight * 0.75).rounded()
            let rule = NSMutableAttributedString(attributedString: NSAttributedString(attachment: ruleAttachment()))
            rule.append(NSAttributedString(string: chapter.blocks.isEmpty ? "" : "\n"))
            rule.addAttributes([.paragraphStyle: ruleStyle, .font: body], range: NSRange(location: 0, length: rule.length))
            out.append(rule)
        }

        var previous: Block.Kind? = hasOpener ? .heading : nil
        var isFirstParagraph = true
        for (i, block) in chapter.blocks.enumerated() {
            let last = i == chapter.blocks.count - 1
            let end = last ? "" : "\n"
            switch block.kind {
            case .paragraph:
                let indentFirst = !(previous == nil || previous == .heading || previous == .rule || previous == .quote)
                let p = paragraph(lineHeight: lineHeight, indent: indentFirst ? size * 1.35 : 0)
                let text = runs(block.runs, size: size, color: theme.ink, paragraph: p)
                if isFirstParagraph && hasOpener {
                    raiseInitial(text, paragraph: p)
                }
                text.append(NSAttributedString(string: end, attributes: [.font: body, .paragraphStyle: p]))
                out.append(text)
                isFirstParagraph = false
            case .quote:
                let p = paragraph(lineHeight: lineHeight, indent: 0)
                p.headIndent = size * 1.6
                p.firstLineHeadIndent = size * 1.6
                p.tailIndent = -size * 1.2
                p.alignment = .natural
                if previous != .quote { p.paragraphSpacingBefore = (lineHeight * 0.5).rounded() }
                let nextIsQuote = !last && chapter.blocks[i + 1].kind == .quote
                p.paragraphSpacing = nextIsQuote ? 0 : (lineHeight * 0.5).rounded()
                let text = runs(block.runs, size: size * 0.95, color: theme.ink, paragraph: p)
                text.append(NSAttributedString(string: end, attributes: [.font: body, .paragraphStyle: p]))
                out.append(text)
            case .heading:
                let hSize = size * (block.level <= 2 ? 1.3 : 1.12)
                let p = paragraph(lineHeight: (hSize * 1.25).rounded(), indent: 0)
                p.alignment = .center
                p.hyphenationFactor = 0
                p.paragraphSpacingBefore = previous == nil ? 0 : lineHeight
                p.paragraphSpacing = (lineHeight * 0.6).rounded()
                let font = DR.uiDisplay(hSize, italic: true)
                let text = NSMutableAttributedString(string: block.plainText + end, attributes: [
                    .font: font, .foregroundColor: theme.ink, .paragraphStyle: p
                ])
                out.append(text)
            case .rule:
                let p = paragraph(lineHeight: lineHeight, indent: 0)
                p.alignment = .center
                p.paragraphSpacingBefore = (lineHeight * 0.5).rounded()
                p.paragraphSpacing = (lineHeight * 0.5).rounded()
                out.append(NSAttributedString(string: "⁂" + end, attributes: [
                    .font: body, .foregroundColor: theme.muted, .paragraphStyle: p
                ]))
            }
            previous = block.kind
        }

        applyHighlights(highlights, to: out)
        return out
    }

    func applyHighlights(_ highlights: [Highlight], to text: NSMutableAttributedString) {
        for h in highlights {
            let range = NSIntersectionRange(h.range, NSRange(location: 0, length: text.length))
            guard range.length > 0 else { continue }
            text.addAttribute(.backgroundColor, value: Self.highlightColor(h.color, dark: theme.isDark), range: range)
            text.addAttribute(.duoHighlight, value: h.id.uuidString, range: range)
        }
    }

    static func highlightColor(_ c: HighlightColor, dark: Bool) -> UIColor {
        UIColor(rgb: c.hex).withAlphaComponent(dark ? 0.34 : 0.42)
    }

    // MARK: - Pieces

    private func paragraph(lineHeight: CGFloat, indent: CGFloat) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        p.firstLineHeadIndent = indent
        p.alignment = style.justify ? .justified : .natural
        p.hyphenationFactor = style.justify ? 0.92 : 0.5
        p.lineBreakStrategy = [.pushOut]
        return p
    }

    private func runs(_ runs: [Run], size: CGFloat, color: UIColor, paragraph: NSParagraphStyle) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for r in runs {
            out.append(NSAttributedString(string: r.text, attributes: [
                .font: style.font.font(size: size, italic: r.italic, bold: r.bold),
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]))
        }
        return out
    }

    /// A tall first letter in the book's color, like a printed chapter.
    private func raiseInitial(_ text: NSMutableAttributedString, paragraph: NSMutableParagraphStyle) {
        let s = text.string as NSString
        guard s.length > 1 else { return }
        var length = 1
        let first = s.substring(to: 1)
        if "“\"‘'(".contains(first), s.length > 2 { length = 2 }
        let initialFont = DR.uiDisplay(size * 2.5)
        // Let this paragraph's first line grow to fit the big letter.
        let p = paragraph.mutableCopy() as! NSMutableParagraphStyle
        p.maximumLineHeight = 0
        text.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: text.length))
        text.addAttributes([.font: initialFont, .foregroundColor: accent], range: NSRange(location: 0, length: length))
    }

    private func spacer(height: CGFloat) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = height
        p.maximumLineHeight = height
        return NSAttributedString(string: "\u{200B}\n", attributes: [
            .font: UIFont.systemFont(ofSize: 2), .paragraphStyle: p
        ])
    }

    private func ruleAttachment() -> NSTextAttachment {
        let w = (size * 2.4).rounded(), h: CGFloat = 1.5
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { ctx in
            theme.brass.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        let a = NSTextAttachment()
        a.image = image
        a.bounds = CGRect(x: 0, y: size * 0.3, width: w, height: h)
        return a
    }
}

/// One chapter laid out into pages, with real text views for selecting.
final class ChapterLayout {
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    private(set) var containers: [NSTextContainer] = []
    private(set) var pageStarts: [Int] = []
    /// Pages including a blank one at the end, so chapters start on a left page in a spread.
    let pageCount: Int

    var realPageCount: Int { containers.count }

    init(text: NSAttributedString, size: CGSize, padToEven: Bool) {
        storage = NSTextStorage(attributedString: text)
        storage.addLayoutManager(manager)
        manager.allowsNonContiguousLayout = false
        var guardCount = 0
        while guardCount < 4000 {
            guardCount += 1
            let c = NSTextContainer(size: size)
            c.lineFragmentPadding = 0
            manager.addTextContainer(c)
            let glyphs = manager.glyphRange(for: c)
            if glyphs.length == 0 {
                if !containers.isEmpty { manager.removeTextContainer(at: manager.textContainers.count - 1); break }
                containers.append(c)
                pageStarts.append(0)
                break
            }
            containers.append(c)
            pageStarts.append(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location)
            if NSMaxRange(glyphs) >= manager.numberOfGlyphs { break }
        }
        let n = max(1, containers.count)
        pageCount = padToEven && n % 2 == 1 ? n + 1 : n
    }

    /// The page that holds this character.
    func page(containing offset: Int) -> Int {
        var lo = 0, hi = pageStarts.count - 1, best = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if pageStarts[mid] <= offset { best = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return best
    }

    func start(of page: Int) -> Int {
        pageStarts.isEmpty ? 0 : pageStarts[min(page, pageStarts.count - 1)]
    }

    func end(of page: Int) -> Int {
        page + 1 < pageStarts.count ? pageStarts[page + 1] : storage.length
    }

    /// Counts pages without keeping anything (used in the background).
    static func countPages(text: NSAttributedString, size: CGSize, padToEven: Bool) -> Int {
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        var n = 0
        while n < 4000 {
            let c = NSTextContainer(size: size)
            c.lineFragmentPadding = 0
            manager.addTextContainer(c)
            let glyphs = manager.glyphRange(for: c)
            if glyphs.length == 0 { break }
            n += 1
            if NSMaxRange(glyphs) >= manager.numberOfGlyphs { break }
        }
        n = max(1, n)
        return padToEven && n % 2 == 1 ? n + 1 : n
    }
}
