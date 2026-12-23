import SwiftUI
import UniformTypeIdentifiers

/// The open-screen library: the current book large on the left, its details on the right, the shelf below.
struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    var onOpen: (BookRecord) -> Void
    /// False while a book is open on top; then the big cover stops following the phone's tilt.
    var active = true

    @State private var importing = false
    @State private var gettingBooks = false
    @State private var coverFor: BookRecord?
    @State private var confirmRemove: BookRecord?

    var body: some View {
        GeometryReader { geo in
            let book = store.current
            // Open flat, the Duo's fold runs top to bottom. Turned upright, it runs across.
            let portrait = geo.size.height > geo.size.width
            let shelfHeight: CGFloat = min(128, geo.size.height * 0.16)
            ZStack {
                background(book, size: geo.size)

                // The Duo's hinge, barely there.
                LinearGradient(colors: [.clear, .black.opacity(0.22), .white.opacity(0.05), .clear],
                               startPoint: portrait ? .top : .leading, endPoint: portrait ? .bottom : .trailing)
                    .frame(width: portrait ? geo.size.width + 200 : 10, height: portrait ? 10 : geo.size.height + 200)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .allowsHitTesting(false)

                VStack(spacing: 0) {
                    header
                        .padding(.horizontal, 34)
                        .padding(.top, 10)

                    if let book {
                        if portrait {
                            // Book on the top half, details on the bottom half, shelf below.
                            hero(book, height: min(geo.size.height * 0.34, 400))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            details(book)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(.top, 34)
                        } else {
                            HStack(spacing: 0) {
                                hero(book, height: min(geo.size.height - shelfHeight - 150, 380))
                                    .frame(width: geo.size.width / 2)
                                details(book)
                                    .frame(width: geo.size.width / 2, alignment: .leading)
                            }
                            .frame(maxHeight: .infinity)
                        }
                    } else {
                        emptyState.frame(maxHeight: .infinity)
                    }

                    shelf(height: shelfHeight)
                        .padding(.bottom, 12)
                }
            }
            .animation(.easeInOut(duration: 0.55), value: book?.id)
        }
        .environment(\.colorScheme, .dark)
        .sheet(item: $coverFor) { b in
            CoverPickerView(book: b).environmentObject(store)
        }
        .sheet(isPresented: $gettingBooks) {
            GetBooksView().environmentObject(store)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { store.importFiles(urls) }
        }
        .overlay(alignment: .top) {
            if let message = store.importMessage {
                Text(message)
                    .font(DR.sans(14, weight: .medium))
                    .foregroundStyle(DR.cream)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .glass(Capsule())
                    .padding(.top, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: store.importMessage)
        .confirmationDialog("Remove “\(confirmRemove?.title ?? "")” from your library?",
                            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let b = confirmRemove { withAnimation { store.remove(b.id) } }
                confirmRemove = nil
            }
        }
    }

    static var importTypes: [UTType] {
        var types: [UTType] = [.pdf, .plainText]
        if let epub = UTType("org.idpf.epub-container") { types.insert(epub, at: 0) }
        return types
    }

    // MARK: - Pieces

    /// Books with cover art sit on a soft, blurred wash of that art (like album art in Music).
    /// Drawn covers sit on their cloth color.
    private func background(_ book: BookRecord?, size: CGSize) -> some View {
        let g = DR.ground(for: book?.clothHex ?? "#17463a")
        let wash = book.flatMap { store.backdrop(for: $0) }
        return ZStack {
            RadialGradient(colors: [g.top, g.mid, g.bottom], center: UnitPoint(x: 0.28, y: 0.3),
                           startRadius: 10, endRadius: max(size.width, size.height) * 0.85)
            if let wash {
                Image(uiImage: wash)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .overlay(Color.black.opacity(0.42))
            }
            GrainOverlay(opacity: 0.12)
            // Vignette.
            RadialGradient(colors: [.clear, .black.opacity(0.4)], center: .center,
                           startRadius: min(size.width, size.height) * 0.35, endRadius: max(size.width, size.height) * 0.75)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack {
            Text("Duo Reader")
                .font(DR.display(24))
                .foregroundStyle(DR.cream)
            Spacer()
            Button {
                gettingBooks = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 14, weight: .medium))
                    Text("Free books")
                        .font(DR.sans(14, weight: .medium))
                }
                .foregroundStyle(DR.cream)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .glass(Capsule())
            }
            .buttonStyle(PressableStyle())
            .padding(.trailing, 6)
            Button {
                importing = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(DR.cream)
                    .frame(width: 40, height: 40)
                    .glass(Circle())
            }
            .accessibilityLabel("Add books")
        }
        .frame(height: 48)
    }

    private func hero(_ book: BookRecord, height: CGFloat) -> some View {
        Button {
            onOpen(book)
        } label: {
            Book3D(book: book, height: max(160, height), shimmer: active)
                .id(book.id)
                .transition(.asymmetric(insertion: .scale(scale: 0.94).combined(with: .opacity), removal: .opacity))
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button { coverFor = book } label: { Label("Change Cover…", systemImage: "photo.on.rectangle") }
        }
        .accessibilityHint("Opens the book")
    }

    private func details(_ book: BookRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(statusLine(book))
                .font(DR.sans(13, weight: .medium))
                .foregroundStyle(DR.cream.opacity(0.62))
                .lineLimit(1)
                .padding(.bottom, 14)

            Text(book.title)
                .font(DR.display(54))
                .foregroundStyle(DR.cream)
                .lineSpacing(-6)
                .lineLimit(3)
                .minimumScaleFactor(0.5)
                .fixedSize(horizontal: false, vertical: true)

            if !book.author.isEmpty {
                Text(book.author)
                    .font(DR.display(21, italic: true))
                    .foregroundStyle(DR.gold.opacity(0.85))
                    .padding(.top, 10)
            }

            ChapterSegments(weights: book.format == .pdf ? [1] : book.chapterWeights, progress: book.progress)
                .frame(maxWidth: 360)
                .padding(.top, 26)

            HStack {
                Text(pageLine(book))
                Spacer()
                if book.minutesLeft > 0 && book.progress > 0 { Text(timeLeft(book.minutesLeft)) }
            }
            .font(DR.sans(12.5))
            .foregroundStyle(DR.cream.opacity(0.6))
            .frame(maxWidth: 360)
            .padding(.top, 10)

            Button {
                if book.progress >= 0.999 { store.startOver(book.id) }
                onOpen(book)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "play.fill").font(.system(size: 13))
                    Text(book.progress <= 0.001 ? "Start reading" : (book.progress >= 0.999 ? "Read again" : "Resume"))
                        .font(DR.sans(16, weight: .semibold))
                }
                .foregroundStyle(Color(rgb: "#13201b"))
                .padding(.horizontal, 24)
                .frame(height: 48)
                .background(Capsule().fill(DR.cream))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            }
            .buttonStyle(PressableStyle())
            .padding(.top, 26)
        }
        .padding(.leading, 40)
        .padding(.trailing, 44)
    }

    private func shelf(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("On your shelf")
                    .font(DR.display(23))
                    .foregroundStyle(DR.cream)
                Spacer()
                Text(store.books.count == 1 ? "1 book" : "\(store.books.count) books")
                    .font(DR.sans(12.5))
                    .foregroundStyle(DR.cream.opacity(0.55))
            }
            .padding(.horizontal, 34)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 24) {
                    ForEach(store.sortedByRecent) { b in
                        VStack(spacing: 6) {
                            Book3D(book: b, height: height)
                            // How far you are in each book, as a thin line under it.
                            ZStack(alignment: .leading) {
                                Capsule().fill(DR.cream.opacity(0.14))
                                Capsule().fill(DR.gold)
                                    .frame(width: (height * 0.6) * CGFloat(min(1, max(0, b.progress))))
                            }
                            .frame(width: height * 0.6, height: 2)
                            .opacity(b.progress > 0.001 ? 1 : 0)
                            Circle()
                                .fill(DR.gold)
                                .frame(width: 4, height: 4)
                                .opacity(b.id == store.current?.id ? 1 : 0)
                        }
                        .accessibilityValue(b.progress > 0.001 ? "\(Int((b.progress * 100).rounded())) percent read" : "Not started")
                        .onTapGesture {
                            if b.id == store.current?.id {
                                onOpen(b)
                            } else {
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { store.select(b.id) }
                            }
                        }
                        .contextMenu {
                            Button { onOpen(b) } label: { Label("Open", systemImage: "book") }
                            Button { coverFor = b } label: { Label("Change Cover…", systemImage: "photo.on.rectangle") }
                            Button(role: .destructive) { confirmRemove = b } label: { Label("Remove", systemImage: "trash") }
                        }
                    }
                }
                .padding(.horizontal, 34)
                .padding(.top, 6)
                .padding(.bottom, 4)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Text("Your shelf is empty")
                .font(DR.display(34))
                .foregroundStyle(DR.cream)
            Text("Add EPUB, PDF or text files with the + button.")
                .font(DR.sans(15))
                .foregroundStyle(DR.cream.opacity(0.65))
        }
    }

    // MARK: - Words

    private func statusLine(_ book: BookRecord) -> String {
        if book.format == .pdf { return book.progress > 0 ? "PDF · page \(book.position.offset + 1) of \(book.chapterWeights.first ?? 0)" : "PDF" }
        let count = book.chapterTitles.count
        if book.progress <= 0.001 {
            return count > 1 ? "\(count) chapters" : "Short story"
        }
        // The chapter's own name: "IV · The Boscombe Valley Mystery", or "Chapter One".
        let numeral = book.currentNumeral
        let title = book.currentChapterTitle
        if !numeral.isEmpty && !title.isEmpty && !Roman.isNumeralLike(title) { return "\(numeral) · \(title)" }
        if !title.isEmpty { return title }
        return "Chapter \(book.position.chapter + 1)"
    }

    private func pageLine(_ book: BookRecord) -> String {
        if let page = book.pageNumber, let total = book.totalPages { return "Page \(page) of \(total)" }
        return "\(Int((book.progress * 100).rounded()))% read"
    }

    private func timeLeft(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min left" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h left" : "\(h) h \(m) min left"
    }
}

/// Buttons that sink a little when pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
