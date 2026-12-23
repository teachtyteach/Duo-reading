import SwiftUI

/// A free book from Project Gutenberg (through the Gutendex catalog).
struct GutenbergBook: Decodable, Identifiable, Hashable {
    struct Person: Decodable, Hashable { let name: String }

    let id: Int
    let title: String
    let authors: [Person]
    let formats: [String: String]

    var author: String {
        guard let raw = authors.first?.name else { return "" }
        // "London, Jack" → "Jack London"
        let parts = raw.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let name = parts.count == 2 ? "\(parts[1]) \(parts[0])" : raw
        return name.replacingOccurrences(of: #"\s*\(.*\)"#, with: "", options: .regularExpression)
    }

    var shortTitle: String {
        // Gutenberg titles often carry a subtitle after a semicolon or colon.
        let cut = title.split(whereSeparator: { $0 == ";" || $0 == "\n" }).first.map(String.init) ?? title
        return cut.trimmingCharacters(in: .whitespaces)
    }

    var epubURL: URL? {
        let key = formats.keys.first { $0.hasPrefix("application/epub+zip") }
        return key.flatMap { formats[$0] }.flatMap(URL.init(string:))
    }

    var coverURL: URL? { formats["image/jpeg"].flatMap(URL.init(string:)) }
    var sourceID: String { "gutenberg:\(id)" }
}

private struct GutendexPage: Decodable {
    let results: [GutenbergBook]
}

/// Find and download free classics, straight onto the shelf.
struct GetBooksView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [GutenbergBook] = []
    @State private var loading = false
    @State private var failed = false
    @State private var downloading: Set<Int> = []
    @State private var heading = "Most read"
    @State private var problem: String?
    @State private var latest: URL?

    private let columns = [GridItem(.adaptive(minimum: 132, maximum: 170), spacing: 26, alignment: .top)]

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(rgb: "#18221e"), Color(rgb: "#0b100e")], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                GrainOverlay(opacity: 0.1).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").foregroundStyle(DR.cream.opacity(0.6))
                            TextField("", text: $query, prompt: Text("Search 70,000 free books").foregroundStyle(DR.cream.opacity(0.45)))
                                .font(DR.sans(16))
                                .foregroundStyle(DR.cream)
                                .submitLabel(.search)
                                .autocorrectionDisabled()
                                .onSubmit { Task { await search() } }
                            if !query.isEmpty {
                                Button {
                                    query = ""
                                    Task { await load(popular: true) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(DR.cream.opacity(0.5))
                                }
                                .accessibilityLabel("Clear search")
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .glass(Capsule())

                        Text(heading)
                            .font(DR.display(28))
                            .foregroundStyle(DR.cream)

                        if loading && results.isEmpty {
                            ProgressView().tint(DR.cream).frame(maxWidth: .infinity).padding(.top, 60)
                        } else if failed {
                            Text("Couldn’t reach Project Gutenberg. Check your connection and try again.")
                                .font(DR.sans(15))
                                .foregroundStyle(DR.cream.opacity(0.7))
                        } else if results.isEmpty {
                            Text("Nothing found.").font(DR.sans(15)).foregroundStyle(DR.cream.opacity(0.7))
                        }

                        LazyVGrid(columns: columns, alignment: .leading, spacing: 30) {
                            ForEach(results) { book in
                                card(book)
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
            }
            .navigationTitle("Free books")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .alert("Couldn’t get this book", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
        .task { if results.isEmpty { await load(popular: true) } }
    }

    private func card(_ book: GutenbergBook) -> some View {
        let onShelf = store.has(sourceID: book.sourceID)
        let busy = downloading.contains(book.id)
        return VStack(alignment: .leading, spacing: 9) {
            AsyncImage(url: book.coverURL) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color(rgb: LibraryStore.palette[book.id % LibraryStore.palette.count])
                        Text(book.shortTitle)
                            .font(DR.display(17))
                            .foregroundStyle(DR.cream)
                            .multilineTextAlignment(.center)
                            .padding(10)
                    }
                }
            }
            .frame(width: 132, height: 198)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .shadow(color: .black.opacity(0.5), radius: 10, x: 2, y: 8)

            Text(book.shortTitle)
                .font(DR.display(17))
                .foregroundStyle(DR.cream)
                .lineLimit(2)
            Text(book.author)
                .font(DR.sans(12))
                .foregroundStyle(DR.cream.opacity(0.6))
                .lineLimit(1)

            Button {
                Task { await get(book) }
            } label: {
                HStack(spacing: 6) {
                    if busy {
                        ProgressView().controlSize(.small).tint(Color(rgb: "#13201b"))
                    } else {
                        Image(systemName: onShelf ? "checkmark" : "arrow.down")
                            .font(.system(size: 12, weight: .bold))
                    }
                    Text(onShelf ? "On shelf" : (busy ? "Getting…" : "Get"))
                        .font(DR.sans(13.5, weight: .semibold))
                }
                .foregroundStyle(onShelf ? DR.cream : Color(rgb: "#13201b"))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Capsule().fill(onShelf ? Color.white.opacity(0.12) : DR.cream))
            }
            .buttonStyle(PressableStyle())
            .disabled(onShelf || busy || book.epubURL == nil)
        }
        .frame(width: 132, alignment: .leading)
    }

    // MARK: - Loading

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { await load(popular: true); return }
        heading = "Results for “\(q)”"
        var parts = URLComponents(string: "https://gutendex.com/books")!
        parts.queryItems = [URLQueryItem(name: "search", value: q), URLQueryItem(name: "languages", value: "en")]
        await fetch(parts.url)
    }

    private func load(popular: Bool) async {
        heading = "Most read"
        await fetch(URL(string: "https://gutendex.com/books?languages=en&sort=popular"))
    }

    private func fetch(_ url: URL?) async {
        guard let url else { return }
        latest = url
        loading = true
        failed = false
        defer { if url == latest { loading = false } }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let page = try JSONDecoder().decode(GutendexPage.self, from: data)
            guard url == latest else { return }   // a newer search has started
            results = page.results.filter { $0.epubURL != nil }
        } catch {
            guard url == latest else { return }
            results = []
            failed = true
        }
    }

    private func get(_ book: GutenbergBook) async {
        guard let url = book.epubURL else { return }
        downloading.insert(book.id)
        defer { downloading.remove(book.id) }
        do {
            _ = try await store.download(url, title: book.shortTitle, sourceID: book.sourceID)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            problem = "“\(book.shortTitle)” didn’t download. Check your connection and try again."
        }
    }
}
