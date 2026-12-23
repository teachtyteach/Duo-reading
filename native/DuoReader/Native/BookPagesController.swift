import UIKit
import PDFKit
import SwiftUI

/// Shows the book as real pages, two at a time when the Duo is open. Pages turn on the
/// spine like paper: they lift, catch the light, and cast a shadow on the page below.
final class BookPagesController: UIViewController, UIGestureRecognizerDelegate, UITextViewDelegate {
    weak var session: ReaderSession?
    let spread: Bool

    /// The pages lying open right now: [left, right] in a spread, or one page.
    private var visible: [PageViewController] = []
    private let stage = UIView()
    private var pan: UIPanGestureRecognizer?
    private var flip: Flip?
    private var displayLink: CADisplayLink?
    private(set) var openness: CGFloat = 1
    private var opennessLink: CADisplayLink?
    /// Where the hinge is. The pages glide after it, so uneven hinge readings don't show.
    private var hingeTarget: CGFloat?
    private var opennessAnim: (curve: (Double) -> CGFloat, start: CFTimeInterval, duration: Double, done: (() -> Void)?)?
    private var geometry: PageGeometry?
    private var layouts: [Int: ChapterLayout] = [:]
    private var pageCache: [PageKey: PageViewController] = [:]
    private var builtSize: CGSize = .zero
    private var safeTop: CGFloat = 0
    /// The pages are laid out and showing.
    var isReady: Bool { !visible.isEmpty }
    private var builtStyleKey = ""
    /// The exact place you turned to. Changing the text size keeps coming back to it, so your
    /// place doesn't creep backward a little with every change.
    private var anchor: (Int, Int)?

    // Neighboring chapters are laid out in the background, before you reach them.
    private let layoutQueue = DispatchQueue(label: "duo.layout", qos: .userInitiated)
    private var preparing: Set<Int> = []
    private var layoutGeneration = 0
    private var warmWork: DispatchWorkItem?
    private var landedWork: DispatchWorkItem?
    /// Each page's text as a finished picture. Pages turn as pictures (cheap to move); the real,
    /// selectable text takes over once you've settled on a page.
    private var inkCache: [PageKey: UIImage] = [:]
    private var goingForward = true
    private var lastTurn: CFTimeInterval = 0
    private let softTap = UIImpactFeedbackGenerator(style: .soft)
    private let pageTick = UISelectionFeedbackGenerator()

    struct PageKey: Hashable { let chapter: Int; let page: Int }

    init(session: ReaderSession, spread: Bool) {
        self.session = session
        self.spread = spread
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = session?.style.theme.paper
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        stage.frame = view.bounds       // sized in viewDidLayoutSubviews
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / 2200
        stage.layer.sublayerTransform = perspective
        view.addSubview(stage)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        self.pan = pan
        session?.pages = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var size = view.bounds.size
        guard size.width > 50, size.height > 50 else { return }
        if InnerScreen.isFolded(size) {
            // Behind the cover: stay laid out for the inner screen, so unfolding has nothing to build.
            size = InnerScreen.size
            safeTop = InnerScreen.safeTop
        } else {
            safeTop = view.safeAreaInsets.top
            if session?.showControls != true { InnerScreen.remember(size, safeTop: safeTop) }
        }
        stage.frame = CGRect(origin: .zero, size: size)
        if size != builtSize {
            builtSize = size
            rebuild()
        }
    }

    // MARK: - Building

