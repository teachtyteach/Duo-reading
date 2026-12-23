import SwiftUI
import PDFKit

/// An open book: what's on screen, the settings, and everything the controls need.
@MainActor
final class ReaderSession: ObservableObject {
    let store: LibraryStore
    let content: BookContent
    @Published var book: BookRecord
    @Published var style: ReaderStyle {
        didSet {
            guard style != oldValue else { return }
            style.save()
            pages?.restyle(layoutChanged: style.layoutKey != oldValue.layoutKey)
        }
    }
    @Published var showControls = true
    @Published var isBookmarked = false
    /// Whole-book page numbers once every chapter has been counted.
    @Published var chapterPageCounts: [Int?] = []
    @Published var leftPageNumber: Int?
    @Published var visibleChapter = 0
    /// The Duo is half-open and standing (like a laptop): show the listening stand.
    @Published var standing = false
    /// Held half-open like a paperback (two pages, one on each half).
    @Published private(set) var paperback = false
    private var paperbackPending: DispatchWorkItem?
    private var paperbackRest: Double = 1

    weak var pages: BookPagesController?
    let narrator = Narrator()
    /// The real hinge, 0 closed … 1 flat, when the Duo reports it. Nil when fully open or unknown.
    var hingeOpenness: Double?
    var wantsOpeningAnimation = true
    private var wasFullyOpen = true
    /// Folded, or just opening: the pages lie flat and still behind the cover, whatever the hinge does.
    private(set) var quiet = false
    var highlightColor: HighlightColor = .gold
    private var textCache: [Int: String] = [:]
    let pdfOutline: [(title: String, page: Int)]

    private var lastTurn = Date()
    /// Only time with the book actually open counts (not a book waiting behind the folded cover).
    private var isReading = false
    private var pendingStore: DispatchWorkItem?

    private func countTime() {
        let now = Date()
        if isReading || narrator.isPlaying { ReadingClock.add(seconds: min(180, now.timeIntervalSince(lastTurn))) }
        lastTurn = now
    }

    /// Hands the new place to the library shortly after a turn, so the turn itself stays smooth.
    private func storeSoon() {
        pendingStore?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.store.updateReading(self.book)
        }
        pendingStore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func storeNow() {
        pendingStore?.cancel()
        pendingStore = nil
        store.updateReading(book)
    }
    private var countGeneration = 0

    /// `markOpened` is false when the book is only being made ready behind the folded cover.
    init(book: BookRecord, store: LibraryStore, content loaded: BookContent, markOpened: Bool = true) {
        var outline: [(title: String, page: Int)] = []
        if case .pdf(let doc) = loaded, let root = doc.outlineRoot {
            for i in 0..<root.numberOfChildren {
                guard let item = root.child(at: i), let page = item.destination?.page else { continue }
                outline.append((title: item.label ?? "Section \(i + 1)", page: doc.index(for: page)))
            }
        }
        var opened = book
        if markOpened { opened.lastOpened = Date() }
        self.book = opened
        self.store = store
        self.content = loaded
        self.style = ReaderStyle.load()
        self.pdfOutline = outline
        self.visibleChapter = book.position.chapter
        self.isReading = markOpened
        narrator.session = self
        if markOpened {
            store.select(book.id)
            store.updateReading(opened)
        }
    }

    /// The prepared book is now actually being read.
    func markOpened() {
        isReading = true
        lastTurn = Date()
        book.lastOpened = lastTurn
        store.select(book.id)
        store.updateReading(book)
    }

    var isPDF: Bool { if case .pdf = content { return true }; return false }

    var chapters: [ChapterContent] {
        if case .chapters(let c) = content { return c }
        return []
    }

    var chapterCount: Int {
        switch content {
        case .chapters(let c): return c.count
        case .pdf: return 1
        }
    }

    var accent: UIColor { style.theme.accent(for: book.clothHex) }

    var totalPages: Int? {
        guard !chapterPageCounts.isEmpty, chapterPageCounts.allSatisfy({ $0 != nil }) else { return nil }
        return chapterPageCounts.reduce(0) { $0 + ($1 ?? 0) }
    }

