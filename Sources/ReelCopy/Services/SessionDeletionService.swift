//
//  SessionDeletionService.swift
//  ReelCopy（拓卡）
//
//  场次删除（不可逆）：安全预检（仅可移动卷 / 启动盘拦截 / 路径越界与符号链接拒绝 /
//  拷贝任务冲突拦截）+ 逐个物理删除 + 失败汇总 + 审计日志落盘。
//

import Foundation
import Darwin

// MARK: - 拦截原因

/// 删除场次前被拦截的原因
struct SessionDeleteBlocker: Identifiable, Hashable, Sendable {

    enum Kind: String, Hashable, Sendable {
        case noVolume
        case nonRemovableVolume
        case systemVolume
        case internalDisk
        case bootDisk
        case mountPoint
        case copyTaskConflict
        case noFiles
    }

    let kind: Kind
    /// 一句话结论（用于列表标题）
    var title: String
    /// 展开说明（含卷名、盘符、任务名等具体信息）
    var detail: String

    var id: String { "\(kind.rawValue)-\(title)" }
}

// MARK: - 路径校验问题

/// 待删路径的安全校验问题
struct SessionDeletePathIssue: Identifiable, Hashable, Sendable {
    var path: String
    var reason: String

    var id: String { path }
}

// MARK: - 待删文件

struct SessionDeleteFile: Identifiable, Hashable, Sendable {
    /// 与 MediaAsset.id 一致（标准化绝对路径）
    var id: String
    var path: String
    var fileName: String
    var fileSize: Int64
    var kind: MediaKind
    var isSelected: Bool
    var root: String
    var fileSystem: NSNumber?
    var identifier: NSNumber?
    var modified: Date?
}

// MARK: - 预检结果

struct SessionDeletePreflight: Sendable {

    var sessionID: UUID
    var sessionName: String
    var volumeID: String
    var volumeName: String
    var volumeMountPath: String
    var volumeCapacityText: String

    var assetCount: Int
    var selectedCount: Int
    var totalBytes: Int64

    /// 通过校验、允许删除的文件
    var files: [SessionDeleteFile]
    /// 阻断性拦截（非空时禁止删除）
    var blockers: [SessionDeleteBlocker]
    /// 阻断性路径问题（含越界、符号链接等）
    var pathIssues: [SessionDeletePathIssue]
    /// 非阻断：文件已不存在或不是普通文件，执行时跳过
    var skippable: [SessionDeletePathIssue]

    var isAllowed: Bool { blockers.isEmpty && pathIssues.isEmpty && !files.isEmpty }

    var totalBytesText: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var filesBytesText: String {
        ByteCountFormatter.string(fromByteCount: files.reduce(Int64(0)) { $0 + $1.fileSize },
                                  countStyle: .file)
    }

    var blockedSummary: String {
        guard !blockers.isEmpty || !pathIssues.isEmpty else { return "通过" }
        return (blockers.map(\.title) + pathIssues.map { "路径校验未通过：\($0.reason)" })
            .joined(separator: "；")
    }
}

// MARK: - 逐文件结果

enum SessionDeleteFileStatus: String, Hashable, Sendable {
    case deleted
    case failed
    case cancelled

    var displayName: String {
        switch self {
        case .deleted: return "已删除"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }
}

struct SessionDeleteFileResult: Identifiable, Hashable, Sendable {
    var id: String
    var path: String
    var fileName: String
    var fileSize: Int64
    var kind: MediaKind
    var status: SessionDeleteFileStatus
    var errorMessage: String?

    var fileSizeText: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

// MARK: - 删除结果

struct SessionDeleteOutcome: Sendable {

    var sessionID: UUID
    var sessionName: String
    var volumeName: String
    var volumeMountPath: String
    var startedAt: Date
    var finishedAt: Date
    /// 用户中途取消（已删除的照实统计）
    var cancelled: Bool
    var results: [SessionDeleteFileResult]
    /// 文件已不存在 / 非普通文件而跳过的条目
    var skippable: [SessionDeletePathIssue]
    /// 审计日志文件（落盘位置）
    var auditFileURL: URL?

    var successCount: Int { results.filter { $0.status == .deleted }.count }
    var failureCount: Int { results.filter { $0.status == .failed }.count }
    var cancelledCount: Int { results.filter { $0.status == .cancelled }.count }

