import Foundation
import AVFoundation
import ImageIO

enum PhoneScanner {
    struct Scan {
        var assets: [MediaAsset] = []
        var issues: [String] = []
    }

    /// Run off the main actor. Directory and metadata failures are isolated per file.
    static func scan(_ root: URL, control: CopyControl, progress: @escaping (Int) -> Void) async throws -> Scan {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                                         .contentModificationDateKey, .creationDateKey]
        var result = Scan()
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                  options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                    result.issues.append("\(url.lastPathComponent)   \(error.localizedDescription)")
                    return true
                  }) else { throw CocoaError(.fileReadNoPermission) }
        let dateFormat = DateFormatter()
        dateFormat.locale = Locale(identifier: "en_US_POSIX")
        dateFormat.dateFormat = "yyyy:MM:dd HH:mm:ss"
        while let url = files.nextObject() as? URL {
            try control.throwIfCancelled()
            do {
                let values = try url.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true { files.skipDescendants(); continue }
                guard values.isRegularFile == true, let kind = MediaKind.kind(for: url) else { continue }
                guard let size = values.fileSize, size > 0 else {
                    result.issues.append("\(url.lastPathComponent)   文件为空或长度未知")
                    continue
                }
                let date: Date
                let origin: CaptureDateSource
                if kind == .video, let recorded = await videoDate(url) {
                    date = recorded
                    origin = .containerMetadata
                } else if kind.isImageIOPreferred, let recorded = imageDate(url, format: dateFormat) {
                    date = recorded
                    origin = .exifOriginal
                } else if let modified = values.contentModificationDate {
                    date = modified
                    origin = .fileModification
                } else {
                    date = values.creationDate ?? Date(timeIntervalSince1970: 0)
                    origin = .fileCreation
                }
                let folder = url.deletingLastPathComponent().pathComponents.dropFirst(root.pathComponents.count)
                result.assets.append(MediaAsset(url: url, kind: kind, fileSize: Int64(size), captureDate: date,
                                               sourceModifiedAt: values.contentModificationDate,
                                               captureDateSource: origin, sourceFolder: folder.joined(separator: "/")))
                if result.assets.count.isMultiple(of: 20) { progress(result.assets.count) }
            } catch { result.issues.append("\(url.lastPathComponent)   \(error.localizedDescription)") }
        }
        try control.throwIfCancelled()
        SessionClassifier.alignSidecars(&result.assets)
        return result
    }

    private static func imageDate(_ url: URL, format: DateFormatter) -> Date? {
        autoreleasepool {
            guard let file = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let tags = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
                  let exif = tags[kCGImagePropertyExifDictionary] as? [CFString: Any],
                  let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
            return format.date(from: date)
        }
    }

    private static func videoDate(_ url: URL) async -> Date? {
        do {
            guard let item = try await AVURLAsset(url: url).load(.creationDate) else { return nil }
            return try await item.load(.dateValue)
        } catch { return nil }
    }
}
