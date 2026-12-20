import Foundation

/// A book after import: its chapters, details and cover.
struct ParsedBook {
    var title: String
    var author: String
    var chapters: [ChapterContent]
    var cover: Data?
}

enum ImportError: LocalizedError {
    case unreadable, empty

    var errorDescription: String? {
        switch self {
        case .unreadable: return "That file couldn’t be read."
        case .empty: return "No readable text was found in that book."
        }
    }
}

enum EPUBParser {
    static func parse(_ data: Data, fallbackTitle: String) throws -> ParsedBook {
        let zip = try ZipArchive(data: data)

        // 1. container.xml says where the package file is.
        guard let containerXML = zip.data("META-INF/container.xml"),
              let container = XNode.parse(containerXML),
              let opfPath = container.all("rootfile").first?.attr("full-path"),
              let opfData = zip.data(opfPath),
              let opf = XNode.parse(opfData) else { throw ImportError.unreadable }
        let base = (opfPath as NSString).deletingLastPathComponent

        // 2. Title and author.
        let title = clean(opf.first("title")?.innerText) ?? fallbackTitle
        let author = clean(opf.first("creator")?.innerText) ?? ""

        // 3. Manifest: id -> file.
        struct Item { let href: String; let type: String; let properties: String }
        var manifest: [String: Item] = [:]
        for item in opf.all("item") {
            guard let id = item.attr("id"), let href = item.attr("href") else { continue }
            manifest[id] = Item(href: resolve(href, base: base),
                                type: item.attr("media-type") ?? "",
                                properties: item.attr("properties") ?? "")
        }

        // 4. Cover image.
        var coverPath: String?
        if let item = manifest.values.first(where: { $0.properties.contains("cover-image") }) {
            coverPath = item.href
        } else if let meta = opf.all("meta").first(where: { $0.attr("name") == "cover" }),
                  let id = meta.attr("content"), let item = manifest[id] {
            coverPath = item.href
        } else if let item = manifest.first(where: { $0.key.lowercased().contains("cover") && $0.value.type.hasPrefix("image/") })?.value {
            coverPath = item.href
        }
        let cover = coverPath.flatMap { zip.data($0) }

        // 5. Table of contents titles, by file.
        var tocTitles: [String: String] = [:]
        if let nav = manifest.values.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let navString = zip.string(nav.href), let navTree = XNode.parse(navString) {
            let navBase = (nav.href as NSString).deletingLastPathComponent
            let tocNav = navTree.all("nav").first { $0.attr("type") == "toc" } ?? navTree.all("nav").first
            for a in (tocNav ?? navTree).all("a") {
                guard let href = a.attr("href") else { continue }
                let file = resolve(href, base: navBase)
                if tocTitles[file] == nil, let t = clean(a.innerText) { tocTitles[file] = t }
            }
        }
        if tocTitles.isEmpty, let spine = opf.first("spine"), let tocID = spine.attr("toc"), let ncx = manifest[tocID],
           let ncxData = zip.data(ncx.href), let ncxTree = XNode.parse(ncxData) {
            let ncxBase = (ncx.href as NSString).deletingLastPathComponent
            for point in ncxTree.all("navpoint") {
                guard let src = point.first("content")?.attr("src"),
                      let label = clean(point.first("navlabel")?.innerText) else { continue }
                let file = resolve(src, base: ncxBase)
                if tocTitles[file] == nil { tocTitles[file] = label }
            }
        }

        // 6. Chapters in reading order.
        var chapters: [ChapterContent] = []
        for ref in opf.all("itemref") {
            guard let id = ref.attr("idref"), let item = manifest[id] else { continue }
            if ref.attr("linear") == "no" { continue }
            guard item.type.contains("html") || item.href.lowercased().hasSuffix("html") || item.href.lowercased().hasSuffix("htm") else { continue }
            guard let html = zip.string(item.href) else { continue }
            var blocks = HTMLBlocks.blocks(from: html)
            let text = blocks.reduce(0) { $0 + $1.plainText.count }
            if text < 2 { continue }   // cover pages and blank pages

            let tocTitle = tocTitles[item.href]
            // A cover page carries only the picture (and sometimes a stray line): skip it.
            let looksLikeCover = (tocTitle ?? "").lowercased() == "cover" || item.href.lowercased().contains("cover")
            if looksLikeCover && text < 200 { continue }
            // Leading headings become the chapter opener, so take them out of the body.
            var leading: [String] = []
            while let first = blocks.first, first.kind == .heading, leading.count < 2 {
                leading.append(first.plainText.trimmingCharacters(in: .whitespacesAndNewlines))
                blocks.removeFirst()
            }
            var numeral = ""
            var display = ""
            if let first = leading.first {
                if Roman.isNumeralLike(first) {
                    numeral = shortNumeral(first)
                    display = leading.count > 1 ? leading[1] : (tocTitle.map(stripNumeral) ?? "")
                    if display == first { display = "" }
                } else if let split = Roman.split(first), !split.rest.isEmpty {
                    numeral = split.numeral
                    display = split.rest
                    if leading.count > 1 { blocks.insert(Block(kind: .heading, level: 3, runs: [Run(text: leading[1])]), at: 0) }
                } else {
                    display = first
                    if leading.count > 1 { blocks.insert(Block(kind: .heading, level: 3, runs: [Run(text: leading[1])]), at: 0) }
                }
            } else if let t = tocTitle {
                if let split = Roman.split(t), !split.rest.isEmpty {
                    numeral = split.numeral
                    display = split.rest
                } else {
                    display = t
                }
            }
            let listTitle = display.isEmpty
                ? (tocTitle ?? (numeral.isEmpty ? "Chapter \(chapters.count + 1)" : "Chapter \(numeral)"))
                : display
            chapters.append(ChapterContent(title: listTitle, numeral: numeral, blocks: blocks))
        }

        guard !chapters.isEmpty else { throw ImportError.empty }
        return ParsedBook(title: title, author: author, chapters: chapters, cover: cover)
    }