    var freedBytes: Int64 {
        results.filter { $0.status == .deleted }.reduce(Int64(0)) { $0 + $1.fileSize }
    }

    var failures: [SessionDeleteFileResult] { results.filter { $0.status == .failed } }

    var deletedPaths: [String] {
        results.filter { $0.status == .deleted }.map(\.path)
    }

    var summaryText: String {
        var parts: [String] = []
        parts.append("成功 \(successCount)")
        if failureCount > 0 { parts.append("失败 \(failureCount)") }
        if cancelledCount > 0 { parts.append("已取消 \(cancelledCount)") }
        parts.append("释放 " + ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    var durationText: String {
        let seconds = max(0, Int(finishedAt.timeIntervalSince(startedAt).rounded()))
        if seconds >= 60 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds) 秒"
    }
}

// MARK: - 取消令牌

/// 跨线程可读写的取消标记（删除循环在后台执行，取消由主线程发起）
final class SessionDeletionCancelToken: @unchecked Sendable {

    private let lock = NSLock()
    private var flag = false

    func requestCancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

// MARK: - 服务

final class SessionDeletionService {

    /// 手输确认文字（与格式化页保持一致的「手输校验」交互）
    static let confirmationPhrase = "删除"
    /// 允许删除的挂载点前缀
    private static let mountPrefix = "/Volumes/"

    var fileManager: FileManager { FileManager.default }

    static func validateConfirmation(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines) == Self.confirmationPhrase
    }

    // MARK: - 预检

    /// 删除前的完整预检：卷是否允许、路径是否安全、是否有拷贝任务占用
    func preflight(session: ShootingSession,
                   volume: StorageVolume?,
                   activeTasks: [CopyTask]) -> SessionDeletePreflight {

        var blockers: [SessionDeleteBlocker] = []
        var pathIssues: [SessionDeletePathIssue] = []
        var skippable: [SessionDeletePathIssue] = []
        var files: [SessionDeleteFile] = []

        // 1) 卷资格
        let mountPath = volume?.mountURL.standardizedFileURL.path ?? ""
        if let volume {
            blockers.append(contentsOf: Self.volumeBlockers(for: volume))
        } else {
            blockers.append(SessionDeleteBlocker(
                kind: .noVolume,
                title: "无法确定素材所在存储卡",
                detail: "请先在左侧选中该场次所在的存储卡并重新扫描后再试。"))
        }

        // 2) 拷贝任务占用（进行中且引用本场次素材）
        let sessionAssetPaths = Set(session.assets.map(\.url.standardizedFileURL.path))
        var conflicting: [String] = []
        for task in activeTasks where !task.status.isFinished {
            let referenced = task.sessionIDs.contains(session.id)
            let itemHit = task.items.contains { sessionAssetPaths.contains($0.sourceURL.standardizedFileURL.path) }
            if referenced || itemHit {
                conflicting.append(task.name)
            }
        }
        if !conflicting.isEmpty {
            blockers.append(SessionDeleteBlocker(
                kind: .copyTaskConflict,
                title: "有 \(conflicting.count) 个拷贝任务正在使用该场次素材",
                detail: "任务：\(conflicting.prefix(3).joined(separator: "、"))"
                    + (conflicting.count > 3 ? " 等" : "")
                    + "。请先等待任务结束或取消任务，再删除场次。"))
        }

        // 3) 逐条路径校验
        let root = mountPath
        for asset in session.assets {
            let rawPath = asset.url.path
            if let reason = Self.blockingViolation(root: root, path: rawPath) {
                pathIssues.append(SessionDeletePathIssue(path: rawPath, reason: reason))
                continue
            }
            if let reason = Self.skipReason(path: rawPath) {
                skippable.append(SessionDeletePathIssue(path: rawPath, reason: reason))
                continue
            }
            guard SafeDestination.matchesSnapshot(asset.url, size: asset.fileSize, modified: asset.sourceModifiedAt),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: rawPath),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.int64Value == asset.fileSize else {
                pathIssues.append(SessionDeletePathIssue(path: rawPath, reason: "源文件在扫描后已改变"))
                continue
            }
            files.append(SessionDeleteFile(id: asset.id,
                                           path: rawPath,
                                           fileName: asset.fileName,
                                           fileSize: asset.fileSize,
                                           kind: asset.kind,
                                           isSelected: asset.isSelected,
                                           root: root,
                                           fileSystem: attrs[.systemNumber] as? NSNumber,
                                           identifier: attrs[.systemFileNumber] as? NSNumber,
                                           modified: attrs[.modificationDate] as? Date))
        }