    private func rebuild() {
        guard let session else { return }
        cancelFlip()
        let keep = anchor ?? currentPosition() ?? (session.book.position.chapter, session.book.position.offset)
        geometry = PageGeometry.make(container: builtSize, spread: spread, margin: session.style.margin,
                                     safeTop: safeTop)
        builtStyleKey = session.style.layoutKey
        dropLayouts()
        view.backgroundColor = session.style.theme.paper

        visible.forEach { $0.view.removeFromSuperview() }
        visible = []

        if session.quiet && !session.isPDF {
            // Behind the cover: lay the chapter out in the background, so nothing on screen stalls.
            anchor = keep
            buildQuietly(keep)
            return
        }
        show(chapter: keep.0, page: nil, offset: keep.1)
        anchor = keep
        if let geometry { session.countAllPages(geometry: geometry, spread: spread) }

        // Opening: the pages start bowed into the spine and settle flat.
        if session.quiet {
            applyOpenness(1)
        } else if session.hingeOpenness == nil && session.wantsOpeningAnimation {
            session.wantsOpeningAnimation = false
            applyOpenness(0.45)
            animateOpenness(to: 1, duration: 0.75) {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.5)
                FoldFeel.shared.settledOpen()
            }
        } else if let hinge = session.hingeOpenness {
            session.wantsOpeningAnimation = false
            applyOpenness(session.paperback ? 1 : CGFloat(hinge))
        }
    }

    private func buildQuietly(_ place: (Int, Int)) {
        guard let session, let geometry else { return }
        let c = min(max(0, place.0), max(0, session.chapterCount - 1))
        guard c < session.chapters.count else { return }
        let generation = layoutGeneration
        let setter = Typesetter(style: session.style, accent: session.accent, textHeight: geometry.textSize.height,
                                textWidth: geometry.textSize.width, spread: spread)
        let content = session.chapters[c], highlights = session.highlights(in: c)
        let size = geometry.textSize, pad = spread
        layoutQueue.async { [weak self] in
            let made = ChapterLayout(chapter: setter.build(content, highlights: highlights), size: size, padToEven: pad)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.layoutGeneration == generation, self.visible.isEmpty else { return }
                if self.layouts[c] == nil { self.layouts[c] = made }
                self.applyOpenness(1)
                self.show(chapter: place.0, page: nil, offset: place.1)
                self.anchor = place
                if let geometry = self.geometry { self.session?.countAllPages(geometry: geometry, spread: self.spread) }
            }
        }
    }

    /// Folding shut: the pages go flat and still, ready for the next time it opens.
    func park() {
        cancelFlip()
        clearSelection()
        opennessAnim = nil
        hingeTarget = nil
        stopOpennessLink()
        applyOpenness(1)
    }

    /// Settings changed. Pages only need laying out again if the text size or shape changed.
    func restyle(layoutChanged: Bool) {
        guard let session else { return }
        if layoutChanged || session.style.layoutKey != builtStyleKey {
            rebuild()
            return
        }
        // Colors only: rebuild the text in place.
        cancelFlip()
        let keep = anchor ?? currentPosition() ?? (session.book.position.chapter, session.book.position.offset)
        dropLayouts()
        view.backgroundColor = session.style.theme.paper
        show(chapter: keep.0, page: nil, offset: keep.1)
        anchor = keep
    }

    private func dropLayouts() {
        layoutGeneration += 1
        preparing = []
        layouts = [:]
        pageCache = [:]
        inkCache = [:]
        spoken = nil
    }

    /// Lays out a chapter in the background so turning into it doesn't stutter.
    private func prepare(_ chapter: Int) {
        guard let session, let geometry, !session.isPDF, chapter >= 0, chapter < session.chapterCount,
              layouts[chapter] == nil, !preparing.contains(chapter) else { return }
        preparing.insert(chapter)
        let generation = layoutGeneration
        let setter = Typesetter(style: session.style, accent: session.accent, textHeight: geometry.textSize.height,
                                textWidth: geometry.textSize.width, spread: spread)
        let content = session.chapters[chapter]
        let highlights = session.highlights(in: chapter)
        let size = geometry.textSize, pad = spread
        layoutQueue.async { [weak self] in
            let made = ChapterLayout(chapter: setter.build(content, highlights: highlights), size: size, padToEven: pad)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.layoutGeneration == generation else { return }
                self.preparing.remove(chapter)
                guard self.layouts[chapter] == nil, let here = self.visible.first?.key.chapter, abs(here - chapter) <= 2 else { return }
                self.layouts[chapter] = made
                if self.session?.highlights(in: chapter) != highlights { self.reapplyHighlights(chapter: chapter) }
                self.warmNeighbors()
            }
        }
    }

    /// The next and previous pages that are already laid out (never forces a layout).
    private func peek(after key: PageKey) -> PageKey? {
        guard let session else { return nil }
        if session.isPDF { return self.key(after: key) }
        guard let l = layouts[key.chapter] else { return nil }
        if key.page + 1 < l.pageCount { return PageKey(chapter: key.chapter, page: key.page + 1) }
        return layouts[key.chapter + 1] == nil ? nil : PageKey(chapter: key.chapter + 1, page: 0)
    }

    private func peek(before key: PageKey) -> PageKey? {
        guard let session else { return nil }
        if session.isPDF { return self.key(before: key) }
        if key.page > 0 { return PageKey(chapter: key.chapter, page: key.page - 1) }
        guard let l = layouts[key.chapter - 1] else { return nil }
        return PageKey(chapter: key.chapter - 1, page: l.pageCount - 1)
    }

    /// Shortly after a turn, gets the pages around you ready, one small step at a time.
    private func warmNeighbors(after delay: Double = 0.1) {
        warmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.warmNext() }
        warmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func warmNext() {
        guard flip == nil, let first = visible.first, let last = visible.last else { return }
        // Two turns ahead the way you're going, one the other way.
        let turn = spread ? 2 : 1
        var after: [PageKey] = [], before: [PageKey] = []
        var k = last.key
        for _ in 0..<(goingForward ? turn * 2 : turn) {
            guard let n = peek(after: k) else { break }
            after.append(n); k = n
        }
        k = first.key
        for _ in 0..<(goingForward ? turn : turn * 2) {
            guard let n = peek(before: k) else { break }
            before.append(n); k = n
        }
        let wanted = goingForward ? after + before : before + after
        if let next = wanted.first(where: { pageCache[$0] == nil }) {
            pageController(next)?.warm(size: slot(0).size)
        } else if let page = visible.first(where: { !$0.isLive }) {
            page.goLive()
        } else {
            for vc in pageCache.values where vc.through == nil {
                if let back = backKey(vc.key) { vc.through = inkCache[back] }
            }
            trimCache()
            return
        }
        warmNeighbors(after: 0.02)
    }

    /// Lets go of pages you've moved away from. (They used to pile up for the whole chapter.)
    private func trimCache() {
        guard let first = visible.first else { return }
        let chapter = first.key.chapter, page = first.key.page
        let before = layouts[chapter - 1]?.pageCount ?? 0
        let showing = visible.map(\.key)
        for key in Array(pageCache.keys) where !showing.contains(key) {
            let near: Bool
            switch key.chapter - chapter {
            case 0: near = abs(key.page - page) <= 6
            case 1: near = key.page <= 3
            case -1: near = key.page >= before - 4
            default: near = false
            }
            if !near { pageCache[key] = nil }
        }
        for key in Array(inkCache.keys) where pageCache[key] == nil { inkCache[key] = nil }
        for key in Array(layouts.keys) where abs(key - chapter) > 2 { layouts[key] = nil }
    }

    func layout(_ chapter: Int) -> ChapterLayout? {
        guard let session, let geometry, chapter >= 0, chapter < session.chapterCount, !session.isPDF else { return nil }
        if let l = layouts[chapter] { return l }
        let setter = Typesetter(style: session.style, accent: session.accent, textHeight: geometry.textSize.height,
                                textWidth: geometry.textSize.width, spread: spread)
        let typeset = setter.build(session.chapters[chapter], highlights: session.highlights(in: chapter))
        let l = ChapterLayout(chapter: typeset, size: geometry.textSize, padToEven: spread)
        layouts[chapter] = l
        // Keep memory small: drop chapters far away.
        for key in layouts.keys where abs(key - chapter) > 2 {
            layouts[key] = nil
            pageCache = pageCache.filter { $0.key.chapter != key }
        }
        return l
    }

    private func pageCount(_ chapter: Int) -> Int {
        guard let session else { return 0 }
        if case .pdf(let doc) = session.content {
            return spread && doc.pageCount % 2 == 1 ? doc.pageCount + 1 : doc.pageCount
        }
        return layout(chapter)?.pageCount ?? 0
    }

    func plainText(chapter: Int) -> String? {
        layout(chapter)?.storage.string
    }

    // MARK: - Pages

    private func pageController(_ key: PageKey) -> PageViewController? {
        guard let session, let geometry else { return nil }
        if let cached = pageCache[key] { return cached }
        let left = spread ? key.page % 2 == 0 : false
        let vc = PageViewController(key: key, geometry: geometry, leftPage: left, spread: spread)
        vc.theme = session.style.theme
        if case .pdf(let doc) = session.content {
            vc.pdfPage = key.page < doc.pageCount ? doc.page(at: key.page) : nil
        } else if let l = layout(key.chapter), key.page < l.realPageCount {
            vc.container = l.containers[key.page]
            vc.layoutOwner = l
            vc.textDelegate = self
            if key.page == l.openingPage { vc.dropCap = l.dropCap }
            vc.ink = ink(key, l)
            // Faint ink from the other side of the leaf, as in a real book.
            if let back = backKey(key) { vc.through = inkCache[back] }
        }
        decorate(vc)
        vc.openness = openness
        pageCache[key] = vc
        return vc
    }

    private func decorate(_ vc: PageViewController) {
        guard let session else { return }
        let key = vc.key
        vc.theme = session.style.theme
        // No number on a title page or a blank one, as in print.
        let unnumbered = session.isPDF || (layout(key.chapter).map({ key.page < $0.openingPage || key.page >= $0.realPageCount }) ?? false)
        vc.folio = unnumbered ? nil : session.pageNumber(chapter: key.chapter, page: key.page).map(String.init)
        if session.isPDF {
            vc.runningHead = nil
        } else if layout(key.chapter).map({ key.page <= $0.openingPage || key.page >= $0.realPageCount }) ?? true {
            vc.runningHead = nil
        } else if vc.leftPage {
            vc.runningHead = session.book.title
        } else {
            vc.runningHead = session.chapters[key.chapter].title
        }
        // Ribbon on pages that hold a bookmark.
        if session.isPDF {
            vc.bookmarked = session.book.bookmarks.contains { $0.position.offset == key.page }
        } else if let l = layout(key.chapter), key.page < l.realPageCount {
            let start = l.start(of: key.page), end = l.end(of: key.page)
            vc.bookmarked = session.book.bookmarks.contains {
                $0.position.chapter == key.chapter && $0.position.offset >= start && $0.position.offset < max(end, start + 1)
            }
        } else {
            vc.bookmarked = false
        }
        vc.applyDecorations()
    }

    /// The page printed on the other side of this leaf.
    private func backKey(_ key: PageKey) -> PageKey? {
        guard spread else { return nil }
        let page = key.page % 2 == 0 ? key.page - 1 : key.page + 1
        return page >= 0 ? PageKey(chapter: key.chapter, page: page) : nil
    }

    /// One page's text as a picture.
    private func ink(_ key: PageKey, _ l: ChapterLayout) -> UIImage? {
        if let done = inkCache[key] { return done }
        guard let geometry, key.page < l.realPageCount else { return nil }
        let glyphs = l.manager.glyphRange(for: l.containers[key.page])
        guard glyphs.length > 0 else { return nil }
        let pad = PageViewController.inkPad
        let size = CGSize(width: geometry.textSize.width + pad * 2, height: geometry.textSize.height + pad * 2)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = UIScreen.main.scale
        format.preferredRange = .standard
        let cap = key.page == l.openingPage ? l.dropCap : nil
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let origin = CGPoint(x: pad, y: pad)
            l.manager.drawBackground(forGlyphRange: glyphs, at: origin)
            l.manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
            if let cap {
                (cap.letter as NSString).draw(at: CGPoint(x: cap.origin.x + pad, y: cap.origin.y + pad),
                                              withAttributes: [.font: cap.font, .foregroundColor: cap.color])
            }
        }
        inkCache[key] = image
        return image
    }

    // MARK: - Narrator

    private var spoken: (chapter: Int, runs: [(NSRange, UIColor)])?

    /// Lights up the word being read aloud, and turns the page when the voice gets there.
    func showSpoken(chapter: Int, range: NSRange?) {
        if let old = spoken, let l = layouts[old.chapter] {
            for (r, color) in old.runs where NSMaxRange(r) <= l.storage.length {
                l.storage.addAttribute(.foregroundColor, value: color, range: r)
            }
        }
        spoken = nil
        guard let session, let range, let l = layout(chapter), range.length > 0, NSMaxRange(range) <= l.storage.length else { return }
        var runs: [(NSRange, UIColor)] = []
        l.storage.enumerateAttribute(.foregroundColor, in: range, options: []) { value, r, _ in
            let color = value as? UIColor ?? session.style.theme.ink
            if color.cgColor.alpha > 0.01 { runs.append((r, color)) }   // leave hidden letters hidden
        }
        for (r, _) in runs { l.storage.addAttribute(.foregroundColor, value: session.accent, range: r) }
        spoken = (chapter, runs)

        guard !isTurning, let visible = visibleRange() else { return }
        if chapter == visible.chapter, range.location >= visible.end {
            turn(forward: true)
        } else if chapter != visible.chapter {
            jump(chapter: chapter, page: nil, offset: range.location)
        }
    }

    // MARK: - The fold

    /// Follows the hinge directly.
    func setOpenness(_ value: CGFloat) {
        opennessAnim = nil
        hingeTarget = max(0, min(1, value))
        startOpennessLink()
    }

    /// Eases the pages open or closed (when the hinge isn't driving it).
    func animateOpenness(to target: CGFloat, duration: Double, done: (() -> Void)? = nil) {
        let from = openness
        run(duration: duration, done: done) { t in
            from + (target - from) * CGFloat(1 - pow(1 - t, 3))
        }
    }

    /// Bends the pages partway and back, to try the fold settings without folding.
    func previewFold() {
        run(duration: 1.8, done: nil) { t in
            1 - CGFloat(0.6 * sin(t * .pi))
        }
    }

    /// The paper settling once the Duo lies flat: a small give, then still.
    func settleBounce() {
        let gap = Double(1 - openness)      // start from wherever the pages are now
        run(duration: 0.7, done: nil) { t in
            1 - CGFloat(gap * exp(-t * 12) + 0.07 * exp(-t * 6) * abs(sin(t * 13)))
        }
    }

    private func run(duration: Double, done: (() -> Void)?, curve: @escaping (Double) -> CGFloat) {
        hingeTarget = nil
        opennessAnim = (curve, CACurrentMediaTime(), duration, done)
        startOpennessLink()
    }

    private func startOpennessLink() {
        guard opennessLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(opennessStep(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        opennessLink = link
    }

    private func stopOpennessLink() {
        opennessLink?.invalidate()
        opennessLink = nil
    }

    @objc private func opennessStep(_ link: CADisplayLink) {
        if let a = opennessAnim {
            let t = min(1, (CACurrentMediaTime() - a.start) / max(0.01, a.duration))
            applyOpenness(t >= 1 ? a.curve(1) : a.curve(t))
            if t >= 1 {
                opennessAnim = nil
                stopOpennessLink()
                a.done?()
            }
        } else if let target = hingeTarget {
            let dt = max(1.0 / 240, min(1.0 / 30, link.targetTimestamp - link.timestamp))
            let gap = target - openness
            if abs(gap) < 0.002 {
                applyOpenness(target)
                hingeTarget = nil
                stopOpennessLink()
            } else {
                applyOpenness(openness + gap * CGFloat(1 - exp(-dt * 30)))
            }
        } else {
            stopOpennessLink()
        }
    }

    private func applyOpenness(_ value: CGFloat) {
        openness = max(0, min(1, value))
        for vc in pageCache.values where vc.openness != openness { vc.openness = openness }
        for vc in visible where vc.openness != openness { vc.openness = openness }
    }

    func refreshDecorations() {
        pageCache.values.forEach(decorate)
    }

    func reapplyHighlights(chapter: Int) {
        guard let session, let l = layouts[chapter] else { return }
        let storage = l.storage
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: all)
        storage.removeAttribute(.duoHighlight, range: all)
        let setter = Typesetter(style: session.style, accent: session.accent, textHeight: geometry?.textSize.height ?? 600)
        setter.applyHighlights(session.highlights(in: chapter), to: storage)
        storage.endEditing()
        // The pictures of this chapter's pages are out of date now.
        for key in Array(inkCache.keys) where key.chapter == chapter { inkCache[key] = nil }
        let showing = visible.map(\.key)
        for key in Array(pageCache.keys) where key.chapter == chapter && !showing.contains(key) { pageCache[key] = nil }
        for vc in visible where vc.key.chapter == chapter && !vc.isLive { vc.ink = ink(vc.key, l) }
        warmNeighbors()
    }

    private func key(after key: PageKey) -> PageKey? {
        if key.page + 1 < pageCount(key.chapter) { return PageKey(chapter: key.chapter, page: key.page + 1) }
        guard let session, key.chapter + 1 < session.chapterCount else { return nil }
        return PageKey(chapter: key.chapter + 1, page: 0)
    }

    private func key(before key: PageKey) -> PageKey? {
        if key.page > 0 { return PageKey(chapter: key.chapter, page: key.page - 1) }
        guard key.chapter > 0 else { return nil }
        let n = pageCount(key.chapter - 1)
        return n > 0 ? PageKey(chapter: key.chapter - 1, page: n - 1) : nil
    }

    // MARK: - Moving

    private var isTurning: Bool { flip != nil }

    /// Shows the spread (or page) that holds a chapter position, without animation.
    private func show(chapter: Int, page: Int?, offset: Int) {
        guard let session, geometry != nil else { return }
        cancelFlip()
        let c = min(max(0, chapter), max(0, session.chapterCount - 1))
        var p: Int
        if let page {
            p = page
        } else if session.isPDF {
            p = offset
        } else {
            p = layout(c)?.page(containing: offset) ?? 0
        }
        p = min(max(0, p), max(0, pageCount(c) - 1))
        if spread { p -= p % 2 }
        guard let first = pageController(PageKey(chapter: c, page: p)) else { return }
        var pages = [first]
        if spread {
            guard let second = key(after: first.key).flatMap({ pageController($0) }) else { return }
            pages.append(second)
        }
        lay(pages)
        landed()
    }

    func jump(chapter: Int, page: Int?, offset: Int) {
        show(chapter: chapter, page: page, offset: offset)
    }

    /// Puts pages flat on the table.
    private func lay(_ pages: [PageViewController]) {
        for old in visible where !pages.contains(where: { $0 === old }) { old.view.removeFromSuperview() }
        for (i, vc) in pages.enumerated() {
            place(vc, in: stage, frame: slot(i))
            vc.dim = 0
            if openness < 1 { vc.openness = openness }   // bend a page that arrives while half-open
        }
        visible = pages
    }

    private func slot(_ index: Int) -> CGRect {
        let b = stage.bounds
        guard spread else { return b }
        let half = (b.width / 2).rounded(.down)
        return index == 0 ? CGRect(x: 0, y: 0, width: half, height: b.height)
                          : CGRect(x: half, y: 0, width: b.width - half, height: b.height)
    }

    private func place(_ vc: PageViewController, in parent: UIView, frame: CGRect, mirrored: Bool = false) {
        let v = vc.view!
        if v.superview !== parent {
            v.removeFromSuperview()
            parent.addSubview(v)
        }
        v.transform = .identity
        v.frame = frame
        if mirrored { v.transform = CGAffineTransform(scaleX: -1, y: 1) }
        v.isHidden = false
    }

    // MARK: - Turning a page

    /// One leaf being turned. `progress` 0 = lying on the right, 1 = lying on the left.
    private final class Flip {
        let forward: Bool
        let leaf: UIView
        let front: PageViewController
        let back: PageViewController?
        let blankBack: UIView
        let frontShade = UIView()
        let backShade = UIView()
        let sheen = CAGradientLayer()
        let target: [PageViewController]
        let original: [PageViewController]
        var progress: CGFloat
        var goal: CGFloat?
        var lastTick: CGFloat

        init(forward: Bool, leaf: UIView, front: PageViewController, back: PageViewController?, blankBack: UIView,
             target: [PageViewController], original: [PageViewController], progress: CGFloat) {
            self.forward = forward
            self.leaf = leaf
            self.front = front
            self.back = back
            self.blankBack = blankBack
            self.target = target
            self.original = original
            self.progress = progress
            self.lastTick = progress
        }
    }

    /// Sets up a turn: the leaf, and the pages that will show underneath.
    private func beginFlip(forward: Bool) -> Bool {
        guard flip == nil, let session, !visible.isEmpty else { return false }
        clearSelection()
        let b = stage.bounds
        let pageWidth = spread ? b.width - (b.width / 2).rounded(.down) : b.width
        let spineX = spread ? (b.width / 2).rounded(.down) : 0

        var front: PageViewController
        var back: PageViewController?
        var target: [PageViewController]
        let original = visible

        if spread {
            if forward {
                guard let k1 = key(after: visible[1].key), let nl = pageController(k1),
                      let k2 = key(after: k1), let nr = pageController(k2) else { return false }
                front = visible[1]; back = nl; target = [nl, nr]
                place(nr, in: stage, frame: slot(1))
                stage.insertSubview(nr.view, belowSubview: visible[1].view)
            } else {
                guard let k1 = key(before: visible[0].key), let pr = pageController(k1),
                      let k2 = key(before: k1), let pl = pageController(k2) else { return false }
                front = pr; back = visible[0]; target = [pl, pr]
                place(pl, in: stage, frame: slot(0))
                stage.insertSubview(pl.view, belowSubview: visible[0].view)
            }
        } else {
            if forward {
                guard let k = key(after: visible[0].key), let next = pageController(k) else { return false }
                front = visible[0]; back = nil; target = [next]
                place(next, in: stage, frame: slot(0))
                stage.insertSubview(next.view, belowSubview: visible[0].view)
            } else {
                guard let k = key(before: visible[0].key), let prev = pageController(k) else { return false }
                front = prev; back = nil; target = [prev]
            }
        }

        // The leaf hinges on the spine.
        let leaf = UIView()
        leaf.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        leaf.bounds = CGRect(x: 0, y: 0, width: pageWidth, height: b.height)
        leaf.layer.position = CGPoint(x: spineX, y: b.height / 2)
        leaf.backgroundColor = .clear
        stage.addSubview(leaf)

        place(front, in: leaf, frame: leaf.bounds)
        if let back { place(back, in: leaf, frame: leaf.bounds, mirrored: true) }
        let blank = UIView(frame: leaf.bounds)
        blank.backgroundColor = session.style.theme.paper
        if back == nil { leaf.addSubview(blank) }

        let f = Flip(forward: forward, leaf: leaf, front: front, back: back, blankBack: blank,
                     target: target, original: original, progress: forward ? 0 : 1)
        for shade in [f.frontShade, f.backShade] {
            shade.frame = leaf.bounds
            shade.backgroundColor = .black
            shade.isUserInteractionEnabled = false
            leaf.addSubview(shade)
        }
        f.sheen.frame = leaf.bounds
        f.sheen.startPoint = CGPoint(x: 0, y: 0.5)
        f.sheen.endPoint = CGPoint(x: 1, y: 0.5)
        leaf.layer.addSublayer(f.sheen)
        flip = f
        render(f)
        FoldFeel.shared.rustle()
        return true
    }

    /// Draws the leaf at its current angle, with light and shade.
    private func render(_ f: Flip) {
        let p = min(1, max(0, f.progress))
        var t = CATransform3DIdentity
        t = CATransform3DRotate(t, -p * .pi, 0, 1, 0)
        f.leaf.layer.transform = t

        let showingBack = p > 0.5
        f.front.view.isHidden = showingBack
        f.back?.view.isHidden = !showingBack
        f.blankBack.isHidden = !showingBack || f.back != nil
        f.frontShade.isHidden = showingBack
        f.backShade.isHidden = !showingBack

        // Turning away from the light darkens the face; the page underneath falls into shadow.
        let lift = showingBack ? (1 - p) * 2 : p * 2          // 0 flat … 1 upright
        let theme = session?.style.theme ?? ReaderTheme.all[0]
        let darkness: CGFloat = theme.isDark ? 0.55 : 0.32
        f.frontShade.alpha = pow(lift, 1.6) * darkness
        f.backShade.alpha = pow(lift, 1.6) * darkness

        // A soft highlight slides across, like light on a bending sheet.
        let band = Double(showingBack ? 1 - lift * 0.6 : lift * 0.6)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        f.sheen.colors = [UIColor.white.withAlphaComponent(0).cgColor,
                          UIColor.white.withAlphaComponent(theme.isDark ? 0.05 : 0.16 * lift).cgColor,
                          UIColor.white.withAlphaComponent(0).cgColor]
        let center = NSNumber(value: showingBack ? 1 - band : band)
        f.sheen.locations = [NSNumber(value: max(0, center.doubleValue - 0.25)), center, NSNumber(value: min(1, center.doubleValue + 0.25))]
        CATransaction.commit()

        // Shadow on the pages below: on the right while the leaf rises off it,
        // on the left as it comes down there.
        let under: CGFloat = theme.isDark ? 0.45 : 0.24
        for vc in f.target + f.original where vc !== f.front && vc !== f.back {
            let onLeft = spread && vc.view.frame.minX < 1
            if onLeft {
                vc.dim = p > 0.5 ? (p - 0.5) * 2 * under : 0
            } else {
                vc.dim = p < 0.5 ? (1 - p * 2) * under : 0
            }
        }

        // A soft tick as the page passes upright and every so often while dragging.
        if abs(p - f.lastTick) > 0.14 {
            softTap.impactOccurred(intensity: 0.25 + 0.25 * lift)
            f.lastTick = p
        }
    }

    /// Animates the leaf to lie flat on one side.
    private func settle(_ f: Flip, to goal: CGFloat) {
        f.goal = goal
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let f = flip, let goal = f.goal else {
            link.invalidate(); displayLink = nil; return
        }
        let dt = CGFloat(max(1.0 / 240, min(1.0 / 30, link.targetTimestamp - link.timestamp)))
        let distance = goal - f.progress
        // Eases in from the finger's speed and slows as it lands.
        let speed = max(abs(distance) * 9, 0.9)
        let move = min(abs(distance), speed * dt) * (distance < 0 ? -1 : 1)
        f.progress += move
        render(f)
        if abs(goal - f.progress) < 0.001 {
            f.progress = goal
            link.invalidate()
            displayLink = nil
            finish(f, completed: (goal == 1) == f.forward)
        }
    }

    /// The leaf has landed: tidy up and show the new pages flat.
    private func finish(_ f: Flip, completed: Bool) {
        let keep = completed ? f.target : f.original
        let all = f.target + f.original
        f.leaf.removeFromSuperview()
        for vc in all where !keep.contains(where: { $0 === vc }) { vc.view.removeFromSuperview() }
        flip = nil
        lay(keep)
        if completed {
            softTap.impactOccurred(intensity: 0.6)
            landedSoon()
        }
    }

    /// Lands the leaf at once: where it was heading, or back where it started.
    private func cancelFlip() {
        guard let f = flip else { return }
        displayLink?.invalidate()
        displayLink = nil
        finish(f, completed: f.goal.map { ($0 == 1) == f.forward } ?? false)
    }

    func turn(forward: Bool) {
        let now = CACurrentMediaTime()
        let quick = now - lastTurn < 0.36
        lastTurn = now
        goingForward = forward
        if let f = flip {
            guard f.goal != nil else { return }   // a finger is holding the page
            cancelFlip()                          // land it now, so quick taps each turn a page
        }
        // Tapping fast means skimming: pages change at once instead of waiting on each turn.
        if quick, let pages = pagesBeside(forward: forward) {
            lay(pages)
            pageTick.selectionChanged()
            landedSoon(0.15)
            return
        }
        guard beginFlip(forward: forward), let f = flip else { return bump() }
        pageTick.selectionChanged()
        settle(f, to: forward ? 1 : 0)
    }

    /// The pages one turn away.
    private func pagesBeside(forward: Bool) -> [PageViewController]? {
        guard let edge = forward ? visible.last?.key : visible.first?.key,
              let near = forward ? key(after: edge) : key(before: edge) else { return nil }
        var keys = [near]
        if spread {
            guard let far = forward ? key(after: near) : key(before: near) else { return nil }
            keys = forward ? [near, far] : [far, near]
        }
        let pages = keys.compactMap { pageController($0) }
        return pages.count == keys.count ? pages : nil
    }

    /// Saves your place a moment after a page lands. Several quick turns are saved once.
    private func landedSoon(_ delay: Double = 0.05) {
        anchor = currentPosition()
        landedWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.landed() }
        landedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let width = max(1, spread ? stage.bounds.width / 2 : stage.bounds.width)
        let tx = g.translation(in: stage).x
        switch g.state {
        case .began:
            if flip?.goal != nil { cancelFlip() }   // swiping again while a page is still landing
            guard flip == nil else { return }
            softTap.prepare()
            let forward = g.velocity(in: stage).x < 0
            goingForward = forward
            if !beginFlip(forward: forward) { bump() }
        case .changed:
            guard let f = flip, f.goal == nil else { return }
            let amount = tx / (width * 1.15)
            f.progress = f.forward ? min(1, max(0, -amount)) : min(1, max(0, 1 - amount))
            render(f)
        case .ended, .cancelled, .failed:
            guard let f = flip, f.goal == nil else { return }
            let vx = g.velocity(in: stage).x
            let done: Bool
            if g.state != .ended {
                done = false
            } else if f.forward {
                done = f.progress > 0.38 || vx < -450
            } else {
                done = f.progress < 0.62 || vx > 450
            }
            settle(f, to: done == f.forward ? 1 : 0)
        default:
            break
        }
    }

    /// At the first or last page: a small nudge instead of a turn.
    private func bump() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    private func landed() {
        landedWork?.cancel()
        guard let session, let first = visible.first else { return }
        let key = first.key
        var start = 0, end = 0
        if session.isPDF {
            start = key.page
            end = key.page + visible.count
        } else if let l = layout(key.chapter) {
            start = l.start(of: key.page)
            end = l.end(of: (visible.last?.key.page) ?? key.page)
        }
        let atEnd = (key.page > 0 || key.chapter > 0) && visible.last.map { self.key(after: $0.key) == nil } == true
        anchor = (key.chapter, start)
        session.didLand(chapter: key.chapter, page: key.page, startOffset: start, endOffset: end, atEnd: atEnd)
        // Get what's around this page ready before it's needed.
        if !session.isPDF {
            prepare(key.chapter + 1)
            if key.page < 6 { prepare(key.chapter - 1) }
        }
        warmNeighbors()
    }

    func currentPosition() -> (Int, Int)? {
        guard let first = visible.first, let session else { return nil }
        if session.isPDF { return (0, first.key.page) }
        guard let l = layouts[first.key.chapter] else { return nil }
        return (first.key.chapter, l.start(of: first.key.page))
    }

    func visibleRange() -> (chapter: Int, page: Int, start: Int, end: Int)? {
        guard let session, let first = visible.first else { return nil }
        if session.isPDF { return (0, first.key.page, first.key.page, first.key.page + visible.count) }
        guard let l = layout(first.key.chapter) else { return nil }
        return (first.key.chapter, first.key.page, l.start(of: first.key.page), l.end(of: visible.last!.key.page))
    }

    // MARK: - Taps

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let session else { return }
        if clearSelection() { return }
        let x = g.location(in: view).x / max(1, view.bounds.width)
        if x < 0.2 {
            turn(forward: false)
        } else if x > 0.8 {
            turn(forward: true)
        } else {
            withAnimation(.easeInOut(duration: 0.22)) { session.showControls.toggle() }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    /// Only sideways drags turn pages; up and down (like the Home swipe) doesn't.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan, gestureRecognizer === pan else { return true }
        let v = pan.velocity(in: view)
        return abs(v.x) > abs(v.y)
    }

    /// Clears any selected text. Returns true if something was selected.
    @discardableResult
    private func clearSelection() -> Bool {
        var had = false
        for vc in pageCache.values {
            if let tv = vc.textView, tv.selectedRange.length > 0 {
                tv.selectedRange = NSRange(location: tv.selectedRange.location, length: 0)
                had = true
            }
        }
        setCurlEnabled(true)
        return had
    }

    private func setCurlEnabled(_ on: Bool) {
        pan?.isEnabled = on
    }

    // MARK: - Selecting text

    func textViewDidChangeSelection(_ textView: UITextView) {
        // While text is selected, dragging moves the selection instead of turning the page.
        setCurlEnabled(textView.selectedRange.length == 0)
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let session, let page = textView as? PageTextView else { return nil }
        let chapter = page.chapter
        let text = (textView.textStorage.string as NSString).substring(with: range)
        let touching = session.highlights(in: chapter).contains { NSIntersectionRange($0.range, range).length > 0 }

        var items: [UIMenuElement] = []
        if touching {
            items.append(UIAction(title: "Remove Highlight", image: UIImage(systemName: "eraser")) { [weak self, weak textView] _ in
                session.removeHighlights(chapter: chapter, touching: range)
                textView?.selectedRange = NSRange(location: range.location, length: 0)
                self?.setCurlEnabled(true)
            })
        }
        let colors = HighlightColor.allCases.map { color in
            UIAction(title: color.name, image: Self.swatch(color)) { [weak self, weak textView] _ in
                session.addHighlight(chapter: chapter, range: range, text: text, color: color)
                textView?.selectedRange = NSRange(location: range.location, length: 0)
                self?.setCurlEnabled(true)
            }
        }
        let quick = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self, weak textView] _ in
            session.addHighlight(chapter: chapter, range: range, text: text, color: session.highlightColor)
            textView?.selectedRange = NSRange(location: range.location, length: 0)
            self?.setCurlEnabled(true)
        }
        items.insert(quick, at: 0)
        items.append(UIMenu(title: "Color", image: UIImage(systemName: "paintpalette"), children: colors))
        return UIMenu(children: [UIMenu(options: .displayInline, children: items)] + suggestedActions)
    }

    private static func swatch(_ c: HighlightColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18)).image { _ in
            UIColor(rgb: c.hex).setFill()
            UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 16, height: 16)).fill()
        }
    }
}

