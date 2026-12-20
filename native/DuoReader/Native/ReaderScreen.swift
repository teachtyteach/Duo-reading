import SwiftUI

/// The reading screen: the pages, with light glass controls that come and go with a tap.
struct ReaderScreen: View {
    @ObservedObject var session: ReaderSession
    let spread: Bool
    var onClose: () -> Void

    @State private var sheet: ReaderSheet?
    /// Every time the reader appears (opening a book, or unfolding the Duo) the cover swings open.
    @State private var opening = true
    @State private var closing = false

    enum ReaderSheet: String, Identifiable {
        case settings, contents
        var id: String { rawValue }
    }

    private var theme: ReaderTheme { session.style.theme }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(uiColor: theme.paper).ignoresSafeArea()
                BookPagesView(session: session, spread: spread)
                    .id(spread)
                    .ignoresSafeArea(edges: .vertical)
                if session.showControls && !opening {
                    controls(width: geo.size.width)
                        .transition(.opacity)
                }
                if opening {
                    OpeningCover(book: session.book, spread: spread) { opening = false }
                }
                if closing {
                    ClosingCover(book: session.book, spread: spread) { onClose() }
                }
            }
        }
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .statusBarHidden(!session.showControls)
        .persistentSystemOverlays(.hidden)
        .sheet(item: $sheet) { which in
            switch which {
            case .settings:
                ReaderSettingsSheet(session: session)
                    .presentationDetents([.height(430), .large])
                    .presentationDragIndicator(.visible)
            case .contents:
                ContentsSheet(session: session) { sheet = nil }
                    .presentationDetents([.large])
            }
        }
    }

    private func controls(width: CGFloat) -> some View {
        VStack {
            HStack(alignment: .top) {
                Button {
                    session.narrator.stop()
                    withAnimation(.easeOut(duration: 0.2)) { session.showControls = false }
                    closing = true
                } label: {
                    HStack(spacing: 9) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color(rgb: session.book.clothHex))
                            .frame(width: 13, height: 19)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(.black.opacity(0.3)).frame(width: 2)
                            }
                        Text("Library")
                            .font(DR.sans(14, weight: .medium))
                    }
                    .foregroundStyle(.primary)
                    .padding(.leading, 12)
                    .padding(.trailing, 16)
                    .frame(height: 40)
                    .glass(Capsule())
                }
                .buttonStyle(PressableStyle())

                Spacer()

                HStack(spacing: 2) {
                    iconButton("textformat.size", label: "Text and themes") { sheet = .settings }
                    iconButton("list.bullet", label: "Contents, bookmarks and highlights") { sheet = .contents }
                    iconButton(session.isBookmarked ? "bookmark.fill" : "bookmark",
                               label: session.isBookmarked ? "Remove bookmark" : "Add bookmark",
                               tint: session.isBookmarked ? Color(uiColor: session.accent) : nil) {
                        session.toggleBookmark()
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 40)
                .glass(Capsule())
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            Spacer()

            ScrubberBar(session: session)
                .frame(width: min(width - 48, 600))
                .padding(.bottom, 18)
        }
    }

    private func iconButton(_ symbol: String, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(tint ?? .primary)
                .frame(width: 42, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// The book opens: the cover swings over on the hinge and lands as the inside of the cover,
/// then fades to show your page.
struct OpeningCover: View {
    let book: BookRecord
    let spread: Bool
    var done: () -> Void

    @State private var angle: Double = 0
    @State private var fade: Double = 1

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let half = spread ? (w / 2).rounded() : w
            let g = DR.ground(for: book.clothHex)
            ZStack(alignment: .topLeading) {
                if spread {
                    // The table beside the closed book, until the cover lands on it.
                    RadialGradient(colors: [g.top, g.mid, g.bottom], center: .trailing, startRadius: 0, endRadius: w * 0.6)
                        .frame(width: half, height: h)
                }
                SwingingCover(book: book, angle: angle)
                    .frame(width: half, height: h)
                    .offset(x: spread ? half : 0)
            }
            .opacity(fade)
        }
        .ignoresSafeArea(edges: .vertical)
        .allowsHitTesting(false)
        .onAppear {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.5)
            withAnimation(.timingCurve(0.55, 0, 0.25, 1, duration: 1.0).delay(0.15)) { angle = -180 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.8)
                withAnimation(.easeOut(duration: 0.45)) { fade = 0 }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.65) { done() }
        }
    }
}

/// Closing the book: the cover swings back over the pages and shuts.
struct ClosingCover: View {
    let book: BookRecord
    let spread: Bool
    var done: () -> Void

