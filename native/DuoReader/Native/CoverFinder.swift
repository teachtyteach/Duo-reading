import Foundation
import UIKit

/// A cover found online.
struct CoverCandidate: Identifiable, Hashable {
    let id: String
    let title: String
    let author: String
    let thumbURL: URL
    let fullURL: URL
    let source: String
}

/// Looks up book covers. Apple Books artwork comes first (it's usually the sharpest, and can be
/// fetched at full size); Open Library fills in the rest.
enum CoverFinder {
    static func search(_ query: String) async -> [CoverCandidate] {
        async let apple = appleBooks(query, limit: 18)
        async let library = openLibrary(query, limit: 12)
        let a = await apple
        let b = await library
        return a + b
    }

    /// The best cover for a book: a matching Apple Books cover at full size, else Open Library's.
    static func best(title: String, author: String) async -> UIImage? {
        let wanted = simplify(shortTitle(title))
        guard !wanted.isEmpty else { return nil }
        let query = author.isEmpty ? shortTitle(title) : "\(shortTitle(title)) \(author)"
        for candidate in await appleBooks(query, limit: 10) where matches(candidate.title, wanted) {
            if let image = await download(candidate.fullURL), image.size.height >= 800 { return image }
        }
        for candidate in await openLibrary(query, limit: 6) where matches(candidate.title, wanted) {
            if let image = await download(candidate.fullURL), image.size.height >= 500 { return image }
        }
        return nil
    }

    static func download(_ url: URL) async -> UIImage? {
        guard let result = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: result.0), image.size.width > 60 else { return nil }
        return image
    }

    // MARK: - Sources

    private static func appleBooks(_ query: String, limit: Int) async -> [CoverCandidate] {
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [URLQueryItem(name: "term", value: query), URLQueryItem(name: "media", value: "ebook"),
                            URLQueryItem(name: "limit", value: String(limit))]
        guard let url = parts.url,
              let result = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let items = json["results"] as? [[String: Any]] else { return [] }
        return items.compactMap { item -> CoverCandidate? in
            guard let art = item["artworkUrl100"] as? String, art.contains("100x100") else { return nil }
            // Apple serves the same artwork at any size up to the original.
            guard let thumb = URL(string: art.replacingOccurrences(of: "100x100", with: "400x400")),
                  let full = URL(string: art.replacingOccurrences(of: "100x100", with: "2400x2400")) else { return nil }
            let id = (item["trackId"] as? Int).map { "apple:\($0)" } ?? "apple:\(art)"
            return CoverCandidate(id: id, title: item["trackName"] as? String ?? "",
                                  author: item["artistName"] as? String ?? "",
                                  thumbURL: thumb, fullURL: full, source: "Apple Books")
        }
    }

    private static func openLibrary(_ query: String, limit: Int) async -> [CoverCandidate] {
        var parts = URLComponents(string: "https://openlibrary.org/search.json")!
        parts.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: String(limit)),
                            URLQueryItem(name: "fields", value: "title,author_name,cover_i")]
        guard let url = parts.url,
              let result = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let docs = json["docs"] as? [[String: Any]] else { return [] }
        return docs.compactMap { doc -> CoverCandidate? in
            guard let cover = doc["cover_i"] as? Int,
                  let thumb = URL(string: "https://covers.openlibrary.org/b/id/\(cover)-M.jpg"),
                  let full = URL(string: "https://covers.openlibrary.org/b/id/\(cover)-L.jpg") else { return nil }
            return CoverCandidate(id: "ol:\(cover)", title: doc["title"] as? String ?? "",
                                  author: (doc["author_name"] as? [String])?.first ?? "",
                                  thumbURL: thumb, fullURL: full, source: "Open Library")
        }
    }

    // MARK: - Matching

    /// "Razor Girl: A Novel" → "Razor Girl"
    static func shortTitle(_ title: String) -> String {
        let cut = title.split(whereSeparator: { $0 == ":" || $0 == ";" || $0 == "(" }).first.map(String.init) ?? title
        return cut.trimmingCharacters(in: .whitespaces)
    }

    private static func simplify(_ s: String) -> String {
        var t = s.lowercased()
        for prefix in ["the ", "a ", "an "] where t.hasPrefix(prefix) { t = String(t.dropFirst(prefix.count)) }
        return t.filter { $0.isLetter || $0.isNumber }
    }

    private static func matches(_ found: String, _ wanted: String) -> Bool {
        let f = simplify(shortTitle(found))
        return !f.isEmpty && (f == wanted || f.hasPrefix(wanted) || wanted.hasPrefix(f))
    }
}
