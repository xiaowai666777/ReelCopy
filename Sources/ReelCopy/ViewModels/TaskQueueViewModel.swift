//
//  TaskQueueViewModel.swift
//  ReelCopy（拓卡）
//
//  任务队列：队列编排、单任务控制、异常任务弹窗、完成后安全弹出。
//

import AppKit
import Combine
import Foundation

/// 单条任务在界面上的展示数据
struct TaskRowModel: Identifiable, Hashable {
    var id: UUID
    var name: String
    var volumeName: String
    var destinationPath: String
    /// 真实落盘目录（根 / 大类 / 场次 / 格式 的最深公共层），供「在访达中显示」精确定位
    var revealPath: String
    var status: CopyTaskStatus
    var summaryText: String
    var progressFraction: Double
    var progressText: String
    var speedText: String
    var remainingText: String
    var currentFileName: String
    var phaseText: String?
    var failedItems: Int
    var skippedItems: Int
    var completedItems: Int
    var totalItems: Int
    var isActive: Bool
    var canPause: Bool
    var canResume: Bool
    var canCancel: Bool
    var createdAt: Date
    var finishedAt: Date?

    var statusText: String { status.displayName }
}

@MainActor
final class TaskQueueViewModel: ObservableObject {

    private let env: AppEnvironment

    @Published var isShowingAbnormalSheet = false
    @Published var abnormalTaskSnapshot: CopyTask?
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    private var cancellables = Set<AnyCancellable>()

    init(env: AppEnvironment) {
        self.env = env
        // 关键修复：TaskQueueService 是独立的 ObservableObject，本视图模型的行数据只是它的派生值。
        // 不转发它的 objectWillChange，队列内状态 / 进度 / 阶段文案变化就永远不会触发 SwiftUI 重绘，
        // 界面会一直停在入队瞬间那一帧（表现为「准备中 0/0」永不前进，即使拷贝早已完成）。
        // 诊断开关（默认关闭）：设置 REELCOPY_DISABLE_QUEUE_FORWARD=1 可临时停掉转发，
        // 用于对照复现「任务卡永远停在准备中」的历史缺陷，日常运行不受影响。
        if ProcessInfo.processInfo.environment["REELCOPY_DISABLE_QUEUE_FORWARD"] == nil {
        env.taskQueue.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        }
    }

    // MARK: - 派生

    private var queue: TaskQueueService { env.taskQueue }

    var rows: [TaskRowModel] { queue.tasks.map { TaskRowModel(task: $0) } }

    var pendingRows: [TaskRowModel] { rows.filter { !$0.status.isActive && !$0.status.isFinished } }

    var activeRows: [TaskRowModel] { rows.filter { $0.status.isActive } }