        if !pathIssues.isEmpty {
            blockers.append(SessionDeleteBlocker(
                kind: .internalDisk,
                title: "有 \(pathIssues.count) 个素材路径未通过安全校验",
                detail: "路径不在该卷根目录内、包含「..」越界或经过符号链接，已拒绝删除。"))
        }

        let selectedCount = session.assets.filter { $0.isSelected }.count
        if files.isEmpty && pathIssues.isEmpty {
            blockers.append(SessionDeleteBlocker(
                kind: .noFiles,
                title: "该场次没有可删除的素材",
                detail: session.assets.isEmpty
                    ? "场次内已经没有任何素材。"
                    : "场次内素材在存储卡上已不存在。"))
        }

        return SessionDeletePreflight(sessionID: session.id,
                                      sessionName: session.name,
                                      volumeID: session.volumeID ?? volume?.id ?? "",
                                      volumeName: volume?.name ?? "未知存储卡",
                                      volumeMountPath: mountPath,
                                      volumeCapacityText: volume?.capacitySummary ?? "",
                                      assetCount: session.assets.count,
                                      selectedCount: selectedCount,
                                      totalBytes: session.totalBytes,
                                      files: files,
                                      blockers: blockers,
                                      pathIssues: pathIssues,
                                      skippable: skippable)
    }

    /// 卷资格校验：仅允许可移除 / 可推出的外接存储卡
    private static func volumeBlockers(for volume: StorageVolume) -> [SessionDeleteBlocker] {
        var blockers: [SessionDeleteBlocker] = []

        if volume.isSystemVolume {
            blockers.append(SessionDeleteBlocker(
                kind: .systemVolume,
                title: "「\(volume.name)」是系统盘，已禁止删除",
                detail: "系统盘与启动盘不做任何文件删除操作。"))
        }
        // 内置「固定」磁盘（机身硬盘、系统数据卷）一律拦截；
        // 机身读卡器上的 SD 卡虽报 Internal=true，但 Removable=true，属于正常存储卡，放行。
        if volume.isInternal && !volume.isRemovable {
            blockers.append(SessionDeleteBlocker(
                kind: .internalDisk,
                title: "「\(volume.name)」是内置磁盘，已禁止删除",
                detail: "该卷位于机身内置硬盘且不可移除，只有可移动的存储卡才允许删除场次素材。"))
        }
        if !(volume.isRemovable || volume.isEjectable) {
            blockers.append(SessionDeleteBlocker(
                kind: .nonRemovableVolume,
                title: "「\(volume.name)」不可移除，已禁止删除",
                detail: "该卷既不可移除也不可推出，不属于存储卡。"))
        }

        let path = volume.mountURL.standardizedFileURL.path
        if path == "/" || !path.hasPrefix(mountPrefix) || path.count <= mountPrefix.count {
            blockers.append(SessionDeleteBlocker(
                kind: .mountPoint,
                title: "「\(volume.name)」挂载点不在 /Volumes 下",
                detail: "挂载点 \(path.isEmpty ? "（空）" : path) 疑似系统目录，已拦截。"))
        }
        if path.contains("/System") || path.contains("/Applications") {
            blockers.append(SessionDeleteBlocker(
                kind: .mountPoint,
                title: "「\(volume.name)」挂载点位于系统目录内",
                detail: "挂载点 \(path) 位于系统目录内，已拦截。"))
        }

        if !FormatService.isCurrentVolume(volume) {
            blockers.append(SessionDeleteBlocker(kind: .mountPoint, title: "无法确认原存储卡",
                                                 detail: "设备或挂载路径已改变，请重新插卡并扫描。"))
        }
        if let bootDisk = FormatService.bootDiskIdentifier() {
            let targetDisk = FormatService.baseDiskIdentifier(FormatService.deviceIdentifier(for: volume) ?? volume.id)
            if let targetDisk, targetDisk == bootDisk {
                blockers.append(SessionDeleteBlocker(
                    kind: .bootDisk,
                    title: "「\(volume.name)」与启动盘同属 \(bootDisk)",
                    detail: "该卷与启动盘位于同一物理盘，删除操作会波及系统数据，已拦截。"))
            }
        }

        return blockers
    }