    /// Whole-book page number for a page in a chapter, when known.
    func pageNumber(chapter: Int, page: Int) -> Int? {
        guard chapter < chapterPageCounts.count else { return nil }
        var sum = 0
        for c in 0..<chapter {
            guard let n = chapterPageCounts[c] else { return nil }
            sum += n
        }
        return sum + page + 1
    }

    var chapterLabel: String {
        if isPDF {
            let page = book.position.offset
            return pdfOutline.last(where: { $0.page <= page })?.title ?? book.title
        }
        let c = visibleChapter
        guard chapters.indices.contains(c) else { return book.title }
        let ch = chapters[c]
        let title = Roman.isNumeralLike(ch.title) ? "" : ch.title
        if ch.numeral.isEmpty { return title.isEmpty ? "Chapter \(c + 1)" : title }
        return title.isEmpty ? "Chapter \(ch.numeral)" : "\(ch.numeral) · \(title)"
    }

    var pageLabel: String {
        if isPDF, case .pdf(let doc) = content {
            return "\(book.position.offset + 1) of \(doc.pageCount)"
        }
        if let left = leftPageNumber, let total = totalPages {
            return pages?.spread == true ? "\(left)–\(min(total, left + 1)) of \(total)" : "\(left) of \(total)"
        }
        return "\(Int((book.progress * 100).rounded()))%"
    }

    // MARK: - Landing on a page

    func didLand(chapter: Int, page: Int, startOffset: Int, endOffset: Int, atEnd: Bool) {
        countTime()
        var b = book
        b.position = ReadingPosition(chapter: chapter, offset: startOffset)
        b.progress = atEnd ? 1 : progress(for: b.position)
        if b.progress > 0.985 { b.finished = true }
        // Getting a book ready behind the cover doesn't count as opening it.
        let reading = isReading || narrator.isActive
        if reading { b.lastOpened = lastTurn }
        let number = pageNumber(chapter: chapter, page: page)
        b.pageNumber = number
        book = b
        if visibleChapter != chapter { visibleChapter = chapter }
        if leftPageNumber != number { leftPageNumber = number }
        let marked = b.bookmarks.contains { m in
            m.position.chapter == chapter && m.position.offset >= startOffset && m.position.offset < max(endOffset, startOffset + 1)
        }
        if isBookmarked != marked { isBookmarked = marked }
        if reading { storeSoon() }
    }

    func progress(for p: ReadingPosition) -> Double {
        if case .pdf(let doc) = content {
            return doc.pageCount > 1 ? Double(p.offset) / Double(doc.pageCount - 1) : 0
        }
        let weights = book.chapterWeights
        guard !weights.isEmpty else { return 0 }
        let before = weights.prefix(min(p.chapter, weights.count)).reduce(0, +)
        let here = p.chapter < weights.count ? min(p.offset, weights[p.chapter]) : 0
        return min(1, Double(before + here) / Double(book.totalCharacters))
    }

    /// The reading position at a fraction of the way through the book.
    func position(at fraction: Double) -> (chapter: Int, page: Int?, offset: Int) {
        let f = min(1, max(0, fraction))
        if case .pdf(let doc) = content {
            let page = Int((f * Double(max(0, doc.pageCount - 1))).rounded())
            return (0, page, page)
        }
        if let total = totalPages {
            var target = Int(f * Double(max(0, total - 1)))
            for (c, n) in chapterPageCounts.enumerated() {
                let count = n ?? 0
                if target < count { return (c, target, 0) }
                target -= count
            }
        }
        var target = Int(f * Double(book.totalCharacters))
        for (c, w) in book.chapterWeights.enumerated() {
            if target < w { return (c, nil, target) }
            target -= w
        }
        return (max(0, chapterCount - 1), nil, 0)
    }

    // MARK: - Bookmarks and highlights