    @State private var angle: Double = -180
    @State private var shown: Double = 0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let half = spread ? (w / 2).rounded() : w
            let g = DR.ground(for: book.clothHex)
            ZStack(alignment: .topLeading) {
                if spread {
                    RadialGradient(colors: [g.top, g.mid, g.bottom], center: .trailing, startRadius: 0, endRadius: w * 0.6)
                        .frame(width: half, height: h)
                }
                SwingingCover(book: book, angle: angle)
                    .frame(width: half, height: h)
                    .offset(x: spread ? half : 0)
            }
            .opacity(shown)
        }
        .ignoresSafeArea(edges: .vertical)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeOut(duration: 0.22)) { shown = 1 }
            withAnimation(.timingCurve(0.45, 0, 0.3, 1, duration: 0.85).delay(0.18)) { angle = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.03) {
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.7)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) { done() }
        }
    }
}

/// The cover mid-swing: its front until it stands upright, then the endpaper on its back.
struct SwingingCover: View, Animatable {
    let book: BookRecord
    var angle: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let cloth = UIColor(rgb: book.clothHex)
        let turn = min(1, max(0, -angle / 180))
        ZStack {
            if angle > -90 {
                BookCover(book: book)
                    .overlay(alignment: .leading) {
                        LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 26)
                    }
                    // It darkens as it turns away from the light.
                    .overlay(Color.black.opacity(turn * 0.7))
            } else {
                ZStack {
                    Color(uiColor: cloth.mixed(with: UIColor(rgb: "#efe6d2"), 0.82))
                    MotifPattern(symbol: book.motif, cell: 40)
                        .foregroundStyle(Color(uiColor: cloth))
                        .opacity(0.12)
                    GrainOverlay(opacity: 0.18)
                    Color.black.opacity((1 - turn) * 0.7)
                }
                .scaleEffect(x: -1, y: 1)
            }
        }
        .clipped()
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.45)
        .shadow(color: .black.opacity(0.4 * sin(turn * .pi)), radius: 30, x: 0, y: 12)
    }
}

/// The bottom bar: where you are, and a scrubber with a tick at each chapter.
struct ScrubberBar: View {
    @ObservedObject var session: ReaderSession
    @State private var dragFraction: Double?

    var body: some View {
        let progress = dragFraction ?? session.book.progress
        HStack(alignment: .center, spacing: 16) {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(dragFraction.map(previewLabel) ?? session.chapterLabel)
                    .font(DR.sans(13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(session.pageLabel)
                    .font(DR.sans(12.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14)).frame(height: 3)
                    Capsule().fill(Color(uiColor: session.accent)).frame(width: max(0, w * progress), height: 3)
                    ForEach(ticks, id: \.self) { t in
                        Rectangle()
                            .fill(Color.primary.opacity(t <= progress ? 0.0 : 0.32))
                            .frame(width: 1, height: 7)
                            .offset(x: w * t)
                    }
                    Circle()
                        .fill(.white)
                        .frame(width: dragFraction == nil ? 15 : 20, height: dragFraction == nil ? 15 : 20)
                        .overlay(Circle().stroke(Color(uiColor: session.accent), lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                        .offset(x: w * progress - (dragFraction == nil ? 7.5 : 10))
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            let f = min(1, max(0, v.location.x / max(1, w)))
                            if dragFraction == nil { UISelectionFeedbackGenerator().selectionChanged() }
                            dragFraction = f
                        }
                        .onEnded { v in
                            let f = min(1, max(0, v.location.x / max(1, w)))
                            session.scrub(to: f)
                            dragFraction = nil
                        }
                )
            }
            .frame(height: 22)
        }
        if !session.isPDF {
            ListenButton(narrator: session.narrator, accent: Color(uiColor: session.accent))
        }
        }
        .padding(.horizontal, 22)
        .padding(.top, 13)
        .padding(.bottom, 9)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: dragFraction == nil)
    }

    private var ticks: [Double] {
        if session.isPDF {
            guard case .pdf(let doc) = session.content, doc.pageCount > 1 else { return [] }
            return session.pdfOutline.map { Double($0.page) / Double(doc.pageCount - 1) }.filter { $0 > 0.005 && $0 < 0.995 }
        }
        let weights = session.book.chapterWeights
        guard weights.count > 1, weights.count <= 60 else { return [] }
        let total = Double(session.book.totalCharacters)
        var sum = 0.0
        var out: [Double] = []
        for w in weights.dropLast() {
            sum += Double(w)
            out.append(sum / total)
        }
        return out
    }

    private func previewLabel(_ f: Double) -> String {
        let p = session.position(at: f)
        if session.isPDF { return "Page \((p.page ?? 0) + 1)" }
        guard session.chapters.indices.contains(p.chapter) else { return "" }
        let ch = session.chapters[p.chapter]
        let title = Roman.isNumeralLike(ch.title) ? "" : ch.title
        return ch.numeral.isEmpty ? title : (title.isEmpty ? "Chapter \(ch.numeral)" : "\(ch.numeral) · \(title)")
    }
}

