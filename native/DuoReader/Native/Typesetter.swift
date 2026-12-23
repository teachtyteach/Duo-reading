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
    var lineHeight: CGFloat { (size * CGFloat(style.spacing)).rounded() }

    func build(_ chapter: ChapterContent, highlights: [Highlight] = []) -> TypesetChapter {
        let out = NSMutableAttributedString()
        var dropCap: DropCapSpec?
        let body = style.font.font(size: size)

        // Chapter opener: space at the top, a big numeral, the title in italics, a short brass rule.
        // Front matter (copyright, contents…) is set plainly instead.
        let plain = chapter.isFrontMatter
        let showTitle = !chapter.title.isEmpty && !Roman.isNumeralLike(chapter.title)
        let hasOpener = (!chapter.numeral.isEmpty || showTitle) && !plain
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
                p.usesDefaultHyphenation = false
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

        if plain && showTitle {
            // A small italic heading for front matter.
            let titleFont = DR.uiDisplay(size * 1.3, italic: true)
            let p = paragraph(lineHeight: (titleFont.pointSize * 1.2).rounded(), indent: 0)
            p.alignment = .natural
            p.paragraphSpacingBefore = (textHeight * 0.06).rounded()
            p.paragraphSpacing = lineHeight
            out.append(NSAttributedString(string: chapter.title + (chapter.blocks.isEmpty ? "" : "\n"), attributes: [
                .font: titleFont, .foregroundColor: theme.muted, .paragraphStyle: p
            ]))
        }

        var previous: Block.Kind? = hasOpener || plain ? .heading : nil
        var isFirstParagraph = true
        for (i, block) in chapter.blocks.enumerated() {
            let last = i == chapter.blocks.count - 1
            let end = last ? "" : "\n"
            switch block.kind {
            case .paragraph:
                if plain {
                    // Small, left-aligned, a little space between lines of information.
                    let p = paragraph(lineHeight: (lineHeight * 0.86).rounded(), indent: 0)
                    p.alignment = .natural
                    p.hyphenationFactor = 0
                    p.usesDefaultHyphenation = false
                    p.paragraphSpacing = (lineHeight * 0.35).rounded()
                    let text = runs(block.runs, size: size * 0.82, color: theme.ink, paragraph: p)
                    text.append(NSAttributedString(string: end, attributes: [.font: body, .paragraphStyle: p]))
                    out.append(text)
                    break
                }
                let indentFirst = !(previous == nil || previous == .heading || previous == .rule || previous == .quote)
                let p = paragraph(lineHeight: lineHeight, indent: indentFirst ? size * 1.35 : 0)
                let text = runs(block.runs, size: size, color: theme.ink, paragraph: p)
                // A drop cap only for a real opening paragraph, not a line of front matter.
                if isFirstParagraph && hasOpener && block.plainText.count >= 40 {
                    dropCap = applyDropCap(text, offset: out.length)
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
                p.usesDefaultHyphenation = false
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
        return TypesetChapter(text: out, dropCap: dropCap, lineHeight: lineHeight)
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
        // Hyphenate freely so justified lines stay tight, and don't push words down to avoid a
        // short last line (that's what opened the big gaps between words).
        p.usesDefaultHyphenation = true
        p.hyphenationFactor = style.justify ? 1.0 : 0.5
        p.lineBreakStrategy = []
        return p
    }

    private func runs(_ runs: [Run], size: CGFloat, color: UIColor, paragraph: NSParagraphStyle) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for r in runs {
            out.append(NSAttributedString(string: r.text, attributes: [
                .font: Typesetter.features(style.font.font(size: size, italic: r.italic, bold: r.bold), [(21, 0)]),
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]))
        }
        return out
    }

    /// Hides the first letter (it's drawn separately, three lines tall) and sets the
    /// first few words in small capitals, the way printed chapters begin.
    private func applyDropCap(_ text: NSMutableAttributedString, offset: Int) -> DropCapSpec? {
        let s = text.string as NSString
        guard s.length > 3 else { return nil }
        var hidden = 1
        if "“\"‘'(".contains(s.substring(to: 1)) { hidden = 2 }
        let letter = s.substring(with: NSRange(location: hidden - 1, length: 1))
        guard letter.rangeOfCharacter(from: .letters) != nil else { return nil }
        let invisible = UIFont.systemFont(ofSize: 0.5)
        text.addAttributes([.font: invisible, .foregroundColor: UIColor.clear], range: NSRange(location: 0, length: hidden))

        // Small capitals to the end of the third word (or the first comma or stop).
        var end = hidden
        var words = 0
        while end < s.length {
            let ch = s.character(at: end)
            if ch == 32 { words += 1; if words == 3 { break } }
            if ch == 44 || ch == 46 || ch == 59 || ch == 58 || ch == 0x2014 || ch == 10 { break }
            end += 1
        }
        if end > hidden {
            let range = NSRange(location: hidden, length: end - hidden)
            text.enumerateAttribute(.font, in: range, options: []) { value, r, _ in
                guard let f = value as? UIFont else { return }
                text.addAttributes([.font: Typesetter.features(f, [(37, 1)]), .kern: size * 0.04], range: r)
            }
        }
        return DropCapSpec(location: offset, hiddenLength: hidden, letter: letter, color: accent)
    }

    /// Turns on OpenType features: (type, selector) pairs, e.g. (37, 1) small caps, (21, 0) old-style figures.
    static func features(_ font: UIFont, _ pairs: [(Int, Int)]) -> UIFont {
        let settings = pairs.map { [UIFontDescriptor.FeatureKey.type: $0.0, UIFontDescriptor.FeatureKey.selector: $0.1] }
        let d = font.fontDescriptor.addingAttributes([.featureSettings: settings])
        return UIFont(descriptor: d, size: font.pointSize)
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

/// A chapter's styled text, plus the big first letter to draw.
struct TypesetChapter {
    let text: NSAttributedString
    let dropCap: DropCapSpec?
    let lineHeight: CGFloat
}

struct DropCapSpec {
    let location: Int
    let hiddenLength: Int
    let letter: String
    let color: UIColor
}

/// Where the drop cap lands on the chapter's first page.
struct PlacedDropCap {
    let letter: String
    let font: UIFont
    let color: UIColor
    /// Top-left point for drawing, in the page's text area.
    let origin: CGPoint
}

/// Where a word may be split: never a name, never the last word of a paragraph, and never
/// leaving just a couple of letters behind.
final class HyphenRules: NSObject, NSLayoutManagerDelegate {
    private let text: NSString
    init(text: NSString) { self.text = text }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByHyphenatingBeforeCharacterAt charIndex: Int) -> Bool {
        func isLetter(_ i: Int) -> Bool {
            guard i >= 0, i < text.length, let u = Unicode.Scalar(text.character(at: i)) else { return false }
            return CharacterSet.letters.contains(u)
        }
        var start = charIndex, end = charIndex
        while isLetter(start - 1) { start -= 1 }
        while isLetter(end) { end += 1 }
        guard charIndex - start >= 2, end - charIndex >= 3 else { return false }
        if let first = Unicode.Scalar(text.character(at: start)), CharacterSet.uppercaseLetters.contains(first) { return false }
        // Only punctuation left before the paragraph ends: this is its last word.
        var i = end
        while i < text.length, i < end + 4 {
            let c = text.character(at: i)
            if c == 10 { return false }
            if c == 32 { return true }
            i += 1
        }
        return i < text.length
    }
}

/// One chapter laid out into pages, with real text views for selecting.
/// Pages avoid a paragraph's first line stranded at the bottom or its last line alone at
/// the top, and facing pages end on the same line.
final class ChapterLayout {
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    /// The chapter's characters, kept once (asking the storage each time copies the whole chapter).
    private let characters: NSString
    private let hyphens: HyphenRules
    private(set) var containers: [NSTextContainer] = []
    private(set) var pageStarts: [Int] = []
    private(set) var dropCap: PlacedDropCap?
    /// Pages including a blank one at the end, so chapters start on a left page in a spread.
    private(set) var pageCount = 1

    var realPageCount: Int { containers.count }

    init(chapter: TypesetChapter, size: CGSize, padToEven: Bool) {
        storage = NSTextStorage(attributedString: chapter.text)
        characters = NSString(string: chapter.text.string)
        hyphens = HyphenRules(text: characters)
        manager.delegate = hyphens
        storage.addLayoutManager(manager)
        manager.allowsNonContiguousLayout = false
        let lineHeight = chapter.lineHeight
        var trimmed: [Int: Int] = [:]

        var i = 0
        while i < 3000 {
            if i == containers.count {
                let c = NSTextContainer(size: size)
                c.lineFragmentPadding = 0
                manager.addTextContainer(c)
                containers.append(c)
                if i == 0, let spec = chapter.dropCap { placeDropCap(spec, in: c, lineHeight: lineHeight) }
            }
            let c = containers[i]
            let glyphs = manager.glyphRange(for: c)
            if glyphs.length == 0 {
                if i > 0 { manager.removeTextContainer(at: i); containers.removeLast() } else { pageStarts.append(0) }
                break
            }
            let isLastPage = NSMaxRange(glyphs) >= manager.numberOfGlyphs
            let done = trimmed[i, default: 0]

            if !isLastPage && done < 2 && lineCount(glyphs) > 4 {
                // Facing pages end on the same line: match the left page's trim.
                if padToEven && i % 2 == 1, trimmed[i - 1, default: 0] > done {
                    shorten(c, by: lineHeight); trimmed[i] = done + 1; continue
                }
                if endsWithOrphan(glyphs) || leavesWidow(glyphs, width: size.width) {
                    shorten(c, by: lineHeight); trimmed[i] = done + 1; continue
                }
            }
            pageStarts.append(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location)
            if isLastPage { break }
            i += 1
        }
        if containers.isEmpty {
            let c = NSTextContainer(size: size)
            manager.addTextContainer(c)
            containers.append(c)
            pageStarts = [0]
        }
        if pageStarts.count > containers.count { pageStarts = Array(pageStarts.prefix(containers.count)) }
        let n = max(1, containers.count)
        pageCount = padToEven && n % 2 == 1 ? n + 1 : n
    }

    private func shorten(_ c: NSTextContainer, by amount: CGFloat) {
        c.size = CGSize(width: c.size.width, height: c.size.height - amount)
    }

    private func lineCount(_ glyphs: NSRange) -> Int {
        var n = 0
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in n += 1 }
        return n
    }

    private func lastLine(_ glyphs: NSRange) -> NSRange? {
        var last: NSRange?
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, range, _ in last = range }
        return last.map { manager.characterRange(forGlyphRange: $0, actualGlyphRange: nil) }
    }

    /// The page's last line is a paragraph's first line, and the paragraph goes on.
    private func endsWithOrphan(_ glyphs: NSRange) -> Bool {
        guard let line = lastLine(glyphs) else { return false }
        let text = characters
        let startsParagraph = line.location == 0 || text.character(at: line.location - 1) == 10
        let lastChar = NSMaxRange(line) - 1
        let endsParagraph = lastChar < 0 || lastChar >= text.length || text.character(at: lastChar) == 10
        return startsParagraph && !endsParagraph
    }

    /// The rest of the paragraph after this page would be a single line on the next page.
    private func leavesWidow(_ glyphs: NSRange, width: CGFloat) -> Bool {
        let chars = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let text = characters
        let start = NSMaxRange(chars)
        guard start < text.length, start > 0, text.character(at: start - 1) != 10 else { return false }
        let rest = text.range(of: "\n", options: [], range: NSRange(location: start, length: text.length - start))
        let end = rest.location == NSNotFound ? text.length : rest.location
        guard end > start else { return false }
        let tail = storage.attributedSubstring(from: NSRange(location: start, length: end - start))
        let oneLine = tail.boundingRect(with: CGSize(width: 10_000, height: 200), options: [.usesLineFragmentOrigin], context: nil).width
        return oneLine < width * 0.97
    }

    /// Makes room for a three-line first letter and works out where to draw it.
    private func placeDropCap(_ spec: DropCapSpec, in c: NSTextContainer, lineHeight: CGFloat) {
        let first = spec.location + spec.hiddenLength
        guard first < storage.length else { return }
        let glyph = manager.glyphIndexForCharacter(at: first)
        guard manager.textContainer(forGlyphAt: glyph, effectiveRange: nil) === c else { return }
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline1 = line.minY + manager.location(forGlyphAt: glyph).y
        let bodyFont = storage.attribute(.font, at: min(storage.length - 1, first + 4), effectiveRange: nil) as? UIFont
            ?? UIFont.systemFont(ofSize: 17)
        let capTop = baseline1 - bodyFont.capHeight
        let baseline3 = baseline1 + 2 * lineHeight
        let probe = DR.uiDisplay(100)
        let ratio = max(0.5, probe.capHeight / probe.pointSize)
        let font = DR.uiDisplay((baseline3 - capTop) / ratio)
        let letterWidth = (spec.letter as NSString).size(withAttributes: [.font: font]).width
        let gap = bodyFont.pointSize * 0.45
        c.exclusionPaths = [UIBezierPath(rect: CGRect(x: 0, y: line.minY, width: letterWidth + gap, height: lineHeight * 3 - 2))]
        dropCap = PlacedDropCap(letter: spec.letter, font: font, color: spec.color,
                                origin: CGPoint(x: -font.pointSize * 0.015, y: baseline3 - font.ascender))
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

    /// Counts pages the same way, without keeping anything (used in the background).
    static func countPages(chapter: TypesetChapter, size: CGSize, padToEven: Bool) -> Int {
        ChapterLayout(chapter: chapter, size: size, padToEven: padToEven).pageCount
    }
}