    private static func shortNumeral(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["chapter ", "book ", "part "] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        if t.hasSuffix(".") { t.removeLast() }
        let words = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                     "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]
        if let n = words[t.lowercased()] { return Roman.numeral(n) }
        return t.uppercased()
    }

    private static func stripNumeral(_ title: String) -> String {
        if let split = Roman.split(title), !split.rest.isEmpty { return split.rest }
        return title
    }

    static func clean(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Joins a link to the folder it's relative to, and drops any "#part".
    static func resolve(_ href: String, base: String) -> String {
        var h = href
        if let hash = h.firstIndex(of: "#") { h = String(h[..<hash]) }
        h = h.removingPercentEncoding ?? h
        var parts = base.isEmpty ? [] : base.split(separator: "/").map(String.init)
        for piece in h.split(separator: "/").map(String.init) {
            if piece == ".." { if !parts.isEmpty { parts.removeLast() } }
            else if piece != "." && !piece.isEmpty { parts.append(piece) }
        }
        return parts.joined(separator: "/")
    }
}

/// Turns XHTML into paragraphs and headings.
enum HTMLBlocks {
    private static let blockElements: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "li", "pre", "section", "article",
        "header", "footer", "aside", "figure", "figcaption", "ul", "ol", "dl", "dt", "dd", "tr", "table",
        "tbody", "thead", "td", "th", "body", "main", "nav", "center", "address", "poem", "stanza"
    ]
    private static let skipped: Set<String> = ["head", "script", "style", "title", "svg", "math", "noscript", "rt", "rp"]

    static func blocks(from html: String) -> [Block] {
        guard let tree = XNode.parse(html, strict: true) else { return fallback(html) }
        let body = tree.first("body") ?? tree
        var builder = Builder()
        builder.walk(body, italic: false, bold: false, inQuote: false, pre: false)
        builder.flush(kind: .paragraph)
        let result = builder.blocks
        if result.isEmpty && html.count > 400 { return fallback(html) }
        return result
    }

