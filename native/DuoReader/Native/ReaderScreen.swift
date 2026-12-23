import SwiftUI

/// The reading screen: the pages, with light glass controls that come and go with a tap.
struct ReaderScreen: View {
    @ObservedObject var session: ReaderSession
    let spread: Bool
    /// The Duo is folded: this is waiting, laid out, behind the cover.
    var folded = false
    var onClose: () -> Void

    @State private var sheet: ReaderSheet?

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
                if session.showControls && !(session.standing && !spread) {
                    controls(width: geo.size.width)
                        .transition(.opacity)
                }
                if session.standing && !spread {
                    ListeningStand(session: session, narrator: session.narrator)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
        }
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .statusBarHidden(folded || !session.showControls)
        .onChange(of: folded) { _, isFolded in
            if isFolded {
                sheet = nil
                session.showControls = false
            }
        }
        .persistentSystemOverlays(.hidden)
        .sheet(item: $sheet) { which in
            switch which {
            // The panels match the page: paper colors, the book's accent, light or dark with the theme.
            case .settings:
                ReaderSettingsSheet(session: session)
                    .presentationDetents([.height(430), .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Color(uiColor: theme.paper))
                    .preferredColorScheme(theme.isDark ? .dark : .light)
                    .tint(Color(uiColor: session.accent))
            case .contents:
                ContentsSheet(session: session) { sheet = nil }
                    .presentationDetents([.large])
                    .presentationBackground(Color(uiColor: theme.paper))
                    .preferredColorScheme(theme.isDark ? .dark : .light)
                    .tint(Color(uiColor: session.accent))
            }
        }
    }

