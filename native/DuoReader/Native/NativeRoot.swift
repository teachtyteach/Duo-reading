import SwiftUI

extension Notification.Name {
    static let duoContinueReading = Notification.Name("duoContinueReading")
}

/// The latest hinge reading. A plain object on purpose: the hinge reports many times a second,
/// and nothing on screen should be rebuilt just because it moved.
final class HingeBox {
    /// 0 closed … 1 flat. Nil until the Duo reports it.
    var openness: Double?
    var full = true
}

/// Decides what the Duo shows: the cover when folded, the library and two-page reader when open.
struct NativeRoot: View {
    @StateObject private var store = LibraryStore()
    @State private var session: ReaderSession?
    @State private var openError: String?
    @State private var hinge = HingeBox()
    /// Counts openings, so a slow book can't appear over one you opened after it.
    @State private var opening = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            // The outer screen is 1398×2034 pixels (about 466×678 points); the inner one 2670×1878.
            let folded = max(size.width, size.height) < 760 || Self.onOuterScreen()
            let spread = size.width > size.height
            ZStack {
                if folded {
                    OuterCoverView()
                } else {
                    LibraryView(onOpen: { openBook($0) }, active: session == nil)
                    if let session {
                        ReaderScreen(session: session, spread: spread, onClose: closeBook)
                            .transition(.asymmetric(
                                insertion: .opacity,
                                removal: .opacity.combined(with: .scale(scale: 0.97))))
                            .zIndex(1)
                    }
                }
            }
            .onChange(of: store.currentID) { _, id in
                // Swiped to another cover while folded: have that book ready instead.
                guard folded, let id, session?.book.id != id, let book = store.book(id),
                      session?.narrator.isActive != true else { return }   // don't cut off the narrator
                session?.close()
                session = nil      // never unfold onto the book you just swiped away from
                openBook(book, animated: false, prepare: true)
            }
            .onChange(of: folded) { _, isFolded in
                if isFolded { FoldFeel.shared.closedShut() }
                if isFolded, let session {
                    session.pause()
                } else if isFolded, let book = store.current {
                    // Get the book on the cover ready now, so unfolding shows its pages instantly.
                    openBook(book, animated: false, prepare: true)
                } else if !isFolded, let session {
                    session.markOpened()
                    // Back open: if the hinge isn't reporting, ease the pages open again.
                    session.wantsOpeningAnimation = hinge.openness == nil || hinge.full
                    session.hingeOpenness = hinge.full ? nil : hinge.openness
                } else if !isFolded, session == nil, let book = store.current {
                    // Unfolding the Duo opens the book you were looking at on the cover, right away:
                    // the pages are already there as the screen lights up.
                    openBook(book, animated: false)
                }
            }
            .onAppear {
                // Started while folded: have the book on the cover ready.
                if folded, session == nil, let book = store.current { openBook(book, animated: false, prepare: true) }
            }
        }
        // The keyboard (searching for a book or cover) must not look like a smaller screen.
        .ignoresSafeArea(.keyboard)
        .environmentObject(store)
        // Dark around the library; while reading, the reader sets light or dark to match the page.
        .preferredColorScheme(session == nil ? .dark : nil)
        .modifier(HingeReader { openness, fullyOpen in
            hinge.openness = openness
            hinge.full = fullyOpen
            if let openness {
                if !fullyOpen { FoldFeel.shared.moving(openness: openness) }
                session?.hingeMoved(openness: openness, fullyOpen: fullyOpen)
            }
        })
        .onOpenURL { url in
            if url.isFileURL {
                store.importFiles([url])
            } else {
                continueReading()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .duoContinueReading)) { _ in
            continueReading()
        }
        .task {
            FoldFeel.shared.warmUp()
            // Once per book: look for a sharper cover online.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await store.upgradeAllCovers()
        }
        .onAppear {
            if UserDefaults.standard.bool(forKey: "pendingContinue") {
                UserDefaults.standard.set(false, forKey: "pendingContinue")
                continueReading()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                session?.pause()
                store.saveNow()
            } else if phase == .active {
                session?.resume()
            }
        }
        .alert("Couldn’t open this book", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(openError ?? "")
        }
    }

    static func onOuterScreen() -> Bool {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let native = scene?.screen.nativeBounds.size, native.width > 0 else { return false }
        let short = min(native.width, native.height), long = max(native.width, native.height)
        // Only the Duo's outer screen is this squat (ordinary iPhones are much taller and thinner).
        return short < 1600 && long > 1900 && short / long > 0.6
    }

    private func continueReading() {
        UserDefaults.standard.set(false, forKey: "pendingContinue")
        guard session == nil, let book = store.current else { return }
        openBook(book)
    }

    /// `prepare`: the Duo is folded; get the book ready without counting it as opened.
    private func openBook(_ book: BookRecord, animated: Bool = true, prepare: Bool = false) {
        let record = store.book(book.id) ?? book
        opening += 1
        let turn = opening
        if !animated && !prepare {
            // Unfolding: the pages have to be there as the screen lights up, so load right now.
            show(record, Result { try store.loadContent(record) }, animated: false, prepare: false)
            return
        }
        if animated { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        store.loadContent(record) { result in
            guard turn == opening else { return }
            show(record, result, animated: animated, prepare: prepare)
        }
    }

    private func show(_ book: BookRecord, _ result: Result<BookContent, Error>, animated: Bool, prepare: Bool) {
        switch result {
        case .failure(let error):
            if !prepare { openError = error.localizedDescription }
        case .success(let content):
            let s = ReaderSession(book: store.book(book.id) ?? book, store: store, content: content, markOpened: !prepare)
            s.showControls = false
            if let now = hinge.openness, !hinge.full {
                // Opening the Duo right now: the hinge itself turns the pages flat.
                s.hingeOpenness = now
                s.wantsOpeningAnimation = false
            }
            var t = Transaction(animation: animated ? .spring(response: 0.5, dampingFraction: 0.88) : nil)
            t.disablesAnimations = !animated
            withTransaction(t) { session = s }
        }
    }

    private func closeBook() {
        session?.close()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.9)) { session = nil }
    }
}