/// Starts the narrator; while it reads, pauses and resumes. Hold for speed and stop.
struct ListenButton: View {
    @ObservedObject var narrator: Narrator
    let accent: Color

    var body: some View {
        Button {
            narrator.toggle()
        } label: {
            Image(systemName: narrator.isPlaying ? "pause.fill" : "headphones")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(accent))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(narrator.isPlaying ? "Pause reading aloud" : "Read aloud")
        .contextMenu {
            ForEach([0.8, 1.0, 1.15, 1.3, 1.5], id: \.self) { r in
                Button {
                    narrator.setRate(r)
                } label: {
                    if abs(narrator.rate - r) < 0.01 {
                        Label(Self.label(r), systemImage: "checkmark")
                    } else {
                        Text(Self.label(r))
                    }
                }
            }
            if narrator.isActive {
                Button(role: .destructive) { narrator.stop() } label: { Label("Stop reading", systemImage: "stop.fill") }
            }
        }
    }

    static func label(_ r: Double) -> String {
        r == 1 ? "Normal speed" : String(format: "%g× speed", r)
    }
}

// MARK: - Text and themes

struct ReaderSettingsSheet: View {
    @ObservedObject var session: ReaderSession
    @State private var size: Double = 17

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Themes
                HStack(spacing: 14) {
                    ForEach(ReaderTheme.all) { t in
                        Button {
                            withAnimation { session.style.themeID = t.id }
                        } label: {
                            VStack(spacing: 7) {
                                Circle()
                                    .fill(Color(uiColor: t.paper))
                                    .overlay(Text("Aa").font(DR.display(20)).foregroundStyle(Color(uiColor: t.ink)))
                                    .overlay(Circle().stroke(session.style.themeID == t.id ? Color(uiColor: session.accent) : Color.primary.opacity(0.18),
                                                             lineWidth: session.style.themeID == t.id ? 2.5 : 1))
                                    .frame(width: 54, height: 54)
                                Text(t.name).font(DR.sans(12)).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(t.name) theme")
                        .accessibilityAddTraits(session.style.themeID == t.id ? .isSelected : [])
                    }
                }
                .frame(maxWidth: .infinity)

                // Size
                HStack(spacing: 14) {
                    Button { commitSize(size - 1) } label: { Text("A").font(.system(size: 14)) }
                        .accessibilityLabel("Smaller text")
                    Slider(value: $size, in: 13...28, step: 1, onEditingChanged: { editing in
                        if !editing { commitSize(size) }
                    })
                    Button { commitSize(size + 1) } label: { Text("A").font(.system(size: 24)) }
                        .accessibilityLabel("Larger text")
                    Text("\(Int(size))")
                        .font(DR.sans(13))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                }
                .buttonStyle(.plain)

                // Fonts
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(ReaderFont.all) { f in
                            let on = session.style.fontID == f.id
                            Button {
                                session.style.fontID = f.id
                            } label: {
                                VStack(spacing: 4) {
                                    Text("Aa").font(Font(f.font(size: 24) as CTFont))
                                    Text(f.name).font(DR.sans(11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(width: 92, height: 70)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.primary.opacity(on ? 0.1 : 0.04)))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(on ? Color(uiColor: session.accent) : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(f.name)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 2)
                }

                // Spacing and margins
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Line spacing").font(DR.sans(12)).foregroundStyle(.secondary)
                        Picker("Line spacing", selection: $session.style.spacing) {
                            Text("Tight").tag(1.32)
                            Text("Normal").tag(1.5)
                            Text("Loose").tag(1.72)
                        }
                        .pickerStyle(.segmented)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Margins").font(DR.sans(12)).foregroundStyle(.secondary)
                        Picker("Margins", selection: $session.style.margin) {
                            Text("Narrow").tag(0.7)
                            Text("Normal").tag(1.0)
                            Text("Wide").tag(1.35)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Toggle("Justify text", isOn: $session.style.justify)
                    .font(DR.sans(15))
                    .tint(Color(uiColor: session.accent))
            }
            .padding(24)
        }
        .onAppear { size = session.style.size }
    }

    private func commitSize(_ value: Double) {
        let v = min(28, max(13, value.rounded()))
        size = v
        if session.style.size != v { session.style.size = v }
    }
}

// MARK: - Contents, bookmarks, highlights

struct ContentsSheet: View {
    @ObservedObject var session: ReaderSession
    var done: () -> Void
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Show", selection: $tab) {
                    Text("Contents").tag(0)
                    Text("Bookmarks").tag(1)
                    if !session.isPDF { Text("Highlights").tag(2) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)

                List {
                    switch tab {
                    case 1: bookmarks
                    case 2: highlights
                    default: contents
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle(session.book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) }
            }
        }
    }