    func toggleBookmark() {
        guard let visible = pages?.visibleRange() else { return }
        if isBookmarked {
            book.bookmarks.removeAll { b in
                b.position.chapter == visible.chapter && b.position.offset >= visible.start && b.position.offset < max(visible.end, visible.start + 1)
            }
            isBookmarked = false
        } else {
            book.bookmarks.append(Bookmark(position: ReadingPosition(chapter: visible.chapter, offset: visible.start),
                                           snippet: snippet(chapter: visible.chapter, offset: visible.start)))
            isBookmarked = true
        }
        storeNow()
        pages?.refreshDecorations()
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    func snippet(chapter: Int, offset: Int) -> String {
        if isPDF { return "Page \(offset + 1)" }
        guard let text = pages?.plainText(chapter: chapter) as NSString? else { return "" }
        let start = min(max(0, offset), text.length)
        let length = min(140, text.length - start)
        return text.substring(with: NSRange(location: start, length: length))
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func addHighlight(chapter: Int, range: NSRange, text: String, color: HighlightColor) {
        // Merge with any highlight it overlaps.
        var merged = range
        book.highlights.removeAll { h in
            guard h.chapter == chapter, NSIntersectionRange(h.range, range).length > 0 || NSMaxRange(h.range) == range.location || NSMaxRange(range) == h.location else { return false }
            merged = NSUnionRange(merged, h.range)
            return true
        }
        let fullText = (pages?.plainText(chapter: chapter) as NSString?)?.substring(with: merged) ?? text
        book.highlights.append(Highlight(chapter: chapter, location: merged.location, length: merged.length,
                                         text: fullText.trimmingCharacters(in: .whitespacesAndNewlines), color: color))
        highlightColor = color
        storeNow()
        pages?.reapplyHighlights(chapter: chapter)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func removeHighlights(chapter: Int, touching range: NSRange) {
        book.highlights.removeAll { $0.chapter == chapter && NSIntersectionRange($0.range, NSRange(location: range.location, length: max(1, range.length))).length > 0 }
        storeNow()
        pages?.reapplyHighlights(chapter: chapter)
    }

    func highlights(in chapter: Int) -> [Highlight] {
        book.highlights.filter { $0.chapter == chapter }
    }

    // MARK: - Moving around

    func go(to position: ReadingPosition) {
        pages?.jump(chapter: position.chapter, page: nil, offset: position.offset)
    }

    func scrub(to fraction: Double) {
        let p = position(at: fraction)
        pages?.jump(chapter: p.chapter, page: p.page, offset: p.offset)
    }

    /// The app went to the background: count the time and save, but keep the book open.
    func pause() {
        countTime()
        isReading = false
        storeNow()
        store.saveNow()
    }

    /// Back from the background with the pages showing.
    func resume() {
        guard pages != nil else { return }
        isReading = true
        lastTurn = Date()
    }

    func goQuiet() {
        quiet = true
        wantsOpeningAnimation = false
        paperbackPending?.cancel()
        paperbackPending = nil
        paperback = false
        standing = false
        pages?.park()
    }

    /// The Duo has finished opening. If it's being held partway, the pages ease into that bend.
    func wake(openness: Double?) {
        quiet = false
        hingeOpenness = openness
        wasFullyOpen = openness == nil
        guard let openness else { return }
        pages?.animateOpenness(to: CGFloat(openness), duration: 0.5)
        updatePaperback(openness: openness, fullyOpen: false)
        let stand = openness > 0.3 && openness < 0.85
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { standing = stand }
    }

    /// The Duo's hinge moved. Pages bow and darken as it folds and flatten as it opens.
    func hingeMoved(openness: Double, fullyOpen: Bool) {
        hingeOpenness = fullyOpen ? nil : openness
        guard !quiet else { return }
        updatePaperback(openness: openness, fullyOpen: fullyOpen)
        let stand = !fullyOpen && openness > 0.3 && openness < 0.85
        if stand != standing { withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { standing = stand } }
        if !fullyOpen {
            if !paperback { pages?.setOpenness(CGFloat(openness)) }
        } else if !wasFullyOpen {
            pages?.setOpenness(1)
        }
        if fullyOpen && !wasFullyOpen {
            // Settled flat: a soft landing, and the paper gives a little.
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.7)
            pages?.settleBounce()
            FoldFeel.shared.settledOpen()
        } else if !fullyOpen && wasFullyOpen {
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.4)
            if showControls { withAnimation(.easeOut(duration: 0.2)) { showControls = false } }
        }
        wasFullyOpen = fullyOpen
    }

    /// Settles into paperback reading after the Duo has been held half-open for a moment,
    /// and leaves it when opened flat or folded further.
    private func updatePaperback(openness: Double, fullyOpen: Bool) {
        let enabled = UserDefaults.standard.object(forKey: "paperbackMode") as? Bool ?? true
        let spread = pages?.spread ?? false
        if paperback {
            if fullyOpen || openness < 0.38 || openness > 0.93 || !enabled || !spread {
                paperback = false
                // The pages ease from flat back into following the hinge.
            }
            return
        }
        let inRange = !fullyOpen && openness >= 0.45 && openness <= 0.88 && enabled && spread
        if inRange {
            // Only once the Duo is held still: moving it starts the wait again.
            if paperbackPending != nil, abs(openness - paperbackRest) < 0.012 { return }
            paperbackPending?.cancel()
            paperbackRest = openness
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.paperbackPending = nil
                guard let current = self.hingeOpenness, current >= 0.42, current <= 0.9 else { return }
                self.paperback = true
                withAnimation(.easeOut(duration: 0.2)) { self.showControls = false }
                self.pages?.animateOpenness(to: 1, duration: 0.35)
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
            }
            paperbackPending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        } else {
            paperbackPending?.cancel()
            paperbackPending = nil
        }
    }

