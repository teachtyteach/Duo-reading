import SwiftUI
import UniformTypeIdentifiers

/// Home, open flat: your book on the left half, everything about it on the right half.
/// Nothing crosses the fold.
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
            let inset = geo.safeAreaInsets
            // The real middle of the screen, whatever the camera or a case takes from the sides.
            let full = CGSize(width: geo.size.width + inset.leading + inset.trailing,
                              height: geo.size.height + inset.top + inset.bottom)
            let portrait = full.height > full.width
            ZStack {
                Color(rgb: "#121110").ignoresSafeArea()
                if let book = store.current {
                    if portrait {
                        // Upright, the fold runs across: book above it, details below.
                        let half = max(200, full.height / 2 - inset.top)
                        VStack(spacing: 0) {
                            hero(book, height: min(half - 70, (geo.size.width - 100) / 0.72))
                                .frame(maxWidth: .infinity)
                                .frame(height: half)
                            details(book, top: 22, side: 44, compact: true)
                                .frame(maxHeight: .infinity)
                        }
                    } else {
                        let half = max(200, full.width / 2 - inset.leading)
                        HStack(spacing: 0) {
                            hero(book, height: min(geo.size.height - 70, (half - 90) / 0.7))
                                .frame(width: half)
                                .frame(maxHeight: .infinity)
                            details(book, top: 78, side: 32)
                                .frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    emptyState
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay(alignment: .topTrailing) {
                if store.current != nil {
                    addButton
                        .padding(.top, 14)
                        .padding(.trailing, 20)
                }
            }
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

    private var addButton: some View {
        Menu {
            Button { importing = true } label: { Label("Add from Files", systemImage: "folder") }
            Button { gettingBooks = true } label: { Label("Browse Free Classics", systemImage: "books.vertical") }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(DR.cream)
                .frame(width: 44, height: 44)
                .glass(Circle())
        }
        .accessibilityLabel("Add books")
    }

    private func hero(_ book: BookRecord, height: CGFloat) -> some View {
        let height = max(160, height)
        return ZStack {
            // The cover's own colors, glowing softly on the table around it.
            Group {
                if let art = store.coverImage(for: book, size: .small) {
                    Image(uiImage: art).resizable()
                } else {
                    Rectangle().fill(Color(rgb: book.clothHex))
                }
            }
            .frame(width: height * 0.76, height: height * 1.02)
            .blur(radius: 64)
            .opacity(0.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            Button {
                onOpen(book)
            } label: {
                Book3D(book: book, height: height, shimmer: active)
            }
            .buttonStyle(PressableStyle())
            .contextMenu { menu(book) }
            .accessibilityHint("Opens the book")
        }
        .id(book.id)
        .transition(.opacity)
    }

    @ViewBuilder
    private func menu(_ book: BookRecord) -> some View {
        Button { onOpen(book) } label: { Label("Open", systemImage: "book") }
        Button { coverFor = book } label: { Label("Change Cover…", systemImage: "photo.on.rectangle") }
        Button(role: .destructive) { confirmRemove = book } label: { Label("Remove", systemImage: "trash") }
    }

    private func details(_ book: BookRecord, top: CGFloat, side: CGFloat, compact: Bool = false) -> some View {
        let others = store.sortedByRecent.filter { $0.id != book.id }
        let soft = DR.cream.opacity(0.62)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if !book.author.isEmpty {
                    Text(book.author)
                        .font(DR.display(20, italic: true))
                        .foregroundStyle(soft)
                        .lineLimit(1)
                }
                Text(book.title)
                    .font(DR.display(compact ? 38 : (book.title.count > 34 ? 36 : 48)))
                    .foregroundStyle(DR.cream)
                    .lineLimit(compact ? 2 : 3)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                Text(statusLine(book))
                    .font(DR.sans(14))
                    .foregroundStyle(soft)
                    .lineLimit(1)
                    .padding(.top, 6)

                HStack(spacing: 18) {
                    Button {
                        if book.progress >= 0.999 { store.startOver(book.id) }
                        onOpen(book)
                    } label: {
                        Text(book.progress <= 0.001 ? "Start reading" : (book.progress >= 0.999 ? "Read again" : "Resume"))
                            .font(DR.sans(16, weight: .semibold))
                            .foregroundStyle(Color(rgb: "#121110"))
                            .padding(.horizontal, 26)
                            .frame(height: 48)
                            .background(Capsule().fill(DR.cream))
                    }
                    .buttonStyle(PressableStyle())
                    if book.progress > 0.001 {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pageLine(book))
                            if book.minutesLeft > 0 { Text(timeLeft(book.minutesLeft)) }
                        }
                        .font(DR.sans(13))
                        .monospacedDigit()
                        .foregroundStyle(soft)
                    }
                }
                .padding(.top, 24)

                if book.progress > 0.001 {
                    ProgressLine(value: book.progress, height: 3).padding(.top, 24)
                }
            }
            .padding(.leading, side)
            .padding(.trailing, 28)
            .padding(.top, top)

            Spacer(minLength: 16)

            if !others.isEmpty {
                Text(others.count == 1 ? "Your other book" : "Your other books")
                    .font(DR.sans(13))
                    .foregroundStyle(soft)
                    .padding(.leading, side)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: 20) {
                        ForEach(others) { b in shelfBook(b, height: compact ? 98 : 126) }
                    }
                    .padding(.leading, side)
                    .padding(.trailing, 28)
                }
                .frame(height: compact ? 130 : 162)
                .padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shelfBook(_ b: BookRecord, height: CGFloat) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.easeInOut(duration: 0.3)) { store.select(b.id) }
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                Book3D(book: b, height: height)
                ProgressLine(value: b.progress, height: 2)
                    .frame(width: height * 0.57)
                    .opacity(b.progress > 0.001 ? 1 : 0)
            }
        }
        .buttonStyle(PressableStyle())
        .contextMenu { menu(b) }
        .accessibilityValue(b.progress > 0.001 ? "\(Int((b.progress * 100).rounded())) percent read" : "Not started")
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("Add your first book")
                .font(DR.display(40))
                .foregroundStyle(DR.cream)
            Text("EPUB, PDF and text files all work.")
                .font(DR.sans(15))
                .foregroundStyle(DR.cream.opacity(0.62))
            HStack(spacing: 12) {
                Button { importing = true } label: {
                    Text("Add from Files")
                        .font(DR.sans(16, weight: .semibold))
                        .foregroundStyle(Color(rgb: "#121110"))
                        .padding(.horizontal, 24)
                        .frame(height: 48)
                        .background(Capsule().fill(DR.cream))
                }
                Button { gettingBooks = true } label: {
                    Text("Browse free classics")
                        .font(DR.sans(16, weight: .medium))
                        .foregroundStyle(DR.cream)
                        .padding(.horizontal, 24)
                        .frame(height: 48)
                        .glass(Capsule())
                }
            }
            .buttonStyle(PressableStyle())
            .padding(.top, 16)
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

/// A plain, thin progress line.
struct ProgressLine: View {
    let value: Double
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(DR.cream.opacity(0.15))
                Capsule().fill(DR.cream).frame(width: max(height * 2, geo.size.width * CGFloat(min(1, max(0, value)))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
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