/// A text view that knows which chapter it shows.
final class PageTextView: UITextView {
    var chapter = 0
}

/// One page: paper, the text (or PDF page), the running head and the page number.
final class PageViewController: UIViewController {
    let key: BookPagesController.PageKey
    let geometry: PageGeometry
    let leftPage: Bool
    let spread: Bool

    var theme: ReaderTheme = ReaderTheme.all[0]
    var container: NSTextContainer?
    /// Keeps the chapter's text alive for as long as this page is showing it.
    var layoutOwner: ChapterLayout?
    weak var textDelegate: UITextViewDelegate?
    var pdfPage: PDFPage?
    var runningHead: String?
    var folio: String?
    var bookmarked = false
    var dropCap: PlacedDropCap?
    /// Room around the picture of the text, for letters that lean past the edge.
    static let inkPad: CGFloat = 8
    var ink: UIImage? { didSet { inkView.image = ink } }
    var through: UIImage? { didSet { throughView.image = through } }
    /// The real, selectable text has taken over from the picture.
    var isLive: Bool { container == nil || textView != nil }
    private let inkView = UIImageView()
    /// How far the Duo is open: 1 flat, lower as it folds. The paper bows into the spine.
    var openness: CGFloat = 1 { didSet { applyFold(); applyBend() } }
    private let foldShade = CAGradientLayer()
    // Paper curving into the spine: the page is sliced into strips that tilt away near the fold.
    private let bendLayer = CALayer()
    private var bendStrips: [(image: CALayer, shade: CALayer)] = []
    private let crevice = CAGradientLayer()
    private var bendSnapshot: CGImage?
    /// Shadow cast by a page turning above this one.
    var dim: CGFloat = 0 { didSet { shadowView.alpha = dim; shadowView.isHidden = dim <= 0.001 } }
    private let shadowView = UIView()

