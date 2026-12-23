import SwiftUI
import PhotosUI

/// Change a book's cover: search Apple Books and Open Library, pick a photo, go back to the
/// original, or use the drawn clothbound cover.
struct CoverPickerView: View {
    let book: BookRecord
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [CoverCandidate] = []
    @State private var searching = false
    @State private var applying: String?
    @State private var photo: PhotosPickerItem?
    @State private var failed = false

    private let columns = [GridItem(.adaptive(minimum: 120, maximum: 160), spacing: 22, alignment: .top)]

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(rgb: "#18221e"), Color(rgb: "#0b100e")], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack(alignment: .top, spacing: 22) {
                            Book3D(book: store.book(book.id) ?? book, height: 170)
                            VStack(alignment: .leading, spacing: 10) {
                                Text(book.title).font(DR.display(26)).foregroundStyle(DR.cream).lineLimit(2)
                                PhotosPicker(selection: $photo, matching: .images) {
                                    option("Choose from Photos", symbol: "photo")
                                }
                                if store.hasOriginalCover(book.id) {
                                    Button { Task { await store.restoreOriginalCover(book.id); done() } } label: {
                                        option("Use original cover", symbol: "arrow.uturn.backward")
                                    }
                                }
                                Button { store.useDrawnCover(book.id); done() } label: {
                                    option("Use clothbound cover", symbol: "book.closed")
                                }
                            }
                        }

                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").foregroundStyle(DR.cream.opacity(0.6))
                            TextField("", text: $query, prompt: Text("Search for a cover").foregroundStyle(DR.cream.opacity(0.45)))
                                .font(DR.sans(16))
                                .foregroundStyle(DR.cream)
                                .submitLabel(.search)
                                .autocorrectionDisabled()
                                .onSubmit { Task { await search() } }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .glass(Capsule())

                        if searching {
                            ProgressView().tint(DR.cream).frame(maxWidth: .infinity).padding(.top, 40)
                        } else if results.isEmpty {
                            Text(failed ? "Couldn’t load covers. Check your connection." : "No covers found. Try different words.")
                                .font(DR.sans(14)).foregroundStyle(DR.cream.opacity(0.65))
                        }

                        LazyVGrid(columns: columns, alignment: .leading, spacing: 26) {
                            ForEach(results) { c in
                                Button { Task { await choose(c) } } label: { tile(c) }
                                    .buttonStyle(PressableStyle())
                                    .disabled(applying != nil)
                            }
                        }
                    }
                    .padding(26)
                }
            }
            .navigationTitle("Change cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .task {
            if query.isEmpty {
                query = book.author.isEmpty ? CoverFinder.shortTitle(book.title) : "\(CoverFinder.shortTitle(book.title)) \(book.author)"
                await search()
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    await store.setCover(image, for: book.id)
                    done()
                }
            }
        }
    }

    private func option(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(DR.sans(14, weight: .medium))
            .foregroundStyle(DR.cream)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .glass(Capsule())
    }

    private func tile(_ c: CoverCandidate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                AsyncImage(url: c.thumbURL) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Color.white.opacity(0.06)
                    }
                }
                if applying == c.id {
                    Color.black.opacity(0.45)
                    ProgressView().tint(.white)
                }
            }
            .frame(width: 120, height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 5)
            Text(c.title).font(DR.sans(12, weight: .medium)).foregroundStyle(DR.cream).lineLimit(2)
            Text(c.source).font(DR.sans(11)).foregroundStyle(DR.cream.opacity(0.5))
        }
        .frame(width: 120, alignment: .leading)
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true
        failed = false
        results = await CoverFinder.search(q)
        failed = results.isEmpty
        searching = false
    }

    private func choose(_ c: CoverCandidate) async {
        applying = c.id
        defer { applying = nil }
        if let image = await CoverFinder.download(c.fullURL) {
            await store.setCover(image, for: book.id)
            done()
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func done() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}
