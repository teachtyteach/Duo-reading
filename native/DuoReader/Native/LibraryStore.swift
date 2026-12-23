import Foundation
import PDFKit
import CoreImage
import UIKit
import WidgetKit

/// What a book holds once it's opened.
enum BookContent {
    case chapters([ChapterContent])
    case pdf(PDFDocument)
}

/// The library: every book, where each one is saved, and which one is current.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [BookRecord] = []
    @Published var currentID: String?
    @Published var importMessage: String?

    static let palette = ["#17463a", "#5a1a1e", "#1c2a4f", "#3e2342", "#7a5718", "#2c3440",
                          "#1d4b52", "#7c3318", "#2f4a2a", "#23264a", "#4a2a1c", "#3b4a5a"]

    private let root: URL
    private var saveWork: DispatchWorkItem?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = support.appendingPathComponent("DuoReader", isDirectory: true)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("Books"), withIntermediateDirectories: true)
        load()
    }

    // MARK: - Current book

    var current: BookRecord? {
        if let id = currentID, let b = books.first(where: { $0.id == id }) { return b }
        return sortedByRecent.first
    }

    var sortedByRecent: [BookRecord] {
        books.sorted { a, b in
            switch (a.lastOpened, b.lastOpened) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.added > b.added
            }
        }
    }

    func book(_ id: String) -> BookRecord? { books.first { $0.id == id } }

    func select(_ id: String) {
        currentID = id
        UserDefaults.standard.set(id, forKey: "nativeCurrentBook")
    }

    func update(_ book: BookRecord) {
        guard let i = books.firstIndex(where: { $0.id == book.id }) else { return }
        books[i] = book
        scheduleSave()
    }

    func remove(_ id: String) {
        books.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: folder(for: id))
        if currentID == id { currentID = sortedByRecent.first?.id }
        var hidden = Set(UserDefaults.standard.stringArray(forKey: "hiddenBuiltins") ?? [])
        hidden.insert(id)
        UserDefaults.standard.set(Array(hidden), forKey: "hiddenBuiltins")
        saveNow()
    }

    // MARK: - Files

    func folder(for id: String) -> URL {
        root.appendingPathComponent("Books", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    func coverURL(for id: String) -> URL { folder(for: id).appendingPathComponent("cover.jpg") }

    private var coverCache: [String: UIImage] = [:]

    func coverImage(for book: BookRecord) -> UIImage? {
        guard book.hasCover else { return nil }
        if let c = coverCache[book.id] { return c }
        guard let img = UIImage(contentsOfFile: coverURL(for: book.id).path) else { return nil }
        coverCache[book.id] = img
        return img
    }

    private var backdropCache: [String: UIImage] = [:]
    private static let ciContext = CIContext()

    /// A small, heavily blurred copy of the cover, for the library background. Made once per book.
    func backdrop(for book: BookRecord) -> UIImage? {
        if let b = backdropCache[book.id] { return b }
        guard let cover = coverImage(for: book), cover.size.width > 0 else { return nil }
        let width: CGFloat = 90
        let size = CGSize(width: width, height: (width * cover.size.height / cover.size.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            cover.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = small.cgImage else { return nil }
        let input = CIImage(cgImage: cg)
        let blurred = input.clampedToExtent()
            .applyingGaussianBlur(sigma: 7)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.25, kCIInputBrightnessKey: -0.04])
            .cropped(to: input.extent)
        guard let out = Self.ciContext.createCGImage(blurred, from: input.extent) else { return nil }
        let image = UIImage(cgImage: out)
        backdropCache[book.id] = image
        return image
    }

    /// Loads a book's text (or PDF) to read it.
    func loadContent(_ book: BookRecord) throws -> BookContent {
        switch book.format {
        case .pdf:
            guard let doc = PDFDocument(url: folder(for: book.id).appendingPathComponent("book.pdf")) else { throw ImportError.unreadable }
            return .pdf(doc)
        case .builtin:
            guard let key = book.builtinKey, let chapters = Builtins.chapters(for: key) else { throw ImportError.unreadable }
            return .chapters(chapters)
        case .epub, .text:
            let data = try Data(contentsOf: folder(for: book.id).appendingPathComponent("content.json"))
            return .chapters(try JSONDecoder().decode([ChapterContent].self, from: data))
        }
    }

    // MARK: - Import

    func importFiles(_ urls: [URL]) {
        Task {
            var added: [BookRecord] = []
            for url in urls {
                importMessage = "Adding “\(url.deletingPathExtension().lastPathComponent)”…"
                do {
                    let record = try await importFile(url)
                    added.append(record)
                    Task { await upgradeCover(for: record.id) }
                } catch {
                    importMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                }
            }
            if let last = added.last { select(last.id) }
            importMessage = added.isEmpty ? importMessage : (added.count == 1 ? "Added “\(added[0].title)”" : "Added \(added.count) books")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            importMessage = nil
        }
    }

    func importFile(_ url: URL) async throws -> BookRecord {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
        let ext = url.pathExtension.lowercased()
        let id = UUID().uuidString
        let folder = self.folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var record: BookRecord
        if ext == "pdf" {
            guard let doc = PDFDocument(data: data) else { throw ImportError.unreadable }
            try data.write(to: folder.appendingPathComponent("book.pdf"))
            let attrs = doc.documentAttributes ?? [:]
            let title = (attrs[PDFDocumentAttribute.titleAttribute] as? String).flatMap { EPUBParser.clean($0) } ?? name
            let author = (attrs[PDFDocumentAttribute.authorAttribute] as? String).flatMap { EPUBParser.clean($0) } ?? ""
            record = BookRecord(id: id, title: title, author: author, format: .pdf, clothHex: Self.palette.randomElement()!)
            record.chapterWeights = [doc.pageCount]
            record.chapterTitles = [title]
            if let page = doc.page(at: 0) {
                let thumb = page.thumbnail(of: CGSize(width: 600, height: 900), for: .mediaBox)
                if let jpg = thumb.jpegData(compressionQuality: 0.85) {
                    try? jpg.write(to: coverURL(for: id))
                    record.hasCover = true
                    record.clothHex = Self.clothColor(from: thumb) ?? record.clothHex
                }
            }
        } else {
            let parsed: ParsedBook = try await Task.detached(priority: .userInitiated) {
                if ext == "epub" {
                    return try EPUBParser.parse(data, fallbackTitle: name)
                }
                guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                    throw ImportError.unreadable
                }
                let book = TextBookParser.parse(text, fallbackTitle: name)
                if book.chapters.isEmpty { throw ImportError.empty }
                return book
            }.value
            let encoded = try JSONEncoder().encode(parsed.chapters)
            try encoded.write(to: folder.appendingPathComponent("content.json"))
            record = BookRecord(id: id, title: parsed.title, author: parsed.author,
                                format: ext == "epub" ? .epub : .text, clothHex: Self.palette.randomElement()!)
            record.chapterTitles = parsed.chapters.map(\.title)
            record.chapterNumerals = parsed.chapters.map(\.numeral)
            record.chapterWeights = parsed.chapters.map { max(1, $0.characterCount) }
            if let coverData = parsed.cover, let img = UIImage(data: coverData) {
                let scaled = Self.scaled(img, maxHeight: 1400)
                if let jpg = scaled.jpegData(compressionQuality: 0.88) {
                    try? jpg.write(to: coverURL(for: id))
                    record.hasCover = true
                    record.clothHex = Self.clothColor(from: scaled) ?? record.clothHex
                }
            }
        }
        books.append(record)
        saveNow()
        return record
    }

    // MARK: - Covers

    private func originalCoverURL(for id: String) -> URL { folder(for: id).appendingPathComponent("cover-original.jpg") }

    func hasOriginalCover(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: originalCoverURL(for: id).path)
    }

    /// Puts a new cover on a book. The first cover the book came with is kept, to go back to.
    func setCover(_ image: UIImage, for id: String) {
        guard var record = book(id) else { return }
        try? FileManager.default.createDirectory(at: folder(for: id), withIntermediateDirectories: true)
        let current = coverURL(for: id)
        if record.hasCover, !hasOriginalCover(id), FileManager.default.fileExists(atPath: current.path) {
            try? FileManager.default.copyItem(at: current, to: originalCoverURL(for: id))
        }
        let scaled = Self.scaled(image, maxHeight: 2400)
        guard let jpg = scaled.jpegData(compressionQuality: 0.9) else { return }
        try? jpg.write(to: current, options: .atomic)
        coverCache[id] = nil
        backdropCache[id] = nil
        record.hasCover = true
        record.coverChecked = true
        record.clothHex = Self.clothColor(from: scaled) ?? record.clothHex
        update(record)
        saveNow()
    }

    /// Goes back to the cover that came with the book.
    func restoreOriginalCover(_ id: String) {
        guard hasOriginalCover(id), let data = try? Data(contentsOf: originalCoverURL(for: id)),
              let image = UIImage(data: data) else { return }
        setCover(image, for: id)
    }

    /// Uses the drawn clothbound cover instead of any art.
    func useDrawnCover(_ id: String) {
        guard var record = book(id) else { return }
        let current = coverURL(for: id)
        if record.hasCover, !hasOriginalCover(id), FileManager.default.fileExists(atPath: current.path) {
            try? FileManager.default.copyItem(at: current, to: originalCoverURL(for: id))
        }
        try? FileManager.default.removeItem(at: current)
        coverCache[id] = nil
        backdropCache[id] = nil
        record.hasCover = false
        record.coverChecked = true
        if !Self.palette.contains(record.clothHex) { record.clothHex = Self.palette[id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % Self.palette.count] }
        update(record)
        saveNow()
    }

    /// Looks online for a sharper cover and uses it if it's clearly better than what the book has.
    /// Done once per book; drawn covers on the built-in classics are left alone.
    func upgradeCover(for id: String) async {
        guard let book = book(id), book.format != .builtin, book.coverChecked != true else { return }
        let currentHeight = coverImage(for: book)?.size.height ?? 0
        let found = await CoverFinder.best(title: book.title, author: book.author)
        if let found, found.size.height > max(600, currentHeight * 1.25) {
            setCover(found, for: id)
        } else if var record = self.book(id) {
            record.coverChecked = true
            update(record)
        }
    }

    /// Checks every added book once, one at a time, in the background.
    func upgradeAllCovers() async {
        for id in books.filter({ $0.format != .builtin && $0.coverChecked != true }).map(\.id) {
            await upgradeCover(for: id)
        }
    }

    /// Finds real cover art on Open Library for a book that came without any.
    func fetchCover(for id: String) async {
        guard let book = book(id), !book.hasCover, book.format != .builtin else { return }
        var parts = URLComponents(string: "https://openlibrary.org/search.json")!
        var query = [URLQueryItem(name: "title", value: book.title), URLQueryItem(name: "limit", value: "3"),
                     URLQueryItem(name: "fields", value: "cover_i")]
        if !book.author.isEmpty { query.append(URLQueryItem(name: "author", value: book.author)) }
        parts.queryItems = query
        guard let url = parts.url,
              let search = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: search.0) as? [String: Any],
              let docs = json["docs"] as? [[String: Any]],
              let coverID = docs.compactMap({ $0["cover_i"] as? Int }).first,
              let imageURL = URL(string: "https://covers.openlibrary.org/b/id/\(coverID)-L.jpg"),
              let fetched = try? await URLSession.shared.data(from: imageURL),
              let image = UIImage(data: fetched.0), image.size.width > 60 else { return }
        let scaled = Self.scaled(image, maxHeight: 1400)
        guard let jpg = scaled.jpegData(compressionQuality: 0.88), var record = self.book(id) else { return }
        try? jpg.write(to: coverURL(for: id))
        coverCache[id] = nil
        backdropCache[id] = nil
        record.hasCover = true
        record.clothHex = Self.clothColor(from: scaled) ?? record.clothHex
        update(record)
        saveNow()
    }

    /// Downloads a free book and puts it on the shelf.
    func download(_ remote: URL, title: String, sourceID: String) async throws -> BookRecord {
        let (temp, response) = try await URLSession.shared.download(from: remote)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 { throw ImportError.unreadable }
        let safe = title.replacingOccurrences(of: "/", with: "-").prefix(80)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).epub")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        defer { try? FileManager.default.removeItem(at: dest) }
        var record = try await importFile(dest)
        record.sourceID = sourceID
        update(record)
        saveNow()
        Task { await upgradeCover(for: record.id) }
        return record
    }

    func has(sourceID: String) -> Bool { books.contains { $0.sourceID == sourceID } }

    // MARK: - Saving

    private var libraryURL: URL { root.appendingPathComponent("library.json") }

    private func load() {
        if let data = try? Data(contentsOf: libraryURL),
           let saved = try? JSONDecoder().decode([BookRecord].self, from: data) {
            books = saved
        }
        // Add any built-in classics that aren't here yet (and weren't removed).
        let hidden = Set(UserDefaults.standard.stringArray(forKey: "hiddenBuiltins") ?? [])
        var changed = false
        let seeded = UserDefaults.standard.integer(forKey: "builtinsVersion") >= 1 && !books.isEmpty
        for (i, entry) in (seeded ? [] : Builtins.catalog()).enumerated() where !hidden.contains(entry.id) && !books.contains(where: { $0.id == entry.id }) {
            var record = BookRecord(id: entry.id, title: entry.title, author: entry.author, format: .builtin,
                                    clothHex: Self.palette[i % Self.palette.count])
            record.builtinKey = entry.key
            record.added = Date(timeIntervalSince1970: 1_700_000_000 - Double(i))
            record.chapterTitles = entry.chapterTitles
            record.chapterNumerals = entry.chapterNumerals
            record.chapterWeights = entry.chapterWeights
            books.append(record)
            changed = true
        }
        if books.contains(where: { $0.id == "classlib:holmes" }), UserDefaults.standard.string(forKey: "nativeCurrentBook") == nil {
            currentID = "classlib:holmes"
        } else {
            currentID = UserDefaults.standard.string(forKey: "nativeCurrentBook")
        }
        UserDefaults.standard.set(1, forKey: "builtinsVersion")
        if changed { saveNow() }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        if let data = try? JSONEncoder().encode(books) {
            try? data.write(to: libraryURL, options: .atomic)
        }
        writeWidgetSnapshot()
    }

    // MARK: - Widgets

    private var lastSnapshotKey = ""

    func writeWidgetSnapshot() {
        guard let book = current else { return }
        let stats = ReadingClock.stats()
        let snapshot = ReadingSnapshot(
            bookID: book.id, title: book.title, author: book.author, pct: book.progress,
            minutesLeft: book.minutesLeft, todayMinutes: stats.today, goal: stats.goal, streak: stats.streak,
            clothHex: book.clothHex, foilHex: "#d6b06b", hasCover: book.hasCover, updated: Date()
        )
        snapshot.save()
        let key = "\(book.id)|\(Int(book.progress * 100))|\(stats.today)"
        if key != lastSnapshotKey {
            if let dest = DuoShared.coverURL {
                if book.hasCover {
                    try? FileManager.default.removeItem(at: dest)
                    try? FileManager.default.copyItem(at: coverURL(for: book.id), to: dest)
                } else {
                    try? FileManager.default.removeItem(at: dest)
                }
            }
            lastSnapshotKey = key
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: - Helpers

    static func scaled(_ image: UIImage, maxHeight: CGFloat) -> UIImage {
        guard image.size.height > maxHeight else { return image }
        let scale = maxHeight / image.size.height
        let size = CGSize(width: (image.size.width * scale).rounded(), height: maxHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// A deep cloth color taken from the cover art.
    static func clothColor(from image: UIImage) -> String? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let small = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        guard let cg = small.cgImage, let data = cg.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return nil }
        let bgra = cg.bitmapInfo.contains(.byteOrder32Little)
        let r = CGFloat(ptr[bgra ? 2 : 0]) / 255, g = CGFloat(ptr[1]) / 255, b = CGFloat(ptr[bgra ? 0 : 2]) / 255
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        let deep = UIColor(hue: h, saturation: min(0.75, max(0.28, s * 1.1)), brightness: min(0.36, max(0.16, v * 0.55)), alpha: 1)
        return deep.hexString
    }
}

/// The classic books that ship inside the app.
enum Builtins {
    struct Entry {
        let id: String
        let key: String
        let title: String
        let author: String
        let chapterTitles: [String]
        let chapterNumerals: [String]
        let chapterWeights: [Int]
    }

    private static var fileCache: [String: [[String: Any]]] = [:]

    private static func books(in file: String) -> [[String: Any]] {
        if let cached = fileCache[file] { return cached }
        let url = Bundle.main.url(forResource: file, withExtension: "json", subdirectory: "Web")
            ?? Bundle.main.url(forResource: file, withExtension: "json")
        guard let url, let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let books = json["books"] as? [[String: Any]] else { return [] }
        fileCache[file] = books
        return books
    }

    static func catalog() -> [Entry] {
        var out: [Entry] = []
        for file in ["classlib", "storylib"] {
            for book in books(in: file) {
                guard let id = book["id"] as? String else { continue }
                let key = "\(file):\(id)"
                let chapters = convert(book)
                out.append(Entry(id: key, key: key, title: book["title"] as? String ?? "Untitled",
                                 author: book["author"] as? String ?? "",
                                 chapterTitles: chapters.map(\.title), chapterNumerals: chapters.map(\.numeral),
                                 chapterWeights: chapters.map { max(1, $0.characterCount) }))
            }
        }
        return out
    }

    static func chapters(for key: String) -> [ChapterContent]? {
        let parts = key.split(separator: ":").map(String.init)
        guard parts.count == 2, let book = books(in: parts[0]).first(where: { $0["id"] as? String == parts[1] }) else { return nil }
        return convert(book)
    }

    private static func convert(_ book: [String: Any]) -> [ChapterContent] {
        let raw = book["chapters"] as? [[String: Any]] ?? []
        let single = raw.count == 1
        return raw.enumerated().map { i, ch in
            let title = (ch["title"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let text = ch["text"] as? String ?? ""
            var numeral = ""
            var display = title
            if let split = Roman.split(title), !split.rest.isEmpty {
                numeral = split.numeral
                display = split.rest
            } else if !single {
                numeral = Roman.numeral(i + 1)
            }
            var paragraphs = TextBookParser.splitParagraphs(text)
            if let first = paragraphs.first, simplify(first) == simplify(display) || simplify(first) == simplify(title) {
                paragraphs.removeFirst()
            }
            let blocks = paragraphs.map { p -> Block in
                ["***", "* * *", "*"].contains(p.trimmingCharacters(in: .whitespaces))
                    ? Block(kind: .rule) : Block(kind: .paragraph, runs: [Run(text: p)])
            }
            return ChapterContent(title: display.isEmpty ? "Chapter \(i + 1)" : display, numeral: numeral, blocks: blocks)
        }
    }

    private static func simplify(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
