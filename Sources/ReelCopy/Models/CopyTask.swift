//
//  CopyTask.swift
//  ReelCopy（拓卡）
//
//  拷贝任务模型：源卷、目标目录、命名规则、状态机、进度快照与统计。
//

import Foundation

// MARK: - 任务状态

enum CopyTaskStatus: String, Codable, CaseIterable, Hashable {
    case pending
    case preparing
    case running
    case paused
    case cancelling
    case cancelled
    case completed
    case failed

    var displayName: String {
        switch self {
        case .pending: return "等待中"
        case .preparing: return "准备中"
        case .running: return "拷贝中"
        case .paused: return "已暂停"
        case .cancelling: return "取消中"
        case .cancelled: return "已取消"
        case .completed: return "已完成"
        case .failed: return "失败"
        }
    }

    var isActive: Bool {
        switch self {
        case .preparing, .running, .paused, .cancelling: return true
        default: return false
        }
    }

    var isFinished: Bool {
        switch self {
        case .completed, .cancelled, .failed: return true
        default: return false
        }
    }

    var canPause: Bool { self == .running }
    var canResume: Bool { self == .paused }
    var canCancel: Bool { self == .pending || self == .preparing || self == .running || self == .paused }
}

// MARK: - 校验模式

enum VerificationMode: String, Codable, CaseIterable, Identifiable, Hashable {
    /// 不校验
    case off
    /// 拷贝边算源哈希，拷贝完成后重读目标比对 SHA-256
    case sha256
    /// 严格：回读目标，并额外复读源文件
    case strict

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "关闭"
        case .sha256: return "SHA-256"
        case .strict: return "严格（额外复读源文件）"
        }
    }

    var detailText: String {
        switch self {
        case .off: return "仅拷贝，不做完整性校验"
        case .sha256: return "拷贝完成后比对源与目标的 SHA-256"
        case .strict: return "回读目标并额外复读源文件，三次 SHA-256 必须一致"
        }
    }

    var isEnabled: Bool { self != .off }
}

// MARK: - 格式子文件夹策略

enum FormatSubfolderPolicy: String, Codable, CaseIterable, Identifiable, Hashable {
    /// 单格式时询问
    case ask
    case always
    case never

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ask: return "单一格式时询问"
        case .always: return "始终创建格式子文件夹"
        case .never: return "从不创建格式子文件夹"
        }
    }
}

// MARK: - 进度快照

struct CopyProgressSnapshot: Codable, Hashable {
    var totalBytes: Int64 = 0
    var copiedBytes: Int64 = 0
    var totalItems: Int = 0
    var completedItems: Int = 0
    var failedItems: Int = 0
    var skippedItems: Int = 0
    var bytesPerSecond: Double = 0
    var currentFileName: String = ""
    /// 准备阶段可见文案（如「正在建立去重索引…」）；进入写入阶段后清空
    var phaseText: String?
    var startedAt: Date?

    /// 总体进度 0...1
    var fraction: Double {
        guard totalBytes > 0 else {
            guard totalItems > 0 else { return 0 }
            return min(1, Double(completedItems) / Double(totalItems))
        }
        return min(1, max(0, Double(copiedBytes) / Double(totalBytes)))
    }

    /// 剩余时间（秒），未知返回 nil
    var estimatedRemaining: TimeInterval? {
        guard bytesPerSecond > 1, totalBytes > copiedBytes else { return nil }
        return Double(totalBytes - copiedBytes) / bytesPerSecond
    }

    var speedText: String {
        guard bytesPerSecond > 0 else { return "—" }
        return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
    }

