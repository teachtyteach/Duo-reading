import Foundation

/// One piece of text inside a chapter, like a paragraph or a heading.
struct Block: Codable, Hashable {
    enum Kind: String, Codable { case heading, paragraph, quote, rule }
    var kind: Kind
    var level: Int = 0
    var runs: [Run] = []

    var plainText: String { runs.map(\.text).joined() }
}

/// A stretch of text with one style.
struct Run: Codable, Hashable {
    var text: String
    var italic = false
    var bold = false
}

/// A chapter, ready to typeset.
struct ChapterContent: Codable, Hashable {
    var title: String
    /// Short label like "IV", shown big on the chapter's first page. Empty when there is none.
    var numeral: String = ""
    var blocks: [Block]

    var characterCount: Int { blocks.reduce(0) { $0 + $1.plainText.count } }

    /// Cover, copyright, contents, dedication and the like: set plainly, without a chapter opening.
    var isFrontMatter: Bool {
        let t = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let exact: Set<String> = ["cover", "title page", "title", "half title", "copyright", "copyright page",
                                  "contents", "table of contents", "dedication", "epigraph", "credits",
                                  "acknowledgments", "acknowledgements", "newsletter", "front matter",
                                  "about the author", "about the publisher", "a note on the type", "colophon",
                                  "landmarks", "map", "maps", "imprint"]
        if exact.contains(t) { return true }
        return ["also by", "books by", "praise for", "other books by", "about the author", "copyright"].contains { t.hasPrefix($0) }
    }
}

/// Where the reader is: a chapter and a character offset inside it.
/// For a PDF, `chapter` is 0 and `offset` is the page index.
struct ReadingPosition: Codable, Hashable {
    var chapter = 0
    var offset = 0
}

struct Bookmark: Codable, Hashable, Identifiable {
    var id = UUID()
    var position: ReadingPosition
    var snippet: String
    var created = Date()
}

struct Highlight: Codable, Hashable, Identifiable {
    var id = UUID()
    var chapter: Int
    var location: Int
    var length: Int
    var text: String
    var color: HighlightColor = .gold
    var created = Date()

    var range: NSRange { NSRange(location: location, length: length) }
}

enum HighlightColor: String, Codable, CaseIterable {
    case gold, green, blue, rose

    var hex: String {
        switch self {
        case .gold: return "#f2c94c"
        case .green: return "#7fc79a"
        case .blue: return "#7fb2e5"
        case .rose: return "#ee9aa8"
        }
    }

    var name: String {
        switch self {
        case .gold: return "Gold"
        case .green: return "Green"
        case .blue: return "Blue"
        case .rose: return "Rose"
        }
    }
}

enum BookFormat: String, Codable { case epub, pdf, text, builtin }

/// Everything the library remembers about a book.
struct BookRecord: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var author: String
    var format: BookFormat
    /// For built-in classics: "classlib:holmes".
    var builtinKey: String?
    var hasCover = false
    var clothHex: String
    var added = Date()
    var lastOpened: Date?
    var position = ReadingPosition()
    var progress: Double = 0
    var chapterTitles: [String] = []
    var chapterNumerals: [String] = []
    var chapterWeights: [Int] = []
    var bookmarks: [Bookmark] = []
    var highlights: [Highlight] = []
    /// Page count from the last time the book was laid out, with the style key it was counted for.
    var totalPages: Int?
    var pagesStyleKey: String?
    /// Pages in each chapter for that style key, so page numbers show at once next time.
    var chapterPages: [Int]?
    var pageNumber: Int?
    var finished = false
    /// Where it was downloaded from, like "gutenberg:2701".
    var sourceID: String?
    /// Set once the app has looked online for a sharper cover (optional so older libraries still load).
    var coverChecked: Bool?

    var totalCharacters: Int { max(1, chapterWeights.reduce(0, +)) }

    var currentChapterTitle: String {
        chapterTitles.indices.contains(position.chapter) ? chapterTitles[position.chapter] : ""
    }

    var currentNumeral: String {
        chapterNumerals.indices.contains(position.chapter) ? chapterNumerals[position.chapter] : ""
    }

    /// About 250 words a minute, about 5.7 characters a word.
    var minutesLeft: Int {
        guard format != .pdf else { return 0 }
        let left = Double(totalCharacters) * (1 - progress)
        return max(0, Int((left / 5.7 / 250).rounded()))
    }
}

enum Roman {
    static func numeral(_ n: Int) -> String {
        guard n > 0, n < 4000 else { return "\(n)" }
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                      (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var n = n
        var out = ""
        for (value, letters) in table {
            while n >= value { out += letters; n -= value }
        }
        return out
    }

    /// Splits "IV. The Boscombe Valley Mystery" or "Chapter 4: Title" into ("IV", "The Boscombe Valley Mystery").
    static func split(_ title: String) -> (numeral: String, rest: String)? {
        let pattern = #"^\s*(?:(?:chapter|book|part)\s+)?([IVXLCDM]+|\d+)\b\s*[\.:\-–—]?\s*(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = title as NSString
        guard let m = regex.firstMatch(in: title, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let numeral = ns.substring(with: m.range(at: 1)).uppercased()
        guard Int(numeral) != nil || isValidRoman(numeral) else { return nil }
        let rest = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
        // "I" alone at the start of a sentence-like title ("I Am Legend") is not a numeral.
        if !rest.isEmpty, let first = title.trimmingCharacters(in: .whitespaces).first, first.isLetter,
           !title.contains(".") && !title.contains(":") && !title.lowercased().hasPrefix("chapter")
            && !title.lowercased().hasPrefix("part") && !title.lowercased().hasPrefix("book") {
            return nil
        }
        return (numeral, rest.trimmingCharacters(in: .whitespaces))
    }

    static func isNumeralLike(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 16 else { return false }
        let pattern = #"^(?:(?:chapter|book|part)\s+)?([IVXLCDM]+|\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\.?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) else { return false }
        let core = (t as NSString).substring(with: m.range(at: 1)).uppercased()
        if core.allSatisfy({ "IVXLCDM".contains($0) }) { return isValidRoman(core) }
        return true
    }

    static func isValidRoman(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return s.range(of: "^M{0,4}(CM|CD|D?C{0,3})(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})$", options: .regularExpression) != nil
    }
}