    private(set) var textView: PageTextView?
    private let grain = UIView()
    private let throughView = UIImageView()
    private let dropCapView = DropCapView()
    private let headLabel = UILabel()
    private let folioLabel = UILabel()
    private let gutter = CAGradientLayer()
    private let ribbon = RibbonView()

    init(key: BookPagesController.PageKey, geometry: PageGeometry, leftPage: Bool, spread: Bool) {
        self.key = key
        self.geometry = geometry
        self.leftPage = leftPage
        self.spread = spread
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.paper
        grain.backgroundColor = UIColor(patternImage: Grain.image)
        grain.isUserInteractionEnabled = false
        grain.frame = view.bounds
        grain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(grain)
        view.layer.addSublayer(gutter)

        let inkFrame = geometry.textFrame(leftPage: leftPage || !spread).insetBy(dx: -Self.inkPad, dy: -Self.inkPad)
        throughView.frame = inkFrame
        throughView.transform = CGAffineTransform(scaleX: -1, y: 1)
        inkView.frame = inkFrame
        view.addSubview(throughView)
        view.addSubview(inkView)

        if container == nil, let pdfPage {
            let pv = PDFPageDrawingView(page: pdfPage)
            let inset: CGFloat = 18
            pv.frame = view.bounds.insetBy(dx: inset, dy: inset + 14)
            pv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(pv)
        }

        headLabel.textAlignment = .center
        folioLabel.textAlignment = .center
        view.addSubview(headLabel)
        view.addSubview(folioLabel)
        view.addSubview(ribbon)
        shadowView.backgroundColor = .black
        shadowView.isUserInteractionEnabled = false
        shadowView.frame = view.bounds
        shadowView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shadowView.isHidden = true
        view.addSubview(shadowView)
        bendLayer.isHidden = true
        bendLayer.masksToBounds = true
        view.layer.addSublayer(bendLayer)
        crevice.startPoint = CGPoint(x: 0, y: 0.5)
        crevice.endPoint = CGPoint(x: 1, y: 0.5)
        bendLayer.addSublayer(crevice)
        foldShade.startPoint = CGPoint(x: 0, y: 0.5)
        foldShade.endPoint = CGPoint(x: 1, y: 0.5)
        view.layer.addSublayer(foldShade)
        applyDecorations()
        applyFold()
    }

