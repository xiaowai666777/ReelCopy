//
//  LogService.swift
//  ReelCopy（拓卡）
//
//  日志收集与导出：内存环形缓冲 + 任务级 CopyLog 生成 + 文本导出（单任务 / 批量）。
//

import Combine
import Foundation

@MainActor
final class LogService: ObservableObject {

    // MARK: - 状态

    @Published private(set) var entries: [CopyLogEntry] = []
    @Published private(set) var taskLogs: [CopyLog] = []

    /// 内存中最多保留的条目数
    private let maxEntries = 5_000
    private let fileManager = FileManager.default

    private let archive = LocalArchive<CopyLog>("History")
    private var clearedSinceLaunch = false

    init() {
        archive.load(limit: 100) { [weak self] saved in
            Task { @MainActor [weak self] in
                guard let self, !self.clearedSinceLaunch else { return }
                let known = Set(self.taskLogs.map(\.taskID))
                self.taskLogs.insert(contentsOf: saved.reversed().filter { !known.contains($0.taskID) }, at: 0)
            }
        }
    }

    // MARK: - 写入

    func append(_ message: String,
                level: LogLevel = .info,
                relativePath: String? = nil,
                taskID: UUID? = nil) {
        let entry = CopyLogEntry(level: level,
                                 message: message,
                                 relativePath: relativePath,
                                 taskID: taskID)
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    func clear() {
        entries.removeAll()
    }

    // MARK: - 任务日志

    func makeLog(for task: CopyTask) -> CopyLog {
        let log = CopyLog(taskID: task.id,
                          taskName: task.name,
                          volumeName: task.sourceVolumeName,
                          destinationPath: task.destinationRootURL.path,
                          startedAt: task.startedAt ?? task.createdAt,
                          finishedAt: task.finishedAt,
                          entries: entries.filter { $0.taskID == task.id },
                          items: task.items,
                          abnormalFiles: task.abnormalItems.map {
                              AbnormalFileRecord(filePath: $0.sourceURL.path,
                                                 fileName: $0.fileName,
                                                 fileSize: $0.fileSize,
                                                 errorMessage: $0.lastError ?? "校验失败",
                                                 attemptCount: $0.attemptCount)
                          })
        return log
    }

    func register(log: CopyLog) {
        archive.store(log, id: log.taskID) { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.append("记录未能保存：\(reason)", level: .warning, taskID: log.taskID)
            }
        }
        if let index = taskLogs.firstIndex(where: { $0.taskID == log.taskID }) {
            taskLogs[index] = log
        } else {
            taskLogs.append(log)
        }
    }

    func taskLog(withID taskID: UUID) -> CopyLog? {
        taskLogs.first { $0.taskID == taskID }
    }

    func removeTaskLog(withID taskID: UUID) {
        archive.remove(taskID)
        taskLogs.removeAll { $0.taskID == taskID }
        entries.removeAll { $0.taskID == taskID }
    }

    func clearTaskLogs() {
        clearedSinceLaunch = true
        archive.clear()
        taskLogs.removeAll()
    }

    /// 单任务日志文本（用于预览 / 复制）
    func exportText(for taskID: UUID) -> String? {
        taskLog(withID: taskID)?.exportText()
    }

    // MARK: - 导出

    /// 默认导出目录：~/Documents/ReelCopy 日志
    static var defaultExportDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("ReelCopy 日志", isDirectory: true)
    }

    /// 导出日志到指定目录，返回文件 URL
    @discardableResult
    func export(log: CopyLog, to directory: URL) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        let fileURL = directory.appendingPathComponent(Self.fileName(for: log))
        let text = log.exportText()
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    /// 导出到完整文件路径（用户在保存面板里指定的位置）
    @discardableResult
    func export(log: CopyLog, toFile url: URL) throws -> URL {
        let parent = url.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parent.path) {
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: nil)
        }
        try log.exportText().write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// 批量导出全部任务日志，返回生成的文件列表
    @discardableResult
    func exportAll(to directory: URL) throws -> [URL] {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        return try taskLogs.map { try export(log: $0, to: directory) }
    }

    static func fileName(for log: CopyLog) -> String {
        let stamp = CopyLog.dateTimeFormatter.string(from: Date())
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: ":", with: "")
        let safeName = log.taskName
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: "-")
        return "ReelCopy_\(safeName)_\(stamp).txt"
    }
}