    var finishedRows: [TaskRowModel] {
        rows.filter { $0.status.isFinished }.sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    var totalCount: Int { queue.tasks.count }

    var isBusy: Bool { queue.isBusy }

    var isQueuePaused: Bool { queue.isQueuePaused }

    var overallFraction: Double { queue.totalProgress.fraction }

    var overallText: String { queue.totalProgress.progressText }

    var hasFinishedTasks: Bool { finishedRows.isEmpty == false }

    var emptyHint: String {
        "暂无拷贝任务，请在设备页勾选素材后点击「开始拷贝」"
    }

    var maxConcurrentTasks: Int {
        get { queue.maxConcurrentTasks }
        set { queue.maxConcurrentTasks = max(1, min(4, newValue)) }
    }

    // MARK: - 队列操作

    func pauseQueue() {
        queue.pauseAll()
        infoMessage = "已暂停全部任务"
    }

    func resumeQueue() {
        queue.resumeAll()
        infoMessage = "已继续全部任务"
    }

    func cancelAll() {
        queue.cancelAll()
        infoMessage = "已取消全部任务"
    }

    func pause(taskID: UUID) {
        queue.pause(taskID: taskID)
    }

    func resume(taskID: UUID) {
        queue.resume(taskID: taskID)
    }

    func cancel(taskID: UUID) {
        queue.cancel(taskID: taskID)
    }

    func remove(taskID: UUID) {
        let logText = env.logService.exportText(for: taskID)
        if queue.remove(taskID: taskID) {
            if logText != nil {
                env.logService.removeTaskLog(withID: taskID)
            }
            infoMessage = "已从队列移除任务"
        } else {
            errorMessage = "该任务正在运行，无法移除"
        }
    }

    func clearFinished() {
        let finishedIDs = queue.tasks.filter { $0.status == .completed }.map { $0.id }
        guard finishedIDs.isEmpty == false else { return }
        for id in finishedIDs {
            _ = queue.remove(taskID: id)
        }
        infoMessage = "已清理 \(finishedIDs.count) 个已结束任务"
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        queue.moveTask(fromOffsets: fromOffsets, toOffset: toOffset)
    }

    func move(orderedIDs: [UUID]) {
        var reordered = orderedIDs.compactMap { id in queue.tasks.first { $0.id == id } }
        let handled = Set(reordered.map { $0.id })
        reordered.append(contentsOf: queue.tasks.filter { !handled.contains($0.id) })
        for index in stride(from: reordered.count - 1, through: 0, by: -1) {
            guard let current = queue.tasks.firstIndex(where: { $0.id == reordered[index].id }) else { continue }
            if current != index {
                queue.moveTask(fromOffsets: IndexSet(integer: current), toOffset: index > current ? index + 1 : index)
            }
        }
    }

    // MARK: - 异常文件

    var hasAbnormalTask: Bool { queue.abnormalTask != nil }

    var abnormalTask: CopyTask? { queue.abnormalTask }

    var abnormalFiles: [AbnormalFileRecord] {
        guard let task = queue.abnormalTask else { return [] }
        return task.abnormalItems.map { item in
            AbnormalFileRecord(filePath: item.sourceURL.path,
                               fileName: item.fileName,
                               fileSize: item.fileSize,
                               errorMessage: item.lastError ?? "校验未通过",
                               attemptCount: item.attemptCount)
        }
    }

    func checkAbnormal() {
        if queue.abnormalTask != nil {
            abnormalTaskSnapshot = queue.abnormalTask
            isShowingAbnormalSheet = true
        }
    }

    func acknowledgeAbnormal() {
        queue.acknowledgeAbnormal()
        isShowingAbnormalSheet = false
        abnormalTaskSnapshot = nil
    }

    // MARK: - 完成后弹出

    func ejectVolumesIfNeeded(for task: CopyTask) {
        guard task.autoEjectWhenDone, task.status == .completed else { return }
        guard let volume = env.volumes.first(where: { $0.id == task.sourceVolumeID }), !queue.uses(volume) else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.env.ejectService.eject(volume: volume)
                self.infoMessage = "「\(volume.name)」已安全弹出，可以拔卡了"
            } catch {
                self.errorMessage = "自动弹出失败，请手动弹出：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
        }
    }

    // MARK: - 日志导出

    func exportLog(for taskID: UUID) {
        guard let log = env.logService.taskLog(withID: taskID) else {
            errorMessage = "该任务暂无日志"
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出任务日志"
        panel.nameFieldStringValue = LogService.fileName(for: log)
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let written = try env.logService.export(log: log, toFile: url)
                infoMessage = "日志已导出到 \(written.path)"
            } catch {
                errorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func exportAllLogs() {
        let directory = LogService.defaultExportDirectory
        do {
            let urls = try env.logService.exportAll(to: directory)
            infoMessage = "已导出 \(urls.count) 份日志到 \(directory.path)"
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 行模型装配

extension TaskRowModel {
    @MainActor
    init(task: CopyTask) {
        let progress = task.progress
        self.init(id: task.id,
                  name: task.name,
                  volumeName: task.sourceVolumeName,
                  destinationPath: task.destinationRootURL.path,
                  revealPath: task.landingDirectoryPath,
                  status: task.status,
                  summaryText: task.summaryText,
                  progressFraction: progress.fraction,
                  progressText: progress.progressText,
                  speedText: progress.speedText,
                  remainingText: progress.remainingText,
                  currentFileName: progress.currentFileName,
                  phaseText: progress.phaseText,
                  failedItems: task.failedItems,
                  skippedItems: task.skippedItems,
                  completedItems: task.completedItems,
                  totalItems: task.totalItems,
                  isActive: task.status.isActive,
                  canPause: task.canPause,
                  canResume: task.canResume,
                  canCancel: task.canCancel,
                  createdAt: task.createdAt,
                  finishedAt: task.finishedAt)
    }
}
