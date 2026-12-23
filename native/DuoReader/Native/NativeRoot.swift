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

    /// Pressing on the screen flexes the hinge a few degrees. That isn't folding, so the last
    /// stretch before flat counts as flat. Beyond it, the bend starts from nothing.
    func read(_ raw: Double, fullyOpen: Bool) {
        if full {
            if !fullyOpen && raw < 0.92 { full = false }
        } else if fullyOpen || raw > 0.955 {
            full = true
        }
        openness = full ? 1 : min(1, raw / 0.95)
    }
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
                if !isFolded, let id = store.outerChoice {
                    // Unfolded right after a swipe: open the book that was showing.
                    store.outerChoice = nil
                    if id != store.currentID, store.book(id) != nil, session?.narrator.isActive != true {
                        store.select(id)
                        if session?.book.id != id {
                            session?.close()
                            session = nil
                        }
                    }
                }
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
            guard let raw = openness else {
                hinge.openness = nil
                hinge.full = true
                return
            }
            let wasFlat = hinge.full
            hinge.read(raw, fullyOpen: fullyOpen)
            if hinge.full && wasFlat { return }      // still flat: nothing to do
            let now = hinge.openness ?? 1
            if !hinge.full { FoldFeel.shared.moving(openness: now) }
            session?.hingeMoved(openness: now, fullyOpen: hinge.full)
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

/// A little bookmark ribbon with a forked end.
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
