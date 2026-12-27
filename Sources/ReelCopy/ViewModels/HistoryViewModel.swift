//
//  HistoryViewModel.swift
//  ReelCopy（拓卡）
//
//  历史记录：已完成任务与日志检索、异常文件回顾、日志导出。
//

import AppKit
import Combine
import Foundation

/// 历史条目（合并「已结束任务」与「任务日志」两种来源）
struct HistoryEntry: Identifiable, Hashable {
    var id: UUID
    var taskName: String
    var volumeName: String
    var destinationPath: String
    var startedAt: Date
    var finishedAt: Date?
    var statusText: String
    var copiedCount: Int
    var skippedCount: Int
    var failedCount: Int
    var totalBytes: Int64
    var abnormalCount: Int
    var isSuccess: Bool

    var bytesText: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var durationText: String {
        guard let finishedAt else { return "—" }
        let seconds = max(0, Int(finishedAt.timeIntervalSince(startedAt)))
        if seconds < 60 { return "\(seconds) 秒" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分 \(seconds % 60) 秒" }
        return "\(minutes / 60) 小时 \(minutes % 60) 分"
    }

    var resultSummary: String {
        var parts = ["成功 \(copiedCount)"]
        if skippedCount > 0 { parts.append("跳过 \(skippedCount)") }
        if failedCount > 0 { parts.append("失败 \(failedCount)") }
        if abnormalCount > 0 { parts.append("异常 \(abnormalCount)") }
        return parts.joined(separator: " · ")
    }
}

@MainActor
final class HistoryViewModel: ObservableObject {

    private let env: AppEnvironment

    @Published var searchText: String = ""
    @Published var showsOnlyFailed: Bool = false
    @Published var selectedEntryID: UUID?
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    @Published var previewLog: CopyLog?

    init(env: AppEnvironment) {
        self.env = env
    }

    // MARK: - 数据

    var entries: [HistoryEntry] {
        var result: [HistoryEntry] = []
        var seen = Set<UUID>()

        for log in env.logService.taskLogs {
            seen.insert(log.taskID)
            result.append(HistoryEntry(id: log.taskID,
                                       taskName: log.taskName,
                                       volumeName: log.volumeName,
                                       destinationPath: log.destinationPath,
                                       startedAt: log.startedAt,
                                       finishedAt: log.finishedAt,
                                       statusText: log.abnormalFiles.isEmpty ? "已完成" : "完成（含异常）",
                                       copiedCount: log.copiedCount,
                                       skippedCount: log.skippedCount,
                                       failedCount: log.failedCount,
                                       totalBytes: log.totalBytes,
                                       abnormalCount: log.abnormalFiles.count,
                                       isSuccess: log.failedCount == 0 && log.abnormalFiles.isEmpty))
        }

        for task in env.taskQueue.tasks where task.status.isFinished {
            guard !seen.contains(task.id) else { continue }
            result.append(HistoryEntry(id: task.id,
                                       taskName: task.name,
                                       volumeName: task.sourceVolumeName,
                                       destinationPath: task.destinationRootURL.path,
                                       startedAt: task.startedAt ?? task.createdAt,
                                       finishedAt: task.finishedAt,
                                       statusText: task.status.displayName,
                                       copiedCount: task.completedItems,
                                       skippedCount: task.skippedItems,
                                       failedCount: task.failedItems,
                                       totalBytes: task.totalBytes,
                                       abnormalCount: task.abnormalItems.count,
                                       isSuccess: task.status == .completed && task.failedItems == 0))
        }

        return result.sorted { $0.startedAt > $1.startedAt }
    }

    var filteredEntries: [HistoryEntry] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { entry in
            if showsOnlyFailed && entry.isSuccess { return false }
            guard !keyword.isEmpty else { return true }
            return entry.taskName.lowercased().contains(keyword)
                || entry.volumeName.lowercased().contains(keyword)
                || entry.destinationPath.lowercased().contains(keyword)
        }
    }

    var selectedEntry: HistoryEntry? {
        guard let id = selectedEntryID else { return filteredEntries.first }
        return filteredEntries.first { $0.id == id } ?? filteredEntries.first
    }

    var isEmpty: Bool { filteredEntries.isEmpty }

    var emptyHint: String {
        entries.isEmpty ? "还没有拷贝记录，完成一次拷贝后会显示在这里" : "没有匹配的记录"
    }

    var totalCopiedBytes: Int64 {
        filteredEntries.reduce(into: Int64(0)) { $0 += $1.totalBytes }
    }

    var totalCopiedFiles: Int {
        filteredEntries.reduce(into: 0) { $0 += $1.copiedCount }
    }

    var summaryText: String {
        guard !filteredEntries.isEmpty else { return "暂无记录" }
        return "共 \(filteredEntries.count) 次拷贝 · \(totalCopiedFiles) 个文件 · \(ByteCountFormatter.string(fromByteCount: totalCopiedBytes, countStyle: .file))"
    }

    // MARK: - 详情

    func select(_ id: UUID) {
        selectedEntryID = id
        previewLog = env.logService.taskLog(withID: id)
    }

    var abnormalFiles: [AbnormalFileRecord] {
        guard let entry = selectedEntry else { return [] }
        if let log = env.logService.taskLog(withID: entry.id) {
            return log.abnormalFiles
        }
        guard let task = env.taskQueue.tasks.first(where: { $0.id == entry.id }) else { return [] }
        return task.abnormalItems.map { item in
            AbnormalFileRecord(filePath: item.sourceURL.path,
                               fileName: item.fileName,
                               fileSize: item.fileSize,
                               errorMessage: item.lastError ?? "校验未通过",
                               attemptCount: item.attemptCount)
        }
    }

    // MARK: - 操作

    func exportSelected() {
        guard let entry = selectedEntry else {
            errorMessage = "请先选择一条记录"
            return
        }
        guard let log = env.logService.taskLog(withID: entry.id) else {
            errorMessage = "该记录暂无日志文件"
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出日志"
        panel.nameFieldStringValue = LogService.fileName(for: log)
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let written = try env.logService.export(log: log, toFile: url)
                infoMessage = "已导出到 \(written.path)"
            } catch {
                errorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func exportAll() {
        do {
            let urls = try env.logService.exportAll(to: LogService.defaultExportDirectory)
            infoMessage = "已导出 \(urls.count) 份日志到 \(LogService.defaultExportDirectory.path)"
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    func revealDestination() {
        guard let entry = selectedEntry else { return }
        let url = URL(fileURLWithPath: entry.destinationPath)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func deleteSelectedLog() {
        guard let entry = selectedEntry else { return }
        env.logService.removeTaskLog(withID: entry.id)
        infoMessage = "已删除该记录及其日志"
        selectedEntryID = filteredEntries.first?.id
    }

    func clearAllLogs() {
        env.logService.clearTaskLogs()
        infoMessage = "已清空全部日志记录"
    }
}