/// The shadow of the closing half lifting off the cover, from the spine outward.
struct LandingShade: View, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(0.92), location: 0),
            .init(color: .black.opacity(0.92), location: max(0, progress * 1.6 - 0.6)),
            .init(color: .black.opacity(0), location: max(0.001, min(1, progress * 1.6)))
        ], startPoint: .trailing, endPoint: .leading)
        .opacity(Double(1 - progress))
    }
}

/// A satin bookmark ribbon with a forked end. It sways a little as you tilt the phone.
struct SatinRibbon: View {
    @ObservedObject private var tilt = Tilt.shared

    var body: some View {
        RibbonShape()
            .fill(LinearGradient(colors: [Color(rgb: "#7d1f22"), Color(rgb: "#b23a36"), Color(rgb: "#8a2427")],
                                 startPoint: .leading, endPoint: .trailing))
            .overlay(
                RibbonShape().fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.28), .white.opacity(0)],
                                                  startPoint: UnitPoint(x: 0.2 + tilt.x * 0.3, y: 0),
                                                  endPoint: UnitPoint(x: 0.8 + tilt.x * 0.3, y: 1)))
            )
            .shadow(color: .black.opacity(0.45), radius: 3, x: 1, y: 2)
            .rotationEffect(.degrees(tilt.x * 4), anchor: .top)
            .animation(.interpolatingSpring(stiffness: 60, damping: 7), value: tilt.x)
            .onAppear { tilt.start() }
            .onDisappear { tilt.stop() }
            .accessibilityHidden(true)
    }
}

struct RibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.6))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Reads the Duo's hinge (iOS 27.1 and later): how far open it is, and whether it's flat.
struct HingeReader: ViewModifier {
    var update: (Double?, Bool) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, new in
                if let hinge = new.hinge {
                    let openness = min(1, max(0, hinge.angle.degrees / 180))
                    update(openness, hinge.status == .fullyOpen)
                } else {
                    update(nil, true)
                }
            }
        } else {
            content
        }
    }
}