    private struct Builder {
        var blocks: [Block] = []
        var runs: [Run] = []

        mutating func walk(_ node: XNode, italic: Bool, bold: Bool, inQuote: Bool, pre: Bool) {
            for child in node.children {
                if child.isText {
                    var t = child.text
                    if !pre {
                        t = t.replacingOccurrences(of: #"[\t\n\r ]+"#, with: " ", options: .regularExpression)
                    }
                    if !t.isEmpty { add(t, italic: italic, bold: bold) }
                    continue
                }
                let name = child.name
                if HTMLBlocks.skipped.contains(name) { continue }
                if name == "br" { add("\u{2028}", italic: italic, bold: bold); continue }
                if name == "hr" {
                    flush(kind: inQuote ? .quote : .paragraph)
                    blocks.append(Block(kind: .rule))
                    continue
                }
                if name == "img" || name == "image" { continue }
                // Footnote markers read badly in running text.
                if name == "sup", child.innerText.count <= 3, child.first("a") != nil { continue }

                let cls = (child.attr("class") ?? "").lowercased()
                let isItalic = italic || ["em", "i", "cite", "dfn", "var"].contains(name) || cls.contains("italic")
                let isBold = bold || ["strong", "b"].contains(name) || cls.contains("bold")

                if HTMLBlocks.blockElements.contains(name) {
                    let quote = inQuote || name == "blockquote" || cls.contains("poem") || cls.contains("verse")
                    flush(kind: inQuote ? .quote : .paragraph)
                    if name.count == 2, name.first == "h", let n = Int(String(name.last!)) {
                        walk(child, italic: isItalic, bold: isBold, inQuote: quote, pre: pre)
                        flush(kind: .heading, level: n)
                    } else {
                        walk(child, italic: isItalic, bold: isBold, inQuote: quote, pre: pre || name == "pre")
                        flush(kind: quote ? .quote : .paragraph)
                    }
                } else {
                    walk(child, italic: isItalic, bold: isBold, inQuote: inQuote, pre: pre)
                }
            }
        }

        mutating func add(_ text: String, italic: Bool, bold: Bool) {
            if let last = runs.last, last.italic == italic, last.bold == bold {
                runs[runs.count - 1].text += text
            } else {
                runs.append(Run(text: text, italic: italic, bold: bold))
            }
        }

        mutating func flush(kind: Block.Kind, level: Int = 0) {
            defer { runs = [] }
            // Trim spaces and line breaks at the ends.
            let blank: (Character) -> Bool = { $0 == " " || $0 == "\u{2028}" || $0 == "\u{00A0}" }
            while let first = runs.first, first.text.allSatisfy(blank) { runs.removeFirst() }
            while let last = runs.last, last.text.allSatisfy(blank) { runs.removeLast() }
            guard !runs.isEmpty else { return }
            runs[0].text = String(runs[0].text.drop(while: blank))
            runs[runs.count - 1].text = String(String(runs[runs.count - 1].text.reversed()).drop(while: blank).reversed())
            runs.removeAll { $0.text.isEmpty }
            let text = runs.map(\.text).joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            // Scene breaks written as text.
            if ["***", "* * *", "*", "#", "⁂", "§", "~"].contains(text.trimmingCharacters(in: .whitespaces)) {
                blocks.append(Block(kind: .rule))
                return
            }
            blocks.append(Block(kind: kind, level: level, runs: runs))
        }
    }