    /// Swaps the picture for real text you can select, once the page is at rest.
    func goLive() {
        guard textView == nil, let container, isViewLoaded else { return }
        let frame = geometry.textFrame(leftPage: leftPage || !spread)
        let tv = PageTextView(frame: frame, textContainer: container)
        tv.chapter = key.chapter
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.dataDetectorTypes = []
        tv.showsVerticalScrollIndicator = false
        tv.delegate = textDelegate
        tv.tintColor = theme.isDark ? UIColor(rgb: "#e9c983") : UIColor(rgb: "#2f6b57")
        view.insertSubview(tv, aboveSubview: inkView)
        textView = tv
        if let cap = dropCap {
            // Only as big as the letter itself.
            let pad = Self.inkPad
            let letter = (cap.letter as NSString).size(withAttributes: [.font: cap.font])
            dropCapView.cap = PlacedDropCap(letter: cap.letter, font: cap.font, color: cap.color, origin: CGPoint(x: pad, y: 0))
            dropCapView.frame = CGRect(x: frame.minX + cap.origin.x - pad, y: frame.minY + cap.origin.y,
                                       width: letter.width + pad * 2, height: letter.height)
            view.insertSubview(dropCapView, aboveSubview: tv)
        }
        // Let the text draw first, so there's no blink between the two.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.inkView.isHidden = true }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Without this the spine shadow slides into place instead of just being there.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let b = view.bounds
        let text = geometry.textFrame(leftPage: leftPage || !spread)
        headLabel.frame = CGRect(x: text.minX, y: max(20, geometry.top - 40), width: text.width, height: 20)
        folioLabel.frame = CGRect(x: text.minX, y: b.height - geometry.bottom + 20, width: text.width, height: 18)
        if spread {
            let w: CGFloat = 96
            gutter.frame = leftPage ? CGRect(x: b.width - w, y: 0, width: w, height: b.height) : CGRect(x: 0, y: 0, width: w, height: b.height)
        } else {
            gutter.frame = .zero
        }
        applyFold()
        ribbon.frame = CGRect(x: spread && leftPage ? 40 : b.width - 58, y: -2, width: 18, height: 64)
    }