/// The folded Duo: just the cover of the book you're reading. Swipe to pick another book.
struct OuterCoverView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var selection: String?
    @State private var landed: CGFloat = 0
    /// The order of covers is fixed while you swipe, so books don't jump around.
    @State private var order: [String] = []
    @State private var pendingSelect: DispatchWorkItem?

    private static func freshOrder(_ store: LibraryStore) -> [String] {
        var list = Array(store.sortedByRecent.prefix(12)).map(\.id)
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
                // One cover per page, the full width of the screen (art can run under the case);
                // swipe sideways for the next book.
                GeometryReader { geo in
                    let inset = geo.safeAreaInsets
                    let full = CGSize(width: geo.size.width + inset.leading + inset.trailing,
                                      height: geo.size.height + inset.top + inset.bottom)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(books) { book in
                                FullCover(book: book, leadingInset: inset.leading, active: book.id == selection)
                                    .frame(width: full.width, height: full.height)
                                    .id(book.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollIndicators(.hidden)
                    .scrollPosition(id: $selection)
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
            }
        }
        .onAppear {
            order = Self.freshOrder(store)
            selection = store.current?.id ?? books.first?.id
            landed = 0
            withAnimation(.timingCurve(0.2, 0.7, 0.25, 1, duration: 0.75)) { landed = 1 }
        }
        .onChange(of: selection) { _, id in
            guard let id, id != store.current?.id else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            // Wait until the swipe has settled before doing any work, so swiping stays smooth.
            pendingSelect?.cancel()
            let work = DispatchWorkItem {
                guard selection == id else { return }
                store.select(id)
                store.writeWidgetSnapshot()
            }
            pendingSelect = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
    }
}

/// One book's cover filling the outer screen.
struct FullCover: View {
    let book: BookRecord
    var leadingInset: CGFloat = 0
    /// Only the cover in view catches the light; the others stay still (keeps swiping smooth).
    var active = true
    @EnvironmentObject private var store: LibraryStore

    private var whereLine: String? {
        guard book.progress > 0.001 else { return nil }
        if book.format == .pdf { return "Page \(book.position.offset + 1)" }
        let numeral = book.currentNumeral
        let chapter = numeral.isEmpty ? "Chapter \(book.position.chapter + 1)" : "Chapter \(numeral)"
        if let page = book.pageNumber { return "\(chapter) · page \(page)" }
        return "\(chapter) · \(Int((book.progress * 100).rounded()))%"
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                if let image = store.coverImage(for: book, size: .full) {
                    // The whole cover, never cropped. Any space around it is filled with a
                    // soft blur of the same art.
                    ZStack {
                        if let wash = store.backdrop(for: book) {
                            Image(uiImage: wash)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                                .overlay(Color.black.opacity(0.25))
                        }
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .overlay { if active { Sheen() } }
                            .shadow(color: .black.opacity(0.35), radius: 8)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    // Real cover art stays untouched; your place sits on a small glass tab.
                    if let whereLine {
                        HStack(spacing: 8) {
                            RibbonShape()
                                .fill(LinearGradient(colors: [Color(rgb: "#8a2427"), Color(rgb: "#b23a36")],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: 9, height: 15)
                            Text(whereLine)
                                .font(DR.sans(13, weight: .medium))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .glass(Capsule())
                        .environment(\.colorScheme, .dark)
                        .padding(.bottom, 20)
                    }
                } else {
                    Group {
                        if active {
                            ShimmerCover(book: book, footer: whereLine, contentInset: leadingInset)
                        } else {
                            GeneratedCover(book: book, footer: whereLine, contentInset: leadingInset)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                // Spine at the fold side, and a soft sheen like cloth or paper.
                HStack(spacing: 0) {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.5), location: 0),
                        .init(color: .black.opacity(0.12), location: 0.55),
                        .init(color: .white.opacity(0.07), location: 0.8),
                        .init(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 28)
                    Spacer()
                }
                .allowsHitTesting(false)
                LinearGradient(stops: [
                    .init(color: .white.opacity(0.09), location: 0),
                    .init(color: .clear, location: 0.4),
                    .init(color: .clear, location: 0.7),
                    .init(color: .black.opacity(0.22), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                .allowsHitTesting(false)

                // The ribbon marking your page, hanging out of the bottom of the book.
                if active && book.progress > 0.001 && !book.finished && !book.hasCover {
                    SatinRibbon()
                        .frame(width: 24, height: min(150, geo.size.height * 0.2))
                        .position(x: geo.size.width * 0.8, y: geo.size.height - min(150, geo.size.height * 0.2) / 2 + 4)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(book.title). \(whereLine ?? "Not started"). Open the phone to read.")
    }
}
