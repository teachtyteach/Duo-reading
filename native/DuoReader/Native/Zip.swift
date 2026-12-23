import Foundation
import Compression

/// Reads files out of a zip archive (an EPUB is a zip).
struct ZipArchive {
    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localOffset: Int
    }

    enum ZipError: Error { case notZip }

    private let bytes: [UInt8]
    private(set) var entries: [String: Entry] = [:]

    init(data: Data) throws {
        bytes = [UInt8](data)
        guard bytes.count > 22 else { throw ZipError.notZip }

        // Find the end-of-central-directory record, searching back from the end.
        var eocd = -1
        var i = bytes.count - 22
        let stop = max(0, bytes.count - 22 - 65_557)
        while i >= stop {
            if u32(i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }

        let count = Int(u16(eocd + 10))
        var p = Int(u32(eocd + 16))
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(p) == 0x0201_4b50 else { break }
            let method = u16(p + 10)
            let compressed = Int(u32(p + 20))
            let size = Int(u32(p + 24))
            let nameLength = Int(u16(p + 28))
            let extraLength = Int(u16(p + 30))
            let commentLength = Int(u16(p + 32))
            let local = Int(u32(p + 42))
            guard p + 46 + nameLength <= bytes.count else { break }
            let nameBytes = bytes[(p + 46)..<(p + 46 + nameLength)]
            let name = String(decoding: nameBytes, as: UTF8.self)
            entries[name] = Entry(name: name, method: method, compressedSize: compressed, size: size, localOffset: local)
            p += 46 + nameLength + extraLength + commentLength
        }
        if entries.isEmpty { throw ZipError.notZip }
    }

    /// Finds an entry by path, ignoring case if there is no exact match.
    func entry(_ path: String) -> Entry? {
        if let e = entries[path] { return e }
        let lower = path.lowercased()
        return entries.first { $0.key.lowercased() == lower }?.value
    }

    func data(_ path: String) -> Data? {
        guard let e = entry(path) else { return nil }
        guard e.size < 300_000_000 else { return nil }
        let h = e.localOffset
        guard h + 30 <= bytes.count, u32(h) == 0x0403_4b50 else { return nil }
        let start = h + 30 + Int(u16(h + 26)) + Int(u16(h + 28))
        let end = start + e.compressedSize
        guard end <= bytes.count, start <= end else { return nil }
        let slice = bytes[start..<end]
        switch e.method {
        case 0:
            return Data(slice)
        case 8:
            return Self.inflate(Array(slice), size: e.size)
        default:
            return nil
        }
    }

    func string(_ path: String) -> String? {
        guard let d = data(path) else { return nil }
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1)
    }

    private static func inflate(_ source: [UInt8], size: Int) -> Data? {
        if size == 0 { return Data() }
        if source.isEmpty { return nil }
        var out = [UInt8](repeating: 0, count: size)
        let written = source.withUnsafeBufferPointer { src -> Int in
            out.withUnsafeMutableBufferPointer { dst -> Int in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return 0 }
                return compression_decode_buffer(d, size, s, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return Data(out[0..<written])
    }

    private func u16(_ i: Int) -> UInt16 {
        UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
    }

    private func u32(_ i: Int) -> UInt32 {
        UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
    }
}