    /// Like a real half-open book: deep shade where the paper curves into the spine,
    /// a little light on the outer edge, and the whole page dimmer as it closes.
    func applyFold() {
        guard isViewLoaded else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let bend = max(0, min(1, 1 - openness)) * CGFloat(min(2, FoldTuning.shade))
        foldShade.frame = view.bounds
        foldShade.isHidden = bend < 0.005
        guard bend >= 0.005 else { return }
        let deep = UIColor.black.withAlphaComponent(min(0.45, 0.05 * min(1, bend / 0.15) + bend * 0.3)).cgColor
        let mid = UIColor.black.withAlphaComponent(bend * (theme.isDark ? 0.18 : 0.1)).cgColor
        let soft = UIColor.black.withAlphaComponent(bend * 0.03).cgColor
        let edge = UIColor.white.withAlphaComponent(theme.isDark ? 0 : bend * 0.08).cgColor
        let curve = Double(min(0.45, 0.12 + bend * 0.25))     // how much of the page is shaded
        if !spread {
            foldShade.colors = [mid, soft, mid]
            foldShade.locations = [0, 0.5, 1]
        } else if leftPage {
            foldShade.colors = [edge, soft, mid, deep]
            foldShade.locations = [0, NSNumber(value: 1 - curve), NSNumber(value: 1 - curve * 0.35), 1]
        } else {
            foldShade.colors = [deep, mid, soft, edge]
            foldShade.locations = [0, NSNumber(value: curve * 0.35), NSNumber(value: curve), 1]
        }
    }