    /// When the chapter isn't valid XML, strip the tags and split on paragraphs.
    static func fallback(_ html: String) -> [Block] {
        var s = html
        if let r = s.range(of: "<body", options: .caseInsensitive) { s = String(s[r.lowerBound...]) }
        s = s.replacingOccurrences(of: #"(?i)</(p|div|h[1-6]|li|blockquote)>"#, with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        s = HTMLEntities.xmlSafe(s)
        s = s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
        s = decodeNumeric(s)
        return s.components(separatedBy: "\n\n").compactMap { para in
            let t = para.replacingOccurrences(of: #"[ \t\r]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: "\u{2028}")
            return t.isEmpty ? nil : Block(kind: .paragraph, runs: [Run(text: t)])
        }
    }

    private static func decodeNumeric(_ s: String) -> String {
        guard s.contains("&#"), let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9A-Fa-f]+);") else { return s }
        let ns = s as NSString
        let out = NSMutableString(string: s)
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let hex = ns.substring(with: m.range(at: 1)) == "x"
            let digits = ns.substring(with: m.range(at: 2))
            if let v = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(v) {
                out.replaceCharacters(in: m.range, with: String(Character(scalar)))
            }
        }
        return out as String
    }
}

/// Plain text files: finds chapter lines, or splits into even parts.
enum TextBookParser {
    static func parse(_ text: String, fallbackTitle: String) -> ParsedBook {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = splitParagraphs(normalized)
        let chapterPattern = #"^\s*(chapter|book|part)\s+([0-9]+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b.{0,80}$"#

        var chapters: [ChapterContent] = []
        var current: [Block] = []
        var currentTitle: String?
        var currentNumeral = ""

        func close() {
            if !current.isEmpty || currentTitle != nil {
                let title = currentTitle ?? (chapters.isEmpty ? fallbackTitle : "Part \(chapters.count + 1)")
                chapters.append(ChapterContent(title: title, numeral: currentNumeral, blocks: current))
            }
            current = []
            currentTitle = nil
            currentNumeral = ""
        }

        for p in paragraphs {
            let firstLine = p.components(separatedBy: "\u{2028}").first ?? p
            if firstLine.count < 90, firstLine.range(of: chapterPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                close()
                let lines = p.components(separatedBy: "\u{2028}").map { $0.trimmingCharacters(in: .whitespaces) }
                if let split = Roman.split(lines[0]) {
                    currentNumeral = Roman.isNumeralLike(lines[0]) ? numeralOnly(lines[0]) : split.numeral
                    currentTitle = split.rest.isEmpty ? (lines.count > 1 ? lines[1] : lines[0]) : split.rest
                } else {
                    currentTitle = lines[0]
                }
                continue
            }
            if ["***", "* * *", "*", "#"].contains(p.trimmingCharacters(in: .whitespaces)) {
                current.append(Block(kind: .rule))
            } else {
                current.append(Block(kind: .paragraph, runs: [Run(text: p)]))
            }
        }
        close()
        chapters.removeAll { $0.blocks.isEmpty }

        // No chapter lines found: split into parts of about 4,000 words.
        if chapters.count <= 1, let only = chapters.first, only.characterCount > 40_000 {
            chapters = []
            var bucket: [Block] = []
            var size = 0
            for b in only.blocks {
                bucket.append(b)
                size += b.plainText.count
                if size > 22_000 {
                    chapters.append(ChapterContent(title: "Part \(chapters.count + 1)", numeral: Roman.numeral(chapters.count + 1), blocks: bucket))
                    bucket = []
                    size = 0
                }
            }
            if !bucket.isEmpty {
                chapters.append(ChapterContent(title: "Part \(chapters.count + 1)", numeral: Roman.numeral(chapters.count + 1), blocks: bucket))
            }
        }
        return ParsedBook(title: fallbackTitle, author: "", chapters: chapters, cover: nil)
    }

    private static func numeralOnly(_ line: String) -> String {
        var t = line.trimmingCharacters(in: .whitespaces)
        for prefix in ["chapter ", "book ", "part "] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: ".: ")).uppercased()
    }

    /// Paragraphs are split by blank lines. Lines inside a paragraph are joined,
    /// unless they look like poetry (lots of short lines).
    static func splitParagraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n").compactMap { raw in
            let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { return nil }
            let short = lines.filter { $0.count < 48 }.count
            if lines.count > 2 && short * 3 > lines.count * 2 {
                return lines.joined(separator: "\u{2028}")
            }
            return lines.joined(separator: " ")
        }
    }
}
