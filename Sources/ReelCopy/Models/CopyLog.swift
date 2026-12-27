//
//  CopyLog.swift
//  ReelCopy（拓卡）
//
//  任务日志：运行日志 + 逐文件结果 + 异常清单，支持导出为 .txt。
//

import Foundation

// MARK: - 日志级别

enum LogLevel: String, Codable, CaseIterable, Hashable {
    case info
    case success
    case warning
    case error

    var displayName: String {
        switch self {
        case .info: return "信息"
        case .success: return "成功"
        case .warning: return "警告"
        case .error: return "错误"
        }
    }

    var prefix: String {
        switch self {
        case .info: return "[信息]"
        case .success: return "[成功]"
        case .warning: return "[警告]"
        case .error: return "[错误]"
        }
    }
}

// MARK: - 日志条目

struct CopyLogEntry: Identifiable, Hashable, Codable {
    let id: UUID
    var timestamp: Date
    var level: LogLevel
    var message: String
    /// 相关文件相对路径（可选）
    var relativePath: String?
    var taskID: UUID?

    init(id: UUID = UUID(),
         timestamp: Date = Date(),
         level: LogLevel = .info,
         message: String,
         relativePath: String? = nil,
         taskID: UUID? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
        self.relativePath = relativePath
        self.taskID = taskID
    }

    var formattedTime: String {
        CopyLog.timeFormatter.string(from: timestamp)
    }

    var line: String {
        if let relativePath {
            return "\(formattedTime) \(level.prefix) \(relativePath) — \(message)"
        }
        return "\(formattedTime) \(level.prefix) \(message)"
    }
}

// MARK: - 异常文件

struct AbnormalFileRecord: Identifiable, Hashable, Codable {
    let id: UUID
    var filePath: String
    var fileName: String
    var fileSize: Int64
    var errorMessage: String
    var attemptCount: Int

    init(id: UUID = UUID(),
         filePath: String,
         fileName: String,
         fileSize: Int64,
         errorMessage: String,
         attemptCount: Int) {
        self.id = id
        self.filePath = filePath
        self.fileName = fileName
        self.fileSize = fileSize
        self.errorMessage = errorMessage
        self.attemptCount = attemptCount
    }

    var fileSizeText: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

// MARK: - 任务日志

struct CopyLog: Identifiable, Hashable, Codable {

    let id: UUID
    var taskID: UUID
    var taskName: String
    var volumeName: String
    var destinationPath: String
    var startedAt: Date
    var finishedAt: Date?
    var entries: [CopyLogEntry]
    var items: [CopyItemRecord]
    var abnormalFiles: [AbnormalFileRecord]

    init(id: UUID = UUID(),
         taskID: UUID,
         taskName: String,
         volumeName: String,
         destinationPath: String,
         startedAt: Date = Date(),
         finishedAt: Date? = nil,
         entries: [CopyLogEntry] = [],
         items: [CopyItemRecord] = [],
         abnormalFiles: [AbnormalFileRecord] = []) {
        self.id = id
        self.taskID = taskID
        self.taskName = taskName
        self.volumeName = volumeName
        self.destinationPath = destinationPath
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.entries = entries
        self.items = items
        self.abnormalFiles = abnormalFiles
    }

    // MARK: - 统计

    var durationText: String {
        guard let finishedAt else { return "进行中" }
        let seconds = Int(finishedAt.timeIntervalSince(startedAt).rounded())
        if seconds >= 3600 {
            return String(format: "%d 小时 %d 分", seconds / 3600, (seconds % 3600) / 60)
        }
        return String(format: "%d 分 %d 秒", seconds / 60, seconds % 60)
    }

    var copiedCount: Int { items.filter { $0.status == .completed }.count }
    var skippedCount: Int { items.filter { $0.status == .skipped }.count }
    var failedCount: Int { items.filter { $0.status == .failed }.count }

    var totalBytes: Int64 {
        items.reduce(into: Int64(0)) { $0 += $1.fileSize }
    }

    // MARK: - 导出

    /// 生成可导出的纯文本日志
    func exportText() -> String {
        var lines: [String] = []
        lines.append("ReelCopy（拓卡）拷贝日志")
        lines.append(String(repeating: "=", count: 44))
        lines.append("任务名称：\(taskName)")
        lines.append("源存储卡：\(volumeName)")
        lines.append("目标目录：\(destinationPath)")
        lines.append("开始时间：\(CopyLog.dateTimeFormatter.string(from: startedAt))")
        if let finishedAt {
            lines.append("结束时间：\(CopyLog.dateTimeFormatter.string(from: finishedAt))")
        }
        lines.append("耗时：\(durationText)")
        lines.append("文件总数：\(items.count)（成功 \(copiedCount) / 跳过 \(skippedCount) / 失败 \(failedCount)）")
        lines.append("数据总量：\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
        lines.append("")

        lines.append("逐文件结果")
        lines.append(String(repeating: "-", count: 44))
        for item in items {
            var line = "\(item.status.displayName)\t\(item.relativePath.isEmpty ? item.fileName : item.relativePath)\t\(item.formattedFileSize)"
            if let matched = item.hashMatched {
                line += "\tSHA-256 \(matched ? "一致" : "不一致")"
            }
            if let hash = item.destinationHash { line += "\t\(hash)" }
            if let note = item.dedupNote {
                line += "\t\(note)"
            }
            if let error = item.lastError {
                line += "\t错误：\(error)"
            }
            lines.append(line)
        }
        lines.append("")

        lines.append("异常清单")
        lines.append(String(repeating: "-", count: 44))
        if abnormalFiles.isEmpty {
            lines.append("无")
        } else {
            for file in abnormalFiles {
                lines.append("\(file.fileName)\t\(file.fileSizeText)\t尝试 \(file.attemptCount) 次\t\(file.errorMessage)")
                lines.append("    路径：\(file.filePath)")
            }
        }
        lines.append("")

        lines.append("运行日志")
        lines.append(String(repeating: "-", count: 44))
        for entry in entries {
            lines.append(entry.line)
        }
        lines.append("")
        lines.append("由 ReelCopy 生成")

        return lines.joined(separator: "\n")
    }

    // MARK: - 格式化器

    static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