    private static func drawNow(_ layer: CALayer) {
        layer.displayIfNeeded()
        layer.sublayers?.forEach { drawNow($0) }
    }

    /// Lays the page out before it's needed.
    func warm(size: CGSize) {
        guard view.superview == nil else { return }
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutIfNeeded()
    }

    /// Bends the page: flat away from the spine, curving ever more steeply into it.
    func applyBend() {
        guard isViewLoaded, spread else { return }
        let bend = view.window == nil ? 0 : max(0, min(1, 1 - openness))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard bend > 0.015 else {
            bendLayer.isHidden = true
            if bendSnapshot != nil {
                // Let go of the big picture of the page, not just the reference to it.
                bendSnapshot = nil
                bendStrips.forEach { $0.image.removeFromSuperlayer() }
                bendStrips = []
            }
            return
        }
        let b = view.bounds
        if bendSnapshot == nil {
            // Photograph the flat page once; while bent we show the strips instead.
            bendLayer.isHidden = true
            foldShade.isHidden = true
            // Make sure a page that only just arrived has drawn its text and headings.
            view.layoutIfNeeded()
            Self.drawNow(view.layer)
            let format = UIGraphicsImageRendererFormat()
            format.scale = UIScreen.main.scale
            format.preferredRange = .standard
            format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: b, format: format).image { ctx in
                view.layer.render(in: ctx.cgContext)
            }
            bendSnapshot = image.cgImage
            foldShade.isHidden = false
            bendStrips.forEach { $0.image.removeFromSuperlayer(); $0.shade.removeFromSuperlayer() }
            bendStrips = (0..<49).map { _ -> (image: CALayer, shade: CALayer) in
                let img = CALayer()
                img.contents = bendSnapshot
                img.contentsGravity = .resize
                let shade = CALayer()
                shade.backgroundColor = UIColor.black.cgColor
                img.addSublayer(shade)
                bendLayer.addSublayer(img)
                return (img, shade)
            }
        }
        bendLayer.frame = b
        bendLayer.backgroundColor = theme.paper.cgColor
        bendLayer.isHidden = false

