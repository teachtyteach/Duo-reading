import Foundation

/// Keeps notes, progress, and books the same on every device signed in to your iCloud account.
/// Reading data rides in iCloud key-value storage; book files live in the app's iCloud Drive folder.
final class CloudSync: NSObject {
    static let shared = CloudSync()
    private let store = NSUbiquitousKeyValueStore.default
    private let queue = DispatchQueue(label: "duoreader.cloud", qos: .utility)
    private var booksFolder: URL?

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged(_:)),
                                               name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store)
        store.synchronize()
        queue.async {
            if let root = FileManager.default.url(forUbiquityContainerIdentifier: nil) {
                let folder = root.appendingPathComponent("Documents/Books", isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                self.booksFolder = folder
            }
        }
    }

    // MARK: Reading data

    func put(key: String, value: String) {
        guard key.hasPrefix("dr."), value.utf8.count < 900_000 else { return }
        store.set(value, forKey: key)
    }

    /// Sends everything iCloud has to the reader, which merges it with what's on this device.
    func pullAll() {
        send(keys: Array(store.dictionaryRepresentation.keys))
    }

    @objc private func storeChanged(_ note: Notification) {
        let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
        send(keys: keys)
    }

    private func send(keys: [String]) {
        var out: [String: String] = [:]
        for key in keys where key.hasPrefix("dr.") {
            if let value = store.string(forKey: key) { out[key] = value }
        }
        guard !out.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: out),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            NativeBridge.shared.send("window.duoSyncIn && window.duoSyncIn(\(json))")
        }
    }

    // MARK: Book files

    private func reply(_ script: String) {
        DispatchQueue.main.async { NativeBridge.shared.send(script) }
    }

    func saveBook(id: String, meta: String, data: Data, cover: Data?) {
        queue.async {
            guard let folder = self.booksFolder else { return }
            let coordinator = NSFileCoordinator()
            let files: [(String, Data)] = [("\(id).book", data), ("\(id).json", Data(meta.utf8))] + (cover.map { [("\(id).cover", $0)] } ?? [])
            for (name, contents) in files {
                let url = folder.appendingPathComponent(name)
                var error: NSError?
                coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
                    try? contents.write(to: target, options: .atomic)
                }
            }
        }
    }

    func deleteBook(id: String) {
        queue.async {
            guard let folder = self.booksFolder else { return }
            for ext in ["book", "json", "cover"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).\(ext)"))
            }
        }
    }

    /// Lists books in iCloud. Files not downloaded yet start downloading and show up next time.
    func listBooks() {
        queue.async {
            guard let folder = self.booksFolder else {
                self.reply("window.duoCloudList && window.duoCloudList(null)")
                return
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            var metas: [Any] = []
            for name in names {
                if name.hasPrefix("."), name.hasSuffix(".icloud") {
                    let real = String(name.dropFirst().dropLast(".icloud".count))
                    try? FileManager.default.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(real))
                    continue
                }
                guard name.hasSuffix(".json"),
                      let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                      let meta = try? JSONSerialization.jsonObject(with: data) else { continue }
                let id = String(name.dropLast(5))
                let ready = FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(id).book").path)
                if !ready { try? FileManager.default.startDownloadingUbiquitousItem(at: folder.appendingPathComponent("\(id).book")) }
                metas.append(["id": id, "meta": meta, "ready": ready])
            }
            guard let out = try? JSONSerialization.data(withJSONObject: metas),
                  let json = String(data: out, encoding: .utf8) else { return }
            self.reply("window.duoCloudList && window.duoCloudList(\(json))")
        }
    }

    func getBook(id: String) {
        queue.async {
            guard let folder = self.booksFolder,
                  let data = try? Data(contentsOf: folder.appendingPathComponent("\(id).book")) else {
                self.reply("window.duoCloudBook && window.duoCloudBook(\(NativeBridge.js(id)), null, null)")
                return
            }
            let cover = try? Data(contentsOf: folder.appendingPathComponent("\(id).cover"))
            let coverArg = cover.map { NativeBridge.js($0.base64EncodedString()) } ?? "null"
            self.reply("window.duoCloudBook && window.duoCloudBook(\(NativeBridge.js(id)), \(NativeBridge.js(data.base64EncodedString())), \(coverArg))")
        }
    }
}