    // MARK: - 路径校验

    /// 阻断性校验：返回 nil 表示通过
    static func blockingViolation(root: String, path: String) -> String? {
        let rootPath = Self.normalizedRoot(root)
        guard !rootPath.isEmpty else { return "未获取到该卷根目录" }

        if path.isEmpty { return "路径为空" }
        if path.split(separator: "/").contains("..") { return "路径包含「..」越界跳转" }

        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard Self.isInside(root: rootPath, path: standardized) else {
            return "路径不在该卷根目录 \(rootPath) 内"
        }

        if containsSymlink(root: rootPath, path: standardized) {
            return "路径中存在符号链接，拒绝跟随删除"
        }
        return nil
    }

    /// 非阻断校验：返回非 nil 表示执行时跳过
    private static func skipReason(path: String) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return "文件已不存在"
        }
        if isDirectory.boolValue { return "目标是目录，不按文件删除" }
        return nil
    }

    private static func normalizedRoot(_ root: String) -> String {
        var value = URL(fileURLWithPath: root).standardizedFileURL.path
        while value.count > 1 && value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    static func isInside(root: String, path: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    /// 从卷根逐级检查路径组件是否为符号链接（不跟随链接）
    private static func containsSymlink(root: String, path: String) -> Bool {
        guard path.count > root.count else { return false }
        let relative = String(path.dropFirst(root.count))
        var current = root
        for component in relative.split(separator: "/") {
            current += "/" + component
            if let attributes = try? FileManager.default.attributesOfItem(atPath: current),
               let type = attributes[.type] as? FileAttributeType,
               type == .typeSymbolicLink {
                return true
            }
        }
        return false
    }

    // MARK: - 执行删除

    /// 逐个物理删除（后台执行，失败不中断整体）
    static func delete(files: [SessionDeleteFile],
                       token: SessionDeletionCancelToken,
                       onProgress: @escaping (Int) -> Void) async -> [SessionDeleteFileResult] {

        var results: [SessionDeleteFileResult] = []
        results.reserveCapacity(files.count)

        for (index, file) in files.enumerated() {
            if token.isCancelled {
                for rest in files[index...] {
                    results.append(SessionDeleteFileResult(id: rest.id,
                                                           path: rest.path,
                                                           fileName: rest.fileName,
                                                           fileSize: rest.fileSize,
                                                           kind: rest.kind,
                                                           status: .cancelled,
                                                           errorMessage: "已取消，未执行删除"))
                }
                break
            }

            let result = remove(file: file)
            results.append(result)
            onProgress(index + 1)
        }
        return results
    }

    private static func remove(file: SessionDeleteFile) -> SessionDeleteFileResult {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) else {
            return SessionDeleteFileResult(id: file.id,
                                           path: file.path,
                                           fileName: file.fileName,
                                           fileSize: file.fileSize,
                                           kind: file.kind,
                                           status: .failed,
                                           errorMessage: "文件已不存在")
        }
        if isDirectory.boolValue {
            return SessionDeleteFileResult(id: file.id,
                                           path: file.path,
                                           fileName: file.fileName,
                                           fileSize: file.fileSize,
                                           kind: file.kind,
                                           status: .failed,
                                           errorMessage: "目标是目录，已拒绝删除")
        }
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard blockingViolation(root: file.root, path: file.path) == nil,
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.int64Value == file.fileSize,
                  (attrs[.systemNumber] as? NSNumber) == file.fileSystem,
                  (attrs[.systemFileNumber] as? NSNumber) == file.identifier,
                  (attrs[.modificationDate] as? Date) == file.modified else {
                return SessionDeleteFileResult(id: file.id, path: file.path, fileName: file.fileName,
                    fileSize: file.fileSize, kind: file.kind, status: .failed, errorMessage: "预检后文件发生变化，已拒绝删除")
            }
            // unlink rejects directories, including a directory substituted after the check.
            guard unlink(file.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return SessionDeleteFileResult(id: file.id,
                                           path: file.path,
                                           fileName: file.fileName,
                                           fileSize: file.fileSize,
                                           kind: file.kind,
                                           status: .deleted,
                                           errorMessage: nil)
        } catch {
            return SessionDeleteFileResult(id: file.id,
                                           path: file.path,
                                           fileName: file.fileName,
                                           fileSize: file.fileSize,
                                           kind: file.kind,
                                           status: .failed,
                                           errorMessage: Self.describe(error))
        }
    }

    /// 把系统错误翻译成中文原因
    static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileWriteNoPermissionError: return "权限不足，无法删除"
            case NSFileWriteVolumeReadOnlyError: return "该卷为只读，无法删除"
            case NSFileWriteFileExistsError, NSFileReadUnknownError: return "文件当前状态异常，无法删除"
            case NSFileNoSuchFileError: return "文件已不存在"
            case NSFileWriteUnsupportedSchemeError: return "文件系统不支持该删除操作"
            default: break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch nsError.code {
            case Int(EPERM): return "操作不被允许（可能被锁定或被占用）"
            case Int(EACCES): return "权限不足，无法删除"
            case Int(EBUSY): return "文件正被其他程序占用"
            case Int(EROFS): return "该卷为只读，无法删除"
            case Int(ENOTEMPTY): return "目录非空，无法删除"
            case Int(ENOENT): return "文件已不存在"
            default: break
            }
        }
        return nsError.localizedDescription
    }

    // MARK: - 审计日志

    /// 审计日志目录（应用支持目录，无需额外授权弹窗）
    static var auditDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ReelCopy", isDirectory: true)
            .appendingPathComponent("审计日志", isDirectory: true)
    }

    /// 写审计日志并返回落盘路径（后台线程调用）
    @discardableResult
    static func writeAuditLog(outcome: SessionDeleteOutcome) -> URL? {
        let directory = auditDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        var lines: [String] = []
        lines.append("ReelCopy（拓卡）场次删除审计日志")
        lines.append(String(repeating: "=", count: 48))
        lines.append("操作类型：删除场次（素材从存储卡物理删除，不可逆）")
        lines.append("场次名称：\(outcome.sessionName)")
        lines.append("存储卡：\(outcome.volumeName)（\(outcome.volumeMountPath)）")
        lines.append("开始时间：\(CopyLog.dateTimeFormatter.string(from: outcome.startedAt))")
        lines.append("结束时间：\(CopyLog.dateTimeFormatter.string(from: outcome.finishedAt))")
        lines.append("耗时：\(outcome.durationText)")
        lines.append("文件总数：\(outcome.results.count)（成功 \(outcome.successCount) / 失败 \(outcome.failureCount)"
            + (outcome.cancelledCount > 0 ? " / 已取消 \(outcome.cancelledCount)" : "") + "）")
        lines.append("释放空间：\(ByteCountFormatter.string(fromByteCount: outcome.freedBytes, countStyle: .file))")
        if outcome.cancelled {
            lines.append("备注：操作被用户中途取消，上表为取消前的实际执行结果。")
        }
        lines.append("")

        lines.append("逐文件结果")
        lines.append(String(repeating: "-", count: 48))
        for result in outcome.results {
            var line = "\(result.status.displayName)\t\(result.path)\t\(result.fileSizeText)"
            if let message = result.errorMessage {
                line += "\t原因：\(message)"
            }
            lines.append(line)
        }
        lines.append("")

        if !outcome.skippable.isEmpty {
            lines.append("已跳过（校验时判定无需删除）")
            lines.append(String(repeating: "-", count: 48))
            for item in outcome.skippable {
                lines.append("跳过\t\(item.path)\t原因：\(item.reason)")
            }
            lines.append("")
        }

        lines.append("失败清单")
        lines.append(String(repeating: "-", count: 48))
        if outcome.failures.isEmpty {
            lines.append("无")
        } else {
            for failure in outcome.failures {
                lines.append("\(failure.fileName)\t\(failure.fileSizeText)\t\(failure.errorMessage ?? "未知原因")")
                lines.append("    路径：\(failure.path)")
            }
        }
        lines.append("")
        lines.append("由 ReelCopy 生成")

        let stamp = Self.fileStampFormatter.string(from: outcome.finishedAt)
        let fileURL = directory.appendingPathComponent("场次删除-\(stamp).txt")
        do {
            try lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            return nil
        }
    }

    static let fileStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}
