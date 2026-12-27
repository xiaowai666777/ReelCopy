import Foundation

/// Shared with the host-side tests. Selection is keyed by the original path, independent of grouping.
struct PhonePlan: Codable {
    enum Layout: String, CaseIterable, Codable, Identifiable {
        case sessions = "按场次", original = "原目录", flat = "平铺"
        var id: Self { self }
    }
    var project = ""
    var layout: Layout = .sessions
    var gap = 120
    var split = true
    var prefix = false
    var strict = false

    private func formatter(_ format: String) -> DateFormatter {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = format
        return fmt
    }

    func items(_ sessions: [ShootingSession], selection: Set<String>, installation: String,
               sampleOnly: Bool = false) -> [CopyItemRecord] {
        let naming = NamingEngine()
        let folder = naming.sanitize(project)
        let day = formatter("yyyy-MM-dd")
        let time = formatter("yyyyMMdd_HHmmss")
        var used = Set<String>()
        var output = [CopyItemRecord]()
        for session in sessions {
            for asset in session.assets where selection.contains(asset.id) {
                var components = folder.isEmpty ? [] : [folder]
                switch layout {
                case .sessions:
                    let name = naming.sanitize(session.name)
                    components += [day.string(from: session.date), name.isEmpty ? "未命名场次" : name]
                case .original:
                    let original = asset.sourceFolderPath.split(separator: "/").map { naming.sanitize(String($0)) }
                    components += original.filter { !$0.isEmpty }
                case .flat: break
                }
                if split { components.append(asset.fileExtension.uppercased()) }
                let base = (prefix ? time.string(from: asset.captureDate) + "_" : "") + asset.fileName
                var name = base
                var relative = (components + [name]).joined(separator: "/")
                var position = 1
                while !used.insert(relative.lowercased()).inserted {
                    position += 1
                    name = (base as NSString).deletingPathExtension + "_\(position)." + asset.url.pathExtension
                    relative = (components + [name]).joined(separator: "/")
                }
                let identity = [installation, asset.id, relative, String(asset.fileSize)].joined(separator: "\0")
                let key = HashService.sha256Hex(of: Data(identity.utf8))
                let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map {
                    String(key.dropFirst($0.lowerBound).prefix($0.count))
                }
                let id = UUID(uuidString: parts.joined(separator: "-")) ?? UUID()
                output.append(CopyItemRecord(id: id, sourceURL: asset.url, relativePath: relative, fileName: name,
                                             kind: asset.kind, fileSize: asset.fileSize,
                                             sourceModifiedAt: asset.sourceModifiedAt, sessionID: session.id))
                if sampleOnly { return output }
            }
        }
        return output
    }
}
