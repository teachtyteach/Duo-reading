import SwiftUI
import UIKit

/// The folded Duo: just the cover of the book you're reading. Swipe to pick another book.
struct OuterCoverView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var selection = ""
    /// The order of covers is fixed while you swipe, so books don't jump around.
    @State private var order: [String] = []
    @State private var landed: CGFloat = 0
    @State private var dragging = false
    @State private var showPlace = true
    @State private var pendingSelect: DispatchWorkItem?
    @State private var pendingHide: DispatchWorkItem?

    private static func freshOrder(_ store: LibraryStore) -> [String] {
        var list = Array(store.sortedByRecent.prefix(20)).map(\.id)
        if let current = store.current?.id {
            list.removeAll { $0 == current }
            list.insert(current, at: 0)
        }
        return list
    }

    private var books: [BookRecord] {
        let ids = order.isEmpty ? Self.freshOrder(store) : order
        return ids.compactMap { store.book($0) }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if books.isEmpty {
                VStack(spacing: 10) {
                    Text("Duo Reader").font(DR.display(40)).foregroundStyle(DR.cream)
                    Text("Open to add a book").font(DR.sans(14)).foregroundStyle(DR.cream.opacity(0.6))
                }
            } else {
                GeometryReader { geo in
                    OuterPager(books: books, store: store, titleInset: geo.safeAreaInsets.leading, selection: selection,
                               onDrag: { isDragging in
                                   if isDragging { pendingSelect?.cancel() }
                                   withAnimation(.easeOut(duration: 0.18)) { dragging = isDragging }
                               },
                               onSettle: settled,
                               onTap: revealPlace)
                        .ignoresSafeArea()
                }
                // Folding shut: the cover comes down out of the shadow of the closing half
                // and settles, the light sweeping across it from the spine.
                .scaleEffect(1 + 0.03 * (1 - landed))
                .overlay {
                    LandingShade(progress: landed)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                if !dragging {
                    Sheen(strength: 0.8)
                        .ignoresSafeArea()
                        .transition(.opacity)
                    if showPlace, let line = placeLine {
                        VStack {
                            Spacer()
                            place(line).padding(.bottom, 18)
                        }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                }
            }
        }
        .onAppear {
            store.outerChoice = nil
            order = Self.freshOrder(store)
            selection = order.first ?? ""
            landed = 0
            withAnimation(.timingCurve(0.2, 0.7, 0.25, 1, duration: 0.75)) { landed = 1 }
            revealPlace()
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(true)
    }

    /// A swipe has come to rest on a book.
    private func settled(_ id: String) {
        selection = id
        store.outerChoice = id
        revealPlace()
        // Getting the book ready waits until you've stopped looking through covers.
        pendingSelect?.cancel()
        guard id != store.current?.id else { return }
        let work = DispatchWorkItem {
            guard selection == id, store.outerChoice == id else { return }
            store.select(id)
            store.writeWidgetSnapshot()
        }
        pendingSelect = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// Shows your place for a moment, then leaves the cover alone. Tap the cover to see it again.
    private func revealPlace() {
        withAnimation(.easeOut(duration: 0.25)) { showPlace = true }
        pendingHide?.cancel()
        let work = DispatchWorkItem { withAnimation(.easeInOut(duration: 0.6)) { showPlace = false } }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    private var placeLine: String? {
        guard let book = store.book(selection), book.progress > 0.001 else { return nil }
        if book.format == .pdf { return "Page \(book.position.offset + 1)" }
        if let page = book.pageNumber, let total = book.totalPages { return "Page \(page) of \(total)" }
        return "\(Int((book.progress * 100).rounded()))% read"
    }

    private func place(_ line: String) -> some View {
        HStack(spacing: 8) {
            RibbonShape()
                .fill(Color(rgb: "#c4453f"))
                .frame(width: 8, height: 13)
            Text(line)
                .font(DR.sans(13, weight: .medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Capsule().fill(.black.opacity(0.62)))
    }
}

/// The covers, side by side, as finished pictures.
struct OuterPager: UIViewRepresentable {
    let books: [BookRecord]
    let store: LibraryStore
    let titleInset: CGFloat
    let selection: String
    var onDrag: (Bool) -> Void
    var onSettle: (String) -> Void
    var onTap: () -> Void

    func makeUIView(context: Context) -> CoverPagerView { CoverPagerView() }

    func updateUIView(_ view: CoverPagerView, context: Context) {
        view.onDrag = onDrag
        view.onSettle = onSettle
        view.onTap = onTap
        view.show(books, selected: selection, store: store, titleInset: titleInset)
    }
}

/// Swiping moves ready-made pictures and nothing else: no layout, no drawing, no loading on the way.
final class CoverPagerView: UIView, UIScrollViewDelegate {
    var onDrag: (Bool) -> Void = { _ in }
    var onSettle: (String) -> Void = { _ in }
    var onTap: () -> Void = {}

    private let scroll = UIScrollView()
    private var tiles: [UIImageView] = []
    private var books: [BookRecord] = []
    private var keys: [String] = []
    private weak var store: LibraryStore?
    private var titleInset: CGFloat = 0
    private var index = 0
    private var laidOut = CGSize.zero
    private var loading: Set<String> = []
    private var drawWork: DispatchWorkItem?
    private let tick = UISelectionFeedbackGenerator()
    private let gap: CGFloat = 16

    /// The finished pictures of the covers in view, for the inner screen to pick up as you unfold.
    private(set) static var onScreen: [String: UIImage] = [:]

    private func put(_ image: UIImage, on i: Int) {
        if tiles[i].image !== image { tiles[i].image = image }
        guard abs(i - index) <= 1 else { return }
        let near = Set(books.indices.filter { abs($0 - index) <= 1 }.map { books[$0].id })
        Self.onScreen = Self.onScreen.filter { near.contains($0.key) }
        Self.onScreen[books[i].id] = image
    }

    private static let art: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 110 * 1024 * 1024
        return c
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceHorizontal = true
        scroll.scrollsToTop = false
        scroll.delegate = self
        addSubview(scroll)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func tapped() { onTap() }

    private var step: CGFloat { laidOut.width + gap }
    private var isMoving: Bool { scroll.isDragging || scroll.isDecelerating }

    func show(_ books: [BookRecord], selected: String, store: LibraryStore, titleInset: CGFloat) {
        self.store = store
        self.titleInset = titleInset
        self.books = books
        let now = books.map { "\($0.id)|\($0.title)|\($0.author)|\($0.clothHex)|\($0.hasCover)|\(store.coverVersion[$0.id] ?? 0)" }
        let target = books.firstIndex { $0.id == selected } ?? 0
        if now != keys {
            keys = now
            tiles.forEach { $0.removeFromSuperview() }
            tiles = books.map { book in
                let tile = UIImageView()
                tile.contentMode = .scaleToFill
                tile.clipsToBounds = true
                tile.backgroundColor = UIColor(rgb: book.clothHex)
                tile.isAccessibilityElement = true
                tile.accessibilityLabel = "\(book.title). Open the phone to read."
                scroll.addSubview(tile)
                return tile
            }
            index = target
            arrange()
        } else if target != index, !isMoving {
            index = target
            arrange()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 50, bounds.size != laidOut else { return }
        laidOut = bounds.size
        arrange()
    }

    private func arrange() {
        guard laidOut.width > 0 else { return }
        scroll.frame = CGRect(x: 0, y: 0, width: step, height: laidOut.height)
        for (i, tile) in tiles.enumerated() {
            tile.frame = CGRect(x: CGFloat(i) * step, y: 0, width: laidOut.width, height: laidOut.height)
        }
        scroll.contentSize = CGSize(width: step * CGFloat(max(1, tiles.count)), height: laidOut.height)
        scroll.contentOffset = CGPoint(x: step * CGFloat(index), y: 0)
        loadAround()
    }

    // MARK: - Pictures

    /// Full-size pictures for the covers near you; small stand-ins for the rest, so nothing is blank.
    private func loadAround() {
        guard laidOut.width > 0 else { return }
        for i in tiles.indices.sorted(by: { abs($0 - index) < abs($1 - index) }) {
            if abs(i - index) <= 2 {
                load(i)
            } else {
                tiles[i].image = store?.coverImage(for: books[i], size: .small)
            }
        }
    }

    private func artKey(_ i: Int) -> String { "\(keys[i])|\(Int(laidOut.width))x\(Int(laidOut.height))|\(Int(titleInset))" }

    /// Drawing a cloth cover takes a moment, so they're drawn one at a time, never during a swipe.
    private func drawLater() {
        drawWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isMoving else { return }
            let next = self.tiles.indices
                .filter { abs($0 - self.index) <= 2 && !self.books[$0].hasCover
                    && !self.loading.contains(self.artKey($0)) && Self.art.object(forKey: self.artKey($0) as NSString) == nil }
                .min { abs($0 - self.index) < abs($1 - self.index) }
            guard let next else { return }
            self.load(next, drawing: true)
            if self.loading.contains(self.artKey(next)) { self.drawLater() }
        }
        drawWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func load(_ i: Int, drawing: Bool = false) {
        guard let store else { return }
        let key = artKey(i)
        if let ready = Self.art.object(forKey: key as NSString) {
            put(ready, on: i)
            return
        }
        let book = books[i]
        if tiles[i].image == nil { tiles[i].image = store.coverImage(for: book, size: .small) }
        guard !loading.contains(key) else { return }
        let size = laidOut, scale = UIScreen.main.scale

        var drawn: UIImage?
        if !book.hasCover {
            guard drawing else { return drawLater() }
            let renderer = ImageRenderer(content: GeneratedCover(book: book, contentInset: titleInset)
                .frame(width: size.width, height: size.height))
            renderer.scale = scale
            renderer.isOpaque = true
            drawn = renderer.uiImage
            if drawn == nil { return }
        }
        let ready = drawn
        loading.insert(key)
        let url = store.coverURL(for: book.id), wash = store.backdrop(for: book)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let cover = ready ?? LibraryStore.decode(url, maxPixel: Int(max(size.width, size.height) * scale))
            let done = cover.map { CoverPagerView.compose($0, wash: wash, size: size, scale: scale) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loading.remove(key)
                guard let done else { return }
                Self.art.setObject(done, forKey: key as NSString, cost: Int(size.width * size.height * scale * scale) * 4)
                for j in self.tiles.indices where abs(j - self.index) <= 2 && self.artKey(j) == key {
                    self.put(done, on: j)
                }
            }
        }
    }

    /// The whole cover on the whole screen, with the spine's crease and a little light.
    nonisolated private static func compose(_ cover: UIImage, wash: UIImage?, size: CGSize, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        let bounds = CGRect(origin: .zero, size: size)
        let art = cover.size.width / max(1, cover.size.height), screen = size.width / size.height
        var rect = bounds
        // Most covers are within a few percent of this screen's shape. Easing them to fit fills the
        // screen without cutting anything off. Odder shapes are shown whole, over a blur of the art.
        if abs(art / screen - 1) > 0.09 {
            let fit = min(size.width / cover.size.width, size.height / cover.size.height)
            let w = cover.size.width * fit, h = cover.size.height * fit
            rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
        }
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let ctx = context.cgContext
            UIColor.black.setFill()
            ctx.fill(bounds)
            if rect != bounds, let wash {
                let fill = max(size.width / wash.size.width, size.height / wash.size.height)
                let w = wash.size.width * fill, h = wash.size.height * fill
                wash.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
                UIColor.black.withAlphaComponent(0.3).setFill()
                ctx.fill(bounds)
            }
            cover.draw(in: rect)
            func shade(_ stops: [(CGFloat, CGFloat, CGFloat)], from: CGPoint, to: CGPoint) {
                let colors = stops.map { UIColor(white: $0.0, alpha: $0.1).cgColor } as CFArray
                let places = stops.map { $0.2 }
                guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: places) else { return }
                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.drawLinearGradient(g, start: from, end: to, options: [])
                ctx.restoreGState()
            }
            // (white, alpha, place)
            shade([(0, 0.4, 0), (0, 0.1, 0.5), (1, 0.12, 0.72), (0, 0, 1)],
                  from: CGPoint(x: rect.minX, y: 0), to: CGPoint(x: rect.minX + 26, y: 0))
            shade([(1, 0.06, 0), (1, 0, 0.4), (0, 0, 0.7), (0, 0.14, 1)],
                  from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
    }

    // MARK: - Swiping

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        tick.prepare()
        onDrag(true)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isMoving, step > gap, !tiles.isEmpty else { return }
        let now = min(tiles.count - 1, max(0, Int((scrollView.contentOffset.x / step).rounded())))
        guard now != index else { return }
        index = now
        tick.selectionChanged()
        tick.prepare()
        loadAround()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

    private func settle() {
        guard books.indices.contains(index) else { return }
        onDrag(false)
        onSettle(books[index].id)
        // Drawn covers wait for the swipe to finish.
        DispatchQueue.main.async { [weak self] in self?.loadAround() }
    }
}
