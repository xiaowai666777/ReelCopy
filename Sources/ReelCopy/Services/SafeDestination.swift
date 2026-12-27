import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A verified file is published by a same-directory move. Completed media are never opened for writing.
enum SafeDestination {
    #if os(macOS)
    static func volumeID(at url: URL) -> String? {
        let fresh = URL(fileURLWithPath: url.path)
        return try? fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    static func checkVolume(at url: URL, expected: String?) throws {
        guard let expected else { return }
        guard volumeID(at: url) == expected else {
            throw CopyEngineError.destinationUnwritable(path: url.path, reason: "存储设备已更换或断开，请连接原设备")
        }
    }
    #endif

    static func matchesSnapshot(_ url: URL, size: Int64, modified: Date?) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.size] as? NSNumber)?.int64Value == size else { return false }
        guard let modified else { return true }
        guard let actual = attrs[.modificationDate] as? Date else { return false }
        return abs(actual.timeIntervalSince(modified)) < 0.001
    }

    static func contains(_ directory: URL, _ file: URL) -> Bool {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let path = file.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        return path.starts(with: root) { $0.caseInsensitiveCompare($1) == .orderedSame }
    }

    static func validate(source: URL, destination: URL) throws {
        if contains(source, destination) || contains(destination, source) {
            throw CopyEngineError.destinationUnwritable(path: destination.path, reason: "来源和保存位置不能重叠")
        }
    }

    static func child(root: URL, relative: String) throws -> URL {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") }) else {
            throw CopyEngineError.destinationUnwritable(path: relative, reason: "保存路径无效")
        }
        var url = root
        for part in parts {
            url.appendPathComponent(String(part))
            if isLink(url) {
                throw CopyEngineError.destinationUnwritable(path: url.path, reason: "保存路径包含符号链接")
            }
        }
        guard contains(root, url) else {
            throw CopyEngineError.destinationUnwritable(path: url.path, reason: "超出所选目录")
        }
        return url
    }

    static func isLink(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    static func stage(for destination: URL, itemID: UUID) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".reelcopy-\(itemID.uuidString).partial")
    }

    static func regularSize(_ url: URL, singleLink: Bool = false) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
        if singleLink, let count = attrs[.referenceCount] as? NSNumber, count.intValue > 1 { return nil }
        return (attrs[.size] as? NSNumber)?.int64Value
    }

    static func numbered(_ url: URL, index: Int) -> URL {
        guard index > 1 else { return url }
        let ext = url.pathExtension
        let name = url.deletingPathExtension().lastPathComponent + "_\(index)" + (ext.isEmpty ? "" : ".\(ext)")
        return url.deletingLastPathComponent().appendingPathComponent(name)
    }

    static func publish(_ stage: URL, to desired: URL, control: CopyControl?) throws -> URL {
        for index in 1...100_000 {
            try control?.waitUntilResumed()
            let candidate = numbered(desired, index: index)
            if FileManager.default.fileExists(atPath: candidate.path) || isLink(candidate) { continue }
            #if canImport(Darwin)
            // The kernel, not the existence check, arbitrates a simultaneous name collision.
            let rc = stage.withUnsafeFileSystemRepresentation { source in
                candidate.withUnsafeFileSystemRepresentation { target in
                    renamex_np(source!, target!, UInt32(RENAME_EXCL))
                }
            }
            if rc == 0 { return candidate }
            let reason = errno
            if reason == EEXIST { continue }
            guard reason == ENOTSUP || reason == EINVAL || reason == ENOSYS else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(reason))
            }
            #endif
            // File providers that lack renamex_np still support Foundation's non-overwriting move.
            do {
                try FileManager.default.moveItem(at: stage, to: candidate)
                return candidate
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CopyEngineError.destinationUnwritable(path: desired.path, reason: "可用的文件名已耗尽")
    }

    static func handle(for stage: URL, resumeAt offset: Int64) throws -> FileHandle {
        if offset > 0 {
            guard regularSize(stage, singleLink: true) == offset else {
                throw CopyEngineError.destinationUnwritable(path: stage.path, reason: "断点文件已改变")
            }
        }
        #if canImport(Darwin)
        let flags = O_RDWR | O_NOFOLLOW | (offset > 0 ? 0 : O_CREAT | O_EXCL)
        let fd = stage.withUnsafeFileSystemRepresentation { Darwin.open($0!, flags, mode_t(0o600)) }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let result = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_nlink == 1, info.st_size == offset,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            try? result.close()
            throw CopyEngineError.destinationUnwritable(path: stage.path, reason: "临时文件不可安全续写")
        }
        return result
        #else
        if offset == 0 { try Data().write(to: stage, options: .withoutOverwriting) }
        return try FileHandle(forUpdating: stage)
        #endif
    }
}