    @ViewBuilder private var contents: some View {
        if session.isPDF {
            if session.pdfOutline.isEmpty {
                Text("This PDF has no table of contents.").foregroundStyle(.secondary)
            }
            ForEach(Array(session.pdfOutline.enumerated()), id: \.offset) { item in
                row(numeral: "", title: item.element.title, detail: "\(item.element.page + 1)", current: false) {
                    session.go(to: ReadingPosition(chapter: 0, offset: item.element.page))
                }
            }
        } else {
            ForEach(Array(session.chapters.enumerated()), id: \.offset) { item in
                let i = item.offset
                let ch = item.element
                row(numeral: ch.numeral, title: ch.title,
                    detail: session.pageNumber(chapter: i, page: 0).map(String.init) ?? "",
                    current: i == session.visibleChapter) {
                    session.go(to: ReadingPosition(chapter: i, offset: 0))
                }
            }
        }
    }

    @ViewBuilder private var bookmarks: some View {
        if session.book.bookmarks.isEmpty {
            Text("Tap the bookmark button while reading to mark a page.").foregroundStyle(.secondary)
        }
        ForEach(session.book.bookmarks.sorted { ($0.position.chapter, $0.position.offset) < ($1.position.chapter, $1.position.offset) }) { b in
            Button {
                session.go(to: b.position)
                done()
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(chapterName(b.position.chapter)).font(DR.sans(12, weight: .semibold)).foregroundStyle(Color(uiColor: session.accent))
                    Text(b.snippet).font(.system(size: 15, design: .serif)).lineLimit(2).foregroundStyle(.primary)
                }
                .padding(.vertical, 4)
            }
            .swipeActions {
                Button(role: .destructive) {
                    session.book.bookmarks.removeAll { $0.id == b.id }
                    session.store.update(session.book)
                    session.pages?.refreshDecorations()
                    if let v = session.pages?.visibleRange() {
                        session.isBookmarked = session.book.bookmarks.contains { $0.position.chapter == v.chapter && $0.position.offset >= v.start && $0.position.offset < max(v.end, v.start + 1) }
                    }
                } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }

    @ViewBuilder private var highlights: some View {
        if session.book.highlights.isEmpty {
            Text("Press and hold on any words, then choose Highlight.").foregroundStyle(.secondary)
        }
        ForEach(session.book.highlights.sorted { ($0.chapter, $0.location) < ($1.chapter, $1.location) }) { h in
            Button {
                session.go(to: ReadingPosition(chapter: h.chapter, offset: h.location))
                done()
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(rgb: h.color.hex)).frame(width: 4)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(chapterName(h.chapter)).font(DR.sans(12, weight: .semibold)).foregroundStyle(.secondary)
                        Text(h.text).font(.system(size: 15, design: .serif)).lineLimit(4).foregroundStyle(.primary)
                    }
                }
                .padding(.vertical, 4)
            }
            .swipeActions {
                Button(role: .destructive) {
                    session.book.highlights.removeAll { $0.id == h.id }
                    session.store.update(session.book)
                    session.pages?.reapplyHighlights(chapter: h.chapter)
                } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }

    private func chapterName(_ i: Int) -> String {
        guard session.chapters.indices.contains(i) else { return session.isPDF ? "Page" : "" }
        let ch = session.chapters[i]
        return ch.numeral.isEmpty ? ch.title : "\(ch.numeral) · \(ch.title)"
    }

    private func row(numeral: String, title: String, detail: String, current: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            done()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(numeral)
                    .font(DR.display(20))
                    .foregroundStyle(Color(uiColor: session.accent))
                    .frame(width: 44, alignment: .leading)
                Text(Roman.isNumeralLike(title) ? "Chapter \(numeral.isEmpty ? title : numeral)" : title)
                    .font(.system(size: 16, design: .serif))
                    .fontWeight(current ? .semibold : .regular)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer()
                Text(detail).font(DR.sans(13)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.vertical, 6)
        }
    }
}