        let w = b.width, h = b.height
        let curve = CGFloat(FoldTuning.curve), shadeAmount = FoldTuning.shade
        let region = min(w * 0.4, w * (0.08 + 0.22 * bend) * curve)   // only the strip near the spine curves
        let maxTilt = min(1.0, Double(bend) * 0.9 * Double(curve))    // up to about 50° at the spine
        let flat = w - region
        let n = bendStrips.count - 1                       // strip 0 is the flat part
        var x: CGFloat = 0
        // Work outward from the outer edge toward the spine.
        for i in 0...n {
            let (img, shade) = bendStrips[i]
            var srcStart: CGFloat, srcWidth: CGFloat, tilt: Double
            if i == 0 {
                srcStart = 0; srcWidth = flat; tilt = 0
            } else {
                let step = region / CGFloat(n)
                srcStart = flat + step * CGFloat(i - 1)
                srcWidth = step
                let s = (Double(i) - 0.5) / Double(n)       // 0 near the flat part … 1 at the spine
                tilt = maxTilt * s * s
            }
            let shown = srcWidth * CGFloat(cos(tilt))
            let frameX = leftPage ? x : w - x - shown
            let srcX = leftPage ? srcStart : w - srcStart - srcWidth
            img.frame = CGRect(x: frameX, y: 0, width: shown + 0.5, height: h)
            img.contentsRect = CGRect(x: srcX / w, y: 0, width: srcWidth / w, height: 1)
            shade.frame = img.bounds
            shade.opacity = Float(min(0.5, sin(tilt) * (theme.isDark ? 0.45 : 0.32) * shadeAmount))
            x += shown
        }
        // The deep crease where the page disappears into the spine.
        let gap = w - x
        let edge = UIColor.black.withAlphaComponent(min(0.45, (0.12 * min(1, Double(bend) / 0.15) + Double(bend) * 0.3) * shadeAmount)).cgColor
        let clear = UIColor.black.withAlphaComponent(0).cgColor
        crevice.frame = leftPage ? CGRect(x: x - 2, y: 0, width: gap + 2, height: h) : CGRect(x: 0, y: 0, width: gap + 2, height: h)
        crevice.colors = leftPage ? [clear, edge] : [edge, clear]
        crevice.zPosition = 10
    }

    func applyDecorations() {
        guard isViewLoaded else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        view.backgroundColor = theme.paper
        grain.alpha = theme.isDark ? 0.05 : 0.07
        throughView.alpha = theme.isDark ? 0.03 : 0.022
        // The paper rolling down into the spine: a long soft shade that deepens at the very edge.
        let tone = theme.isDark ? UIColor.black : UIColor(rgb: "#4a341c")
        let depth: CGFloat = theme.isDark ? 2.2 : 1
        let shades = [0, 0.03, 0.085, 0.2].map { tone.withAlphaComponent($0 * depth).cgColor }
        gutter.colors = leftPage ? shades : Array(shades.reversed())
        gutter.locations = leftPage ? [0, 0.56, 0.85, 1] : [0, 0.15, 0.44, 1]
        gutter.startPoint = CGPoint(x: 0, y: 0.5)
        gutter.endPoint = CGPoint(x: 1, y: 0.5)

        if let head = runningHead, !head.isEmpty {
            headLabel.attributedText = NSAttributedString(string: head, attributes: [
                .font: DR.uiDisplay(15, italic: true), .foregroundColor: theme.muted
            ])
        } else {
            headLabel.attributedText = nil
        }
        folioLabel.attributedText = folio.map {
            NSAttributedString(string: $0, attributes: [
                .font: Typesetter.features(ReaderFont.named("literata").font(size: 12.5), [(21, 0)]), .foregroundColor: theme.muted
            ])
        }
        ribbon.color = theme.isDark ? UIColor(rgb: "#b8433c") : UIColor(rgb: "#9e2f2a")
        ribbon.isHidden = !bookmarked
        textView?.tintColor = theme.isDark ? UIColor(rgb: "#e9c983") : UIColor(rgb: "#2f6b57")
    }
}

/// Draws a chapter's first letter, three lines tall.
final class DropCapView: UIView {
    var cap: PlacedDropCap? { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let cap else { return }
        (cap.letter as NSString).draw(at: cap.origin, withAttributes: [.font: cap.font, .foregroundColor: cap.color])
    }
}

/// A satin ribbon hanging from the top of a bookmarked page.
final class RibbonView: UIView {
    var color: UIColor = .red { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        let w = bounds.width, h = bounds.height
        let path = UIBezierPath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: w, y: 0))
        path.addLine(to: CGPoint(x: w, y: h))
        path.addLine(to: CGPoint(x: w / 2, y: h - w * 0.55))
        path.addLine(to: CGPoint(x: 0, y: h))
        path.close()
        color.setFill()
        path.fill()
        // Satin sheen down the middle.
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.saveGState()
        path.addClip()
        let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor.white.withAlphaComponent(0).cgColor,
                                        UIColor.white.withAlphaComponent(0.28).cgColor,
                                        UIColor.white.withAlphaComponent(0).cgColor] as CFArray,
                               locations: [0, 0.45, 1])!
        ctx?.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 0), end: CGPoint(x: w, y: 0), options: [])
        ctx?.restoreGState()
    }
}

/// Draws one PDF page, fitted to the space.
final class PDFPageDrawingView: UIView {
    let page: PDFPage

    init(page: PDFPage) {
        self.page = page
        super.init(frame: .zero)
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static let queue = DispatchQueue(label: "duo.pdf", qos: .userInitiated)
    private var drawnSize = CGSize.zero

    /// Pages are drawn in the background, so a heavy PDF page can't freeze a turn.
    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 10, size.height > 10, size != drawnSize else { return }
        drawnSize = size
        let page = self.page, scale = UIScreen.main.scale
        Self.queue.async { [weak self] in
            let image = PDFPageDrawingView.render(page, size: size, scale: scale)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.drawnSize == size else { return }
                self.layer.contentsScale = scale
                self.layer.contents = image.cgImage
            }
        }
    }

    nonisolated private static func render(_ page: PDFPage, size: CGSize, scale screenScale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = screenScale
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            let box = page.bounds(for: .cropBox)
            guard box.width > 0, box.height > 0 else { return }
            let scale = min(size.width / box.width, size.height / box.height)
            let w = box.width * scale, h = box.height * scale
            let origin = CGPoint(x: (size.width - w) / 2, y: (size.height - h) / 2)
            UIColor.white.setFill()
            ctx.fill(CGRect(x: origin.x, y: origin.y, width: w, height: h))
            ctx.translateBy(x: origin.x, y: origin.y + h)
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .cropBox, to: ctx)
        }
    }
}

/// Puts the page controller into SwiftUI.
struct BookPagesView: UIViewControllerRepresentable {
    @ObservedObject var session: ReaderSession
    let spread: Bool

    func makeUIViewController(context: Context) -> BookPagesController {
        BookPagesController(session: session, spread: spread)
    }

    func updateUIViewController(_ controller: BookPagesController, context: Context) {}
}