    var remainingText: String {
        guard let estimatedRemaining, estimatedRemaining.isFinite else { return "—" }
        let seconds = Int(estimatedRemaining.rounded())
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    var progressText: String {
        "\(completedItems + skippedItems + failedItems)/\(totalItems)"
    }

    var bytesText: String {
        let copied = ByteCountFormatter.string(fromByteCount: copiedBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "\(copied) / \(total)"
    }
}

// MARK: - 任务

struct CopyTask: Identifiable, Hashable, Codable {

    let id: UUID
    var name: String

    var sourceVolumeID: String
    var sourceVolumeName: String
    var sourceRootURL: URL
    var destinationRootURL: URL
    var sourceVolumeUUID: String?
    var destinationVolumeUUID: String?

    /// 参与本次任务的场次
    var sessionIDs: [UUID]

    var namingRule: NamingRule
    var createFormatSubfolders: Bool
    var verificationMode: VerificationMode
    var autoEjectWhenDone: Bool
    var maxRetryCount: Int
    var chunkSizeBytes: Int?
    var preserveTimestamps: Bool?
    var enableHashDedup: Bool?

    var status: CopyTaskStatus
    var items: [CopyItemRecord]
    var progress: CopyProgressSnapshot

    var createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?

    init(id: UUID = UUID(),
         name: String,
         sourceVolumeID: String,
         sourceVolumeName: String,
         sourceRootURL: URL,
         destinationRootURL: URL,
         sourceVolumeUUID: String? = nil,
         destinationVolumeUUID: String? = nil,
         sessionIDs: [UUID] = [],
         namingRule: NamingRule = NamingRule.defaultRule(),
         createFormatSubfolders: Bool = false,
         verificationMode: VerificationMode = .sha256,
         autoEjectWhenDone: Bool = false,
         maxRetryCount: Int = 3,
         chunkSizeBytes: Int? = nil,
         preserveTimestamps: Bool? = nil,
         enableHashDedup: Bool? = nil,
         status: CopyTaskStatus = .pending,
         items: [CopyItemRecord] = [],
         progress: CopyProgressSnapshot = CopyProgressSnapshot(),
         createdAt: Date = Date(),
         startedAt: Date? = nil,
         finishedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.sourceVolumeID = sourceVolumeID
        self.sourceVolumeName = sourceVolumeName
        self.sourceRootURL = sourceRootURL
        self.destinationRootURL = destinationRootURL
        self.sourceVolumeUUID = sourceVolumeUUID
        self.destinationVolumeUUID = destinationVolumeUUID
        self.sessionIDs = sessionIDs
        self.namingRule = namingRule
        self.createFormatSubfolders = createFormatSubfolders
        self.verificationMode = verificationMode
        self.autoEjectWhenDone = autoEjectWhenDone
        self.maxRetryCount = maxRetryCount
        self.chunkSizeBytes = chunkSizeBytes
        self.preserveTimestamps = preserveTimestamps
        self.enableHashDedup = enableHashDedup
        self.status = status
        self.items = items
        self.progress = progress
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    // MARK: - 统计

    var totalItems: Int { items.count }

    var totalBytes: Int64 {
        items.reduce(into: Int64(0)) { $0 += $1.fileSize }
    }

    var completedItems: Int { items.filter { $0.status == .completed }.count }
    var skippedItems: Int { items.filter { $0.status == .skipped }.count }
    var failedItems: Int { items.filter { $0.status == .failed }.count }
    var pendingItems: Int { items.filter { $0.status == .pending }.count }

    /// 源文件异常（重试后仍失败）清单
    var abnormalItems: [CopyItemRecord] {
        items.filter { $0.isSourceSuspected }
    }

    var canPause: Bool { status.canPause }
    var canResume: Bool { status.canResume }
    var canCancel: Bool { status.canCancel }

    var destinationDisplayPath: String {
        destinationRootURL.path
    }

    /// 真实落盘目录：所有条目目标路径的最深公共父目录。
    /// 落盘结构是「目标根目录 / 大类 / 场次 / 格式 / 相机原始文件名」，
    /// 只展示根目录会让用户在根下面再翻 2～4 层才看到文件，感知成「拷贝完什么也没有」。
    var landingDirectoryURL: URL {
        let directories = items.map { item -> [String] in
            let target = item.destinationURL ?? destinationRootURL.appendingPathComponent(item.relativePath)
            return target.deletingLastPathComponent().standardizedFileURL.pathComponents
        }
        guard var shared = directories.first else { return destinationRootURL }
        for components in directories.dropFirst() {
            var matched = 0
            while matched < shared.count, matched < components.count, shared[matched] == components[matched] {
                matched += 1
            }
            shared = Array(shared.prefix(matched))
            if shared.count <= 1 { break }
        }
        // pathComponents 的第一项是根「/」，只剩它说明没有公共子目录，退回目标根目录
        guard shared.count > 1 else { return destinationRootURL }
        return URL(fileURLWithPath: NSString.path(withComponents: shared))
    }

    var landingDirectoryPath: String {
        landingDirectoryURL.path
    }

    /// 带 ~ 缩写的落盘路径，用于界面上有限宽度内展示
    var landingDirectoryDisplayPath: String {
        #if os(macOS)
        (landingDirectoryPath as NSString).abbreviatingWithTildeInPath
        #else
        landingDirectoryPath
        #endif
    }

    var summaryText: String {
        var parts: [String] = []
        parts.append("\(totalItems) 个文件")
        parts.append(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
        if completedItems > 0 { parts.append("成功 \(completedItems)") }
        if skippedItems > 0 { parts.append("跳过 \(skippedItems)") }
        if failedItems > 0 { parts.append("失败 \(failedItems)") }
        return parts.joined(separator: " · ")
    }
}
