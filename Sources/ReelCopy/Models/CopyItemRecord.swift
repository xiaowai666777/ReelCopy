//
//  CopyItemRecord.swift
//  ReelCopy（拓卡）
//
//  单文件拷贝状态记录：状态机、哈希、重试次数、错误信息。
//

import Foundation

// MARK: - 单文件状态

enum CopyItemStatus: String, Codable, CaseIterable, Hashable {
    case pending
    case copying
    case verifying
    case completed
    case skipped
    case failed
    case cancelled

    var displayName: String {
        switch self {
        case .pending: return "等待中"
        case .copying: return "拷贝中"
        case .verifying: return "校验中"
        case .completed: return "已完成"
        case .skipped: return "已跳过"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }

    var isFinished: Bool {
        switch self {
        case .completed, .skipped, .failed, .cancelled: return true
        default: return false
        }
    }

    var isSuccess: Bool {
        self == .completed || self == .skipped
    }
}

// MARK: - 单文件记录

struct CopyItemRecord: Identifiable, Hashable, Codable {

    let id: UUID

    var sourceURL: URL
    var destinationURL: URL?
    /// 目标目录内的相对路径（含格式子文件夹 / 场次目录）
    var relativePath: String
    var fileName: String
    var kind: MediaKind
    var fileSize: Int64
    var sourceModifiedAt: Date?

    var status: CopyItemStatus
    var copiedBytes: Int64

    var sourceHash: String?
    var destinationHash: String?

    /// 已尝试次数（含首次）
    var attemptCount: Int
    var lastError: String?

    /// 重试耗尽后判定源文件异常
    var isSourceSuspected: Bool

    /// 命中去重的依据
    var dedupNote: String?

    var sessionID: UUID?

    init(id: UUID = UUID(),
         sourceURL: URL,
         destinationURL: URL? = nil,
         relativePath: String = "",
         fileName: String,
         kind: MediaKind,
         fileSize: Int64,
         sourceModifiedAt: Date? = nil,
         status: CopyItemStatus = .pending,
         copiedBytes: Int64 = 0,
         sourceHash: String? = nil,
         destinationHash: String? = nil,
         attemptCount: Int = 0,
         lastError: String? = nil,
         isSourceSuspected: Bool = false,
         dedupNote: String? = nil,
         sessionID: UUID? = nil) {
        self.id = id
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.relativePath = relativePath
        self.fileName = fileName
        self.kind = kind
        self.fileSize = fileSize
        self.sourceModifiedAt = sourceModifiedAt
        self.status = status
        self.copiedBytes = copiedBytes
        self.sourceHash = sourceHash
        self.destinationHash = destinationHash
        self.attemptCount = attemptCount
        self.lastError = lastError
        self.isSourceSuspected = isSourceSuspected
        self.dedupNote = dedupNote
        self.sessionID = sessionID
    }

    // MARK: - 派生

    var progress: Double {
        guard fileSize > 0 else { return status.isFinished ? 1 : 0 }
        return min(1, max(0, Double(copiedBytes) / Double(fileSize)))
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var hashMatched: Bool? {
        guard let sourceHash, let destinationHash else { return nil }
        return sourceHash == destinationHash
    }

    var statusDetail: String {
        if let lastError, status == .failed {
            return "\(status.displayName)：\(lastError)"
        }
        return status.displayName
    }
}
