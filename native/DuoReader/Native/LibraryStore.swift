import Foundation
import PDFKit
import CoreImage
import ImageIO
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

    /// Saves what the open book knows (place, bookmarks, highlights) without touching its cover,
    /// which may have changed since the book was opened.
    func updateReading(_ book: BookRecord) {
        guard let i = books.firstIndex(where: { $0.id == book.id }) else { return }
        var merged = book
        merged.hasCover = books[i].hasCover
        merged.clothHex = books[i].clothHex
        merged.coverChecked = books[i].coverChecked
        merged.sourceID = books[i].sourceID
        guard merged != books[i] else { return }
        books[i] = merged
        scheduleSave()
    }

    /// Puts a book back at its first page.
    func startOver(_ id: String) {
        guard var record = book(id) else { return }
        record.position = ReadingPosition()
        record.progress = 0
        record.pageNumber = nil
        record.finished = false
        update(record)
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

    /// Covers are decoded at the size they're shown, not at full size every time.
    enum CoverSize: Int, CaseIterable { case small = 480, large = 1300, full = 2200 }

    private let coverCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 140 * 1024 * 1024
        return c
    }()

    private func smallCoverURL(for id: String) -> URL { folder(for: id).appendingPathComponent("cover-small.jpg") }

    func coverImage(for book: BookRecord, size: CoverSize = .large) -> UIImage? {
        guard book.hasCover else { return nil }
        let key = "\(book.id)|\(size.rawValue)" as NSString
        if let hit = coverCache.object(forKey: key) { return hit }
        var image: UIImage?
        if size == .small {
            let small = smallCoverURL(for: book.id)
            image = Self.decode(small, maxPixel: size.rawValue)
            if image == nil {
                image = Self.decode(coverURL(for: book.id), maxPixel: size.rawValue)
                try? image?.jpegData(compressionQuality: 0.85)?.write(to: small, options: .atomic)
            }
        } else {
            image = Self.decode(coverURL(for: book.id), maxPixel: size.rawValue)
        }
        guard let image else { return nil }
        coverCache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height) * 4)
        return image
    }

    private func forgetCover(_ id: String) {
        for size in CoverSize.allCases { coverCache.removeObject(forKey: "\(id)|\(size.rawValue)" as NSString) }
        backdropCache[id] = nil
        try? FileManager.default.removeItem(at: smallCoverURL(for: id))
        lastWidgetCover = ""
    }

    nonisolated private static func decode(_ url: URL, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    private var backdropCache: [String: UIImage] = [:]
    private static let ciContext = CIContext()

    /// A small, heavily blurred copy of the cover, for the library background. Made once per book.
    func backdrop(for book: BookRecord) -> UIImage? {
        if let b = backdropCache[book.id] { return b }
        guard let cover = coverImage(for: book, size: .small), cover.size.width > 0 else { return nil }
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

    /// Loads a book's text (or PDF) right now.
    func loadContent(_ book: BookRecord) throws -> BookContent {
        try Self.read(format: book.format, folder: folder(for: book.id), builtinKey: book.builtinKey)
    }

    /// Loads a book in the background, so the screen never freezes on a long one.
    func loadContent(_ book: BookRecord, completion: @escaping @MainActor (Result<BookContent, Error>) -> Void) {
        let format = book.format, folder = folder(for: book.id), key = book.builtinKey
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try LibraryStore.read(format: format, folder: folder, builtinKey: key) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    nonisolated private static func read(format: BookFormat, folder: URL, builtinKey: String?) throws -> BookContent {
        switch format {
        case .pdf:
            guard let doc = PDFDocument(url: folder.appendingPathComponent("book.pdf")), doc.pageCount > 0 else { throw ImportError.unreadable }
            return .pdf(doc)
        case .builtin:
            guard let key = builtinKey, let chapters = Builtins.chapters(for: key) else { throw ImportError.unreadable }
            return .chapters(chapters)
        case .epub, .text:
            let data = try Data(contentsOf: folder.appendingPathComponent("content.json"))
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
        let id = UUID().uuidString
        let folder = self.folder(for: id)
        let cloth = Self.palette.randomElement() ?? "#17463a"
        do {
            // Reading, unpacking and shrinking the cover all happen off the main thread.
            let record = try await Task.detached(priority: .userInitiated) {
                try LibraryStore.buildRecord(from: url, id: id, folder: folder, cloth: cloth)
            }.value
            books.append(record)
            saveNow()
            return record
        } catch {
            try? FileManager.default.removeItem(at: folder)   // leave nothing half-added behind
            throw error
        }
    }

    nonisolated private static func buildRecord(from url: URL, id: String, folder: URL, cloth: String) throws -> BookRecord {
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        let ext = url.pathExtension.lowercased()
        let coverFile = folder.appendingPathComponent("cover.jpg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        if ext == "pdf" {
            guard let doc = PDFDocument(data: data), doc.pageCount > 0 else { throw ImportError.unreadable }
            try data.write(to: folder.appendingPathComponent("book.pdf"))
            let attrs = doc.documentAttributes ?? [:]
            let title = (attrs[PDFDocumentAttribute.titleAttribute] as? String).flatMap { EPUBParser.clean($0) } ?? name
            let author = (attrs[PDFDocumentAttribute.authorAttribute] as? String).flatMap { EPUBParser.clean($0) } ?? ""
            var record = BookRecord(id: id, title: title, author: author, format: .pdf, clothHex: cloth)
            record.chapterWeights = [doc.pageCount]
            record.chapterTitles = [title]
            if let page = doc.page(at: 0) {
                let thumb = page.thumbnail(of: CGSize(width: 600, height: 900), for: .mediaBox)
                if let jpg = thumb.jpegData(compressionQuality: 0.85), (try? jpg.write(to: coverFile)) != nil {
                    record.hasCover = true
                    record.clothHex = clothColor(from: thumb) ?? cloth
                }
            }
            return record
        }

        let parsed: ParsedBook
        if ext == "epub" {
            parsed = try EPUBParser.parse(data, fallbackTitle: name)
        } else {
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw ImportError.unreadable
            }
            parsed = TextBookParser.parse(text, fallbackTitle: name)
        }
        if parsed.chapters.isEmpty { throw ImportError.empty }
        try JSONEncoder().encode(parsed.chapters).write(to: folder.appendingPathComponent("content.json"))
        var record = BookRecord(id: id, title: parsed.title, author: parsed.author,
                                format: ext == "epub" ? .epub : .text, clothHex: cloth)
        record.chapterTitles = parsed.chapters.map(\.title)
        record.chapterNumerals = parsed.chapters.map(\.numeral)
        record.chapterWeights = parsed.chapters.map { max(1, $0.characterCount) }
        if let coverData = parsed.cover, let image = UIImage(data: coverData) {
            let made = pressCover(image, maxHeight: 2400)
            if let jpg = made.jpg, (try? jpg.write(to: coverFile)) != nil {
                record.hasCover = true
                record.clothHex = made.cloth ?? cloth
            }
        }
        return record
    }

    /// Shrinks and compresses cover art, and picks its cloth color.
    nonisolated private static func pressCover(_ image: UIImage, maxHeight: CGFloat) -> (jpg: Data?, cloth: String?) {
        let small = scaled(image, maxHeight: maxHeight)
        return (small.jpegData(compressionQuality: 0.9), clothColor(from: small))
    }

    // MARK: - Covers

    private func originalCoverURL(for id: String) -> URL { folder(for: id).appendingPathComponent("cover-original.jpg") }

    func hasOriginalCover(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: originalCoverURL(for: id).path)
    }

    /// Puts a new cover on a book. The first cover the book came with is kept, to go back to.
    func setCover(_ image: UIImage, for id: String) async {
        let made = await Task.detached(priority: .userInitiated) {
            LibraryStore.pressCover(image, maxHeight: 2400)
        }.value
        guard let jpg = made.jpg, var record = book(id) else { return }
        try? FileManager.default.createDirectory(at: folder(for: id), withIntermediateDirectories: true)
        let current = coverURL(for: id)
        if record.hasCover, !hasOriginalCover(id), FileManager.default.fileExists(atPath: current.path) {
            try? FileManager.default.copyItem(at: current, to: originalCoverURL(for: id))
        }
        do { try jpg.write(to: current, options: .atomic) } catch { return }
        forgetCover(id)
        record.hasCover = true
        record.coverChecked = true
        record.clothHex = made.cloth ?? record.clothHex
        update(record)
        saveNow()
    }

    /// Goes back to the cover that came with the book.
    func restoreOriginalCover(_ id: String) async {
        guard hasOriginalCover(id), let data = try? Data(contentsOf: originalCoverURL(for: id)),
              let image = UIImage(data: data) else { return }
        await setCover(image, for: id)
    }

    /// Uses the drawn clothbound cover instead of any art.
    func useDrawnCover(_ id: String) {
        guard var record = book(id) else { return }
        let current = coverURL(for: id)
        if record.hasCover, !hasOriginalCover(id), FileManager.default.fileExists(atPath: current.path) {
            try? FileManager.default.copyItem(at: current, to: originalCoverURL(for: id))
        }
        try? FileManager.default.removeItem(at: current)
        forgetCover(id)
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
        // The file's real size, without decoding the picture.
        let currentHeight = book.hasCover ? (UIImage(contentsOfFile: coverURL(for: id).path)?.size.height ?? 0) : 0
        let result = await CoverFinder.best(title: book.title, author: book.author)
        // You may have picked a cover yourself while this was looking.
        guard var record = self.book(id), record.coverChecked != true else { return }
        switch result {
        case .offline:
            return   // couldn't look, so try again next time
        case .found(let image) where image.size.height > max(600, currentHeight * 1.25):
            await setCover(image, for: id)
        default:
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
           !data.isEmpty {
            if let saved = try? JSONDecoder().decode([BookRecord].self, from: data) {
                books = saved
            } else {
                // Never lose the library to one bad entry: keep a copy, then save every book that reads.
                try? data.write(to: root.appendingPathComponent("library-backup.json"))
                let items = (try? JSONSerialization.jsonObject(with: data)) as? [Any] ?? []
                books = items.compactMap { item -> BookRecord? in
                    guard JSONSerialization.isValidJSONObject(item),
                          let one = try? JSONSerialization.data(withJSONObject: item) else { return nil }
                    return try? JSONDecoder().decode(BookRecord.self, from: one)
                }
            }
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
        let work = DispatchWorkItem { [weak self] in self?.saveInBackground() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private let saveQueue = DispatchQueue(label: "duo.save", qos: .userInitiated)

    /// Writes the library before returning (used when the app is about to go away).
    func saveNow() {
        saveWork?.cancel()
        let books = self.books, url = libraryURL
        saveQueue.sync { LibraryStore.write(books, to: url) }
        writeWidgetSnapshot()
    }

    private func saveInBackground() {
        let books = self.books, url = libraryURL
        saveQueue.async { LibraryStore.write(books, to: url) }
        writeWidgetSnapshot()
    }

    nonisolated private static func write(_ books: [BookRecord], to url: URL) {
        if let data = try? JSONEncoder().encode(books) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: - Widgets

    private var lastSnapshotKey = ""
    private var lastWidgetCover = ""

    func writeWidgetSnapshot() {
        guard let book = current else { return }
        let stats = ReadingClock.stats()
        let snapshot = ReadingSnapshot(
            bookID: book.id, title: book.title, author: book.author, pct: book.progress,
            minutesLeft: book.minutesLeft, todayMinutes: stats.today, goal: stats.goal, streak: stats.streak,
            clothHex: book.clothHex, foilHex: "#d6b06b", hasCover: book.hasCover, updated: Date()
        )
        snapshot.save()
        let key = "\(book.id)|\(Int(book.progress * 100))|\(stats.today)|\(book.hasCover)|\(book.clothHex)"
        if key != lastSnapshotKey {
            // Widgets get the small cover (they have little memory), and only when it changes.
            let coverKey = "\(book.id)|\(book.hasCover)|\(book.clothHex)"
            if coverKey != lastWidgetCover, let dest = DuoShared.coverURL {
                try? FileManager.default.removeItem(at: dest)
                if coverImage(for: book, size: .small) != nil {
                    try? FileManager.default.copyItem(at: smallCoverURL(for: book.id), to: dest)
                }
                lastWidgetCover = coverKey
            }
            lastSnapshotKey = key
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: - Helpers

    nonisolated static func scaled(_ image: UIImage, maxHeight: CGFloat) -> UIImage {
        guard image.size.height > maxHeight else { return image }
        let scale = maxHeight / image.size.height
        let size = CGSize(width: (image.size.width * scale).rounded(), height: maxHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// A deep cloth color taken from the cover art.
    nonisolated static func clothColor(from image: UIImage) -> String? {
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

    private static let lock = NSLock()

    private static func books(in file: String) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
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
