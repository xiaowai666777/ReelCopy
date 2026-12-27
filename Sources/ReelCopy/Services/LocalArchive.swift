import Foundation

/// One JSON file per transfer keeps recovery independent of the removable medium.
final class LocalArchive<Record: Codable>: @unchecked Sendable {
    private let directory: URL
    private let io = DispatchQueue(label: "app.reelcopy.local-archive", qos: .utility)

    init(_ name: String, base: URL? = nil) {
        let parent = base ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = parent.appendingPathComponent("ReelCopy", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    func store(_ record: Record, id: UUID, onError: @escaping (String) -> Void) {
        io.async { [directory] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let path = directory.appendingPathComponent(id.uuidString + ".json")
                try JSONEncoder().encode(record).write(to: path, options: .atomic)
            } catch { onError(error.localizedDescription) }
        }
    }

    func remove(_ id: UUID) {
        io.async { [directory] in
            let path = directory.appendingPathComponent(id.uuidString + ".json")
            if SafeDestination.regularSize(path, singleLink: true) != nil {
                try? FileManager.default.removeItem(at: path)
            }
        }
    }

    func clear() {
        io.async { [directory] in
            let fm = FileManager.default
            guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                        options: .skipsHiddenFiles) else { return }
            for url in urls where url.pathExtension == "json" &&
                UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil &&
                SafeDestination.regularSize(url, singleLink: true) != nil {
                try? fm.removeItem(at: url)
            }
        }
    }

    func load(limit: Int = .max, completion: @escaping ([Record]) -> Void) {
        io.async { [directory] in
            let urls = (try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
            let dated = urls.compactMap { url -> (URL,Date)? in
                guard url.pathExtension == "json", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                      SafeDestination.regularSize(url, singleLink: true) != nil else { return nil }
                let time = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return (url, time ?? .distantPast)
            }.sorted { $0.1 > $1.1 }
            let records = dated.prefix(limit).compactMap { entry -> Record? in
                guard let data = try? Data(contentsOf: entry.0) else { return nil }
                return try? JSONDecoder().decode(Record.self, from: data)
            }
            completion(records)
        }
    }
}