    /// The full text of a chapter, exactly as laid out (so positions line up).
    func chapterText(_ chapter: Int) -> String {
        if let cached = textCache[chapter] { return cached }
        let text = pages?.plainText(chapter: chapter)
            ?? Typesetter(style: style, accent: accent, textHeight: 600).build(chapters[chapter]).text.string
        textCache[chapter] = text
        return text
    }

    /// The narrator moved on to a new paragraph. With the phone folded there are no pages
    /// to turn, so keep the place here.
    func narratorReached(chapter: Int, offset: Int) {
        guard pages == nil else { return }
        countTime()
        visibleChapter = chapter
        book.position = ReadingPosition(chapter: chapter, offset: offset)
        book.progress = progress(for: book.position)
        book.lastOpened = Date()
        storeNow()
    }

    func close() {
        // A book that was only made ready behind the cover has nothing to save.
        let used = isReading || narrator.isActive
        narrator.stop()
        countTime()
        isReading = false
        paperbackPending?.cancel()
        countGeneration += 1
        guard used || pendingStore != nil else { return }
        storeNow()
        store.saveNow()
    }

    // MARK: - Counting pages in the background

    func countAllPages(geometry: PageGeometry, spread: Bool) {
        countGeneration += 1
        let generation = countGeneration
        // Bump "p4" when the layout rules change, so old counts are thrown away.
        let system = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let key = "p4|\(system)|\(style.layoutKey)|\(Int(geometry.textSize.width))x\(Int(geometry.textSize.height))|\(spread)"
        if isPDF, case .pdf(let doc) = content {
            chapterPageCounts = [spread && doc.pageCount % 2 == 1 ? doc.pageCount + 1 : doc.pageCount]
            return
        }
        if book.pagesStyleKey == key, let saved = book.chapterPages, saved.count == chapterCount {
            // Counted before at this size: page numbers are ready at once.
            finishCount(saved, key: key)
            return
        }
        chapterPageCounts = Array(repeating: nil, count: chapterCount)
        let chapters = self.chapters
        let style = self.style
        let accent = self.accent
        let size = geometry.textSize
        Task.detached(priority: .utility) { [weak self] in
            let setter = Typesetter(style: style, accent: accent, textHeight: size.height, textWidth: size.width, spread: spread)
            var counts: [Int] = []
            for ch in chapters {
                let stillCurrent = await MainActor.run { () -> Bool in self?.countGeneration == generation }
                if !stillCurrent { return }
                counts.append(autoreleasepool {
                    ChapterLayout.countPages(chapter: setter.build(ch), size: size, padToEven: spread)
                })
            }
            let result = counts
            await MainActor.run {
                guard let self, self.countGeneration == generation else { return }
                self.finishCount(result, key: key)
            }
        }
    }

    private func finishCount(_ counts: [Int], key: String) {
        chapterPageCounts = counts
        var b = book
        b.totalPages = totalPages
        b.pagesStyleKey = key
        b.chapterPages = counts
        if let v = pages?.visibleRange() {
            leftPageNumber = pageNumber(chapter: v.chapter, page: v.page)
            b.pageNumber = leftPageNumber
        }
        book = b
        storeSoon()
        pages?.refreshDecorations()
    }
}