    private func controls(width: CGFloat) -> some View {
        VStack {
            HStack(alignment: .top) {
                Button {
                    // Closing: the pages bow into the spine as the book shuts, then the library returns.
                    session.narrator.stop()
                    withAnimation(.easeOut(duration: 0.18)) { session.showControls = false }
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
                    session.pages?.animateOpenness(to: 0.35, duration: 0.5)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onClose() }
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

/// Half-open and standing like a laptop: the top half shows the words being read, large;
/// the bottom half is a lectern of controls you can reach on the table.
struct ListeningStand: View {
    @ObservedObject var session: ReaderSession
    @ObservedObject var narrator: Narrator

    var body: some View {
        GeometryReader { geo in
            let g = DR.ground(for: session.book.clothHex)
            let accent = Color(uiColor: UIColor(rgb: session.book.clothHex).mixed(with: UIColor(rgb: "#e9c983"), 0.55))
            ZStack {
                RadialGradient(colors: [g.top, g.mid, g.bottom], center: .top, startRadius: 0,
                               endRadius: max(geo.size.width, geo.size.height))
                    .ignoresSafeArea()
                GrainOverlay(opacity: 0.12).ignoresSafeArea()

                VStack(spacing: 0) {
                    // Top half: the words.
                    Group {
                        if narrator.isActive && !narrator.spokenText.isEmpty {
                            Text(spoken(accent: accent))
                                .font(DR.display(min(40, geo.size.width / 15)))
                                .foregroundStyle(DR.cream.opacity(0.55))
                                .multilineTextAlignment(.center)
                                .lineSpacing(4)
                                .minimumScaleFactor(0.5)
                                .padding(.horizontal, 40)
                                .animation(.easeOut(duration: 0.12), value: narrator.spokenRange?.location)
                        } else {
                            HStack(spacing: 26) {
                                Book3D(book: session.book, height: min(220, geo.size.height * 0.32), shimmer: true)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(session.book.title)
                                        .font(DR.display(32))
                                        .foregroundStyle(DR.cream)
                                        .lineLimit(3)
                                    Text(session.chapterLabel)
                                        .font(DR.sans(14))
                                        .foregroundStyle(DR.cream.opacity(0.65))
                                }
                            }
                            .padding(.horizontal, 36)
                        }
                    }
                    .frame(height: geo.size.height / 2)

                    // Bottom half: the lectern.
                    VStack(spacing: 22) {
                        HStack {
                            Text(session.chapterLabel).font(DR.sans(13, weight: .semibold))
                            Spacer()
                            Text(session.pageLabel).font(DR.sans(13)).monospacedDigit()
                        }
                        .foregroundStyle(DR.cream.opacity(0.75))
                        ChapterSegments(weights: session.book.chapterWeights, progress: session.book.progress)

                        HStack(spacing: 44) {
                            standButton("gobackward", size: 26, label: "Back a paragraph") { narrator.skip(forward: false) }
                                .opacity(narrator.isActive ? 1 : 0.35)
                            Button {
                                narrator.toggle()
                            } label: {
                                Image(systemName: narrator.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 34, weight: .semibold))
                                    .foregroundStyle(Color(rgb: "#13201b"))
                                    .frame(width: 92, height: 92)
                                    .background(Circle().fill(DR.cream))
                                    .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel(narrator.isPlaying ? "Pause" : "Read aloud")
                            standButton("goforward", size: 26, label: "Forward a paragraph") { narrator.skip(forward: true) }
                                .opacity(narrator.isActive ? 1 : 0.35)
                        }

                        Menu {
                            ForEach([0.8, 1.0, 1.15, 1.3, 1.5], id: \.self) { r in
                                Button(ListenButton.label(r)) { narrator.setRate(r) }
                            }
                        } label: {
                            Text(narrator.rate == 1 ? "Normal speed" : String(format: "%g×", narrator.rate))
                                .font(DR.sans(13, weight: .medium))
                                .foregroundStyle(DR.cream.opacity(0.8))
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .glass(Capsule())
                        }
                    }
                    .padding(.horizontal, 44)
                    .padding(.top, 28)
                    .frame(height: geo.size.height / 2, alignment: .top)
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// The paragraph with the word being spoken lit up.
    private func spoken(accent: Color) -> AttributedString {
        var text = AttributedString(narrator.spokenText)
        if let r = narrator.spokenRange, let range = Range(r, in: narrator.spokenText),
           let lower = AttributedString.Index(range.lowerBound, within: text),
           let upper = AttributedString.Index(range.upperBound, within: text) {
            // Words already read are bright; the rest waits, dimmer.
            text[text.startIndex..<upper].foregroundColor = DR.cream
            text[lower..<upper].foregroundColor = accent
        }
        return text
    }

    private func standButton(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(DR.cream)
                .frame(width: 60, height: 60)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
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
    @AppStorage("bookSounds") private var bookSounds = true
    @AppStorage("paperbackMode") private var paperbackMode = true
    @AppStorage("tuneCurve") private var tuneCurve = 1.0
    @AppStorage("tuneShade") private var tuneShade = 1.0
    @AppStorage("tuneHaptics") private var tuneHaptics = 1.0
    @AppStorage("tuneVolume") private var tuneVolume = 1.0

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
                Toggle("Paperback mode", isOn: $paperbackMode)
                    .font(DR.sans(15))
                    .tint(Color(uiColor: session.accent))
                Text("Hold the Duo half-open like a paperback: the pages stay flat and clean, with no bend or shadow.")
                    .font(DR.sans(12))
                    .foregroundStyle(.secondary)
                    .padding(.top, -12)
                Toggle("Book sounds", isOn: $bookSounds)
                    .font(DR.sans(15))
                    .tint(Color(uiColor: session.accent))

                // The fold: how the pages bend, darken, feel and sound as the Duo opens and closes.
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("The fold").font(DR.display(22))
                        Spacer()
                        Button("Preview") { session.pages?.previewFold() }
                            .font(DR.sans(14, weight: .semibold))
                        Button("Reset") {
                            tuneCurve = 1; tuneShade = 1; tuneHaptics = 1; tuneVolume = 1
                        }
                        .font(DR.sans(14))
                        .padding(.leading, 12)
                    }
                    tuneRow("Curve", value: $tuneCurve, range: 0...2, low: "Flat", high: "Deep")
                    tuneRow("Shadow", value: $tuneShade, range: 0...2, low: "Light", high: "Dark")
                    tuneRow("Feel", value: $tuneHaptics, range: 0...1.5, low: "Off", high: "Strong")
                        .onChange(of: tuneHaptics) { _, _ in
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: CGFloat(min(1, tuneHaptics * 0.6)))
                        }
                    tuneRow("Sound", value: $tuneVolume, range: 0...1.5, low: "Quiet", high: "Loud")
                        .disabled(!bookSounds)
                        .opacity(bookSounds ? 1 : 0.4)
                    Text("Fold the Duo partway, or tap Preview, to see the changes.")
                        .font(DR.sans(12))
                        .foregroundStyle(.secondary)
                }
                .tint(Color(uiColor: session.accent))
            }
            .padding(24)
        }
        .onAppear { size = session.style.size }
    }

    private func tuneRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, low: String, high: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(DR.sans(14, weight: .medium))
                Spacer()
                Text(String(format: "%.0f%%", value.wrappedValue * 100))
                    .font(DR.sans(12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.05)
            HStack {
                Text(low)
                Spacer()
                Text(high)
            }
            .font(DR.sans(11))
            .foregroundStyle(.secondary)
        }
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
                    Group {
                        switch tab {
                        case 1: bookmarks
                        case 2: highlights
                        default: contents
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Color.primary.opacity(0.08))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(session.book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .background(Color.clear)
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
                    session.store.updateReading(session.book)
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
                    session.store.updateReading(session.book)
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
