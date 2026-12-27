//
//  TaskQueueService.swift
//  ReelCopy（拓卡）
//
//  多任务队列：同一张卡的多个任务串行，不同卡之间并行（默认上限 2，可调）；
//  支持暂停 / 继续 / 取消，进度实时回写，完成后按需安全弹出存储卡并落盘日志。
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class TaskQueueService: ObservableObject {

    // MARK: - 状态

    @Published private(set) var tasks: [CopyTask] = []
    /// 最近一个正在执行的任务（兼容单任务视图）
    @Published private(set) var activeTaskID: UUID?
    /// 正在执行 / 暂停中的任务集合（多卷并行时多于一个）
    @Published private(set) var runningTaskIDs: Set<UUID> = []
    @Published var isQueuePaused: Bool = false
    /// 需要弹窗提示的「源文件异常」任务
    @Published var abnormalTaskID: UUID?

    /// 并行上限（不同存储卡）
    @Published var maxConcurrentTasks: Int = 2

    /// 已完成任务的历史日志（与 LogService 共享）
    var history: [CopyLog] { logService.taskLogs }

    // MARK: - 依赖

    private let copyEngine: CopyEngine
    private let ejectService: EjectService
    private let logService: LogService
    private let recovery = LocalArchive<CopyTask>("Pending")
    private var itemIndices: [UUID: [UUID: Int]] = [:]
    private var ejecting = Set<String>()
    /// 是否启用「文件名 + SHA-256」双判去重（对应设置项 enableHashDedup）
    var deduplicationEnabled: Bool = true

    private var workers: [UUID: Task<Void, Never>] = [:]
    private var controls: [UUID: CopyControl] = [:]
    /// 卷 ID → 占用该卷的任务 ID（同一张卡串行）
    private var volumeSlots: [String: UUID] = [:]
    /// 阶段心跳：任务 ID → 当前阶段文案与计时
    private var stageHearts: [UUID: StageHeartbeat] = [:]
    private var heartbeatTimer: Timer?
    /// 进度回写节流：任务 ID → 上次回写时间
    private var lastProgressEmit: [UUID: Date] = [:]

    init(copyEngine: CopyEngine = CopyEngine(),
         ejectService: EjectService = EjectService(),
         logService: LogService? = nil) {
        self.copyEngine = copyEngine
        self.ejectService = ejectService
        self.logService = logService ?? LogService()
        recovery.load { [weak self] saved in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for var task in saved where !self.tasks.contains(where: { $0.id == task.id }) {
                    task.status = .cancelled
                    task.autoEjectWhenDone = false
                    task.progress = CopyProgressSnapshot()
                    task.progress.phaseText = "上次未完成，请连接原存储卡与目标盘后点「重新核对并继续」"
                    self.tasks.append(task)
                }
            }
        }
    }

    // MARK: - 查询

    var pendingTasks: [CopyTask] {
        tasks.filter { $0.status == .pending }
    }

    var activeTasks: [CopyTask] {
        tasks.filter { $0.status.isActive }
    }

    var finishedTasks: [CopyTask] {
        tasks.filter { $0.status.isFinished }
    }

    var hasActiveTask: Bool {
        !runningTaskIDs.isEmpty
    }

    var isBusy: Bool {
        !runningTaskIDs.isEmpty || !pendingTasks.isEmpty
    }

    /// 队列整体进度聚合（多任务并行时按字节累加）
    var totalProgress: CopyProgressSnapshot {
        var snapshot = CopyProgressSnapshot()
        for task in activeTasks {
            snapshot.totalBytes += task.progress.totalBytes
            snapshot.copiedBytes += task.progress.copiedBytes
            snapshot.totalItems += task.progress.totalItems
            snapshot.completedItems += task.progress.completedItems
            snapshot.failedItems += task.progress.failedItems
            snapshot.skippedItems += task.progress.skippedItems
        }
        snapshot.bytesPerSecond = activeTasks.reduce(0) { $0 + $1.progress.bytesPerSecond }
        snapshot.currentFileName = activeTasks.first?.progress.currentFileName ?? ""
        snapshot.startedAt = activeTasks.first?.progress.startedAt
        return snapshot
    }

    func task(withID id: UUID) -> CopyTask? {
        tasks.first { $0.id == id }
    }

    func isRunning(_ taskID: UUID) -> Bool {
        runningTaskIDs.contains(taskID)
    }

    var abnormalTask: CopyTask? {
        guard let abnormalTaskID else { return nil }
        return task(withID: abnormalTaskID)
    }

    // MARK: - 入队 / 移除

    func uses(_ volume: StorageVolume) -> Bool {
        if ejecting.contains(volume.id) { return true }
        return tasks.contains { task in
            !task.status.isFinished && (task.sourceVolumeID == volume.id ||
                SafeDestination.contains(volume.mountURL, task.sourceRootURL) ||
                SafeDestination.contains(volume.mountURL, task.destinationRootURL))
        }
    }

    private func remember(_ task: CopyTask) {
        recovery.store(task, id: task.id) { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.logService.append("无法保存恢复记录：\(reason)", level: .warning, taskID: task.id)
            }
        }
    }

    func enqueue(_ task: CopyTask) {
        guard !tasks.contains(where: { $0.id == task.id }) else { return }
        var queued = task
        queued.status = .pending
        queued.progress = CopyProgressSnapshot()
        tasks.append(queued)
        remember(queued)
        appendSmokeLog("enqueue 入队 \(task.name)（\(task.totalItems) 个文件）isQueuePaused=\(isQueuePaused) running=\(runningTaskIDs.count) limit=\(maxConcurrentTasks)")
        logService.append("任务已入队：\(task.name)（\(task.totalItems) 个文件）", level: .info, taskID: task.id)
        dispatch()
    }

    @discardableResult
    func remove(taskID: UUID) -> Bool {
        guard !runningTaskIDs.contains(taskID) else { return false }
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return false }
        let removed = tasks.remove(at: index)
        recovery.remove(taskID)
        copyEngine.clearJournal(taskID: removed.id, destinationRoot: removed.destinationRootURL)
        if activeTaskID == taskID { activeTaskID = runningTaskIDs.first }
        dispatch()
        return true
    }

    /// 队列内排序
    func moveTask(fromOffsets: IndexSet, toOffset: Int) {
        tasks.move(fromOffsets: fromOffsets, toOffset: toOffset)
    }

    // MARK: - 暂停 / 继续

    func pause(taskID: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        guard tasks[index].status == .running else { return }
        controls[taskID]?.pause()
        tasks[index].status = .paused
        logService.append("任务已暂停：\(tasks[index].name)", level: .warning, taskID: taskID)
    }

    func resume(taskID: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        if [.failed, .cancelled].contains(tasks[index].status) {
            var task = tasks[index]
            task.status = .pending
            task.progress = CopyProgressSnapshot()
            task.startedAt = nil
            task.finishedAt = nil
            task.autoEjectWhenDone = false
            task.enableHashDedup = true
            for position in task.items.indices {
                task.items[position].status = .pending
                task.items[position].copiedBytes = 0
                task.items[position].lastError = nil
                task.items[position].dedupNote = nil
                task.items[position].isSourceSuspected = false
                task.items[position].destinationHash = nil
                task.items[position].sourceHash = nil
            }
            tasks[index] = task
            remember(task)
            dispatch()
            return
        }
        guard tasks[index].status == .paused else { return }
        controls[taskID]?.resume()
        tasks[index].status = .running
        logService.append("任务已继续：\(tasks[index].name)", level: .info, taskID: taskID)
    }

    func pauseAll() {
        isQueuePaused = true
        for task in tasks where task.status == .running {
            pause(taskID: task.id)
        }
        logService.append("队列已暂停", level: .warning)
    }

    func resumeAll() {
        isQueuePaused = false
        for task in tasks where task.status == .paused {
            resume(taskID: task.id)
        }
        dispatch()
    }

    // MARK: - 取消

    func cancel(taskID: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }

        if runningTaskIDs.contains(taskID) {
            tasks[index].status = .cancelling
            controls[taskID]?.cancel()
            logService.append("正在取消任务：\(tasks[index].name)", level: .warning, taskID: taskID)
        } else {
            tasks[index].status = .cancelled
            tasks[index].finishedAt = Date()
            logService.append("任务已取消：\(tasks[index].name)", level: .warning, taskID: taskID)
            volumeSlots = volumeSlots.filter { $0.value != taskID }
            if activeTaskID == taskID { activeTaskID = runningTaskIDs.first }
            dispatch()
        }
    }

    func cancelAll() {
        for task in tasks where task.status.canCancel {
            cancel(taskID: task.id)
        }
    }

    func acknowledgeAbnormal() {
        abnormalTaskID = nil
    }

    // MARK: - 调度

    /// 按「同一张卡串行 + 跨卡并行（受上限约束）」派发待执行任务
    private func dispatch() {
        guard !isQueuePaused else { return }
        let limit = max(1, maxConcurrentTasks)

        while runningTaskIDs.count < limit {
            guard let candidate = tasks.first(where: { task in
                task.status == .pending
                    && !runningTaskIDs.contains(task.id)
                    && volumeSlots[task.sourceVolumeID] == nil
                    && !ejecting.contains(task.sourceVolumeID)
                    && !tasks.contains { active in
                        runningTaskIDs.contains(active.id) &&
                        (SafeDestination.contains(active.destinationRootURL, task.destinationRootURL) ||
                         SafeDestination.contains(task.destinationRootURL, active.destinationRootURL) ||
                         SafeDestination.contains(active.sourceRootURL, task.destinationRootURL) ||
                         SafeDestination.contains(task.sourceRootURL, active.destinationRootURL))
                    }
            }) else { break }

            start(taskID: candidate.id)
        }
    }

    private func start(taskID: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        let task = tasks[index]
        appendSmokeLog("start() 派发任务 \(task.name)")

        let control = CopyControl()
        controls[taskID] = control
        itemIndices[taskID] = Dictionary(task.items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        runningTaskIDs.insert(taskID)
        volumeSlots[task.sourceVolumeID] = taskID
        activeTaskID = taskID

        tasks[index].status = .preparing
        tasks[index].startedAt = Date()
        tasks[index].finishedAt = nil
        tasks[index].progress = CopyProgressSnapshot()
        tasks[index].progress.startedAt = Date()

        logService.append("开始拷贝：\(task.name) → \(task.destinationRootURL.path)", level: .info, taskID: taskID)

        let worker = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.execute(taskID: taskID, control: control)
        }
        workers[taskID] = worker
    }

    /// 单任务执行体（在主线程上下文中运行，真正的 I/O 在 CopyEngine 内部的后台队列）
    private func execute(taskID: UUID, control: CopyControl) async {
        appendSmokeLog("execute() 进入任务 \(taskID.uuidString.prefix(8))")
        // 无论成功、失败、提前返回还是抛错，都必须走 finish 收尾，杜绝任务卡永久停在「准备中」
        defer { finish(taskID: taskID) }

        guard let queuedTask = task(withID: taskID) else {
            appendSmokeLog("execute() 找不到任务，直接收尾")
            logService.append("内部错误：任务 \(taskID.uuidString.prefix(8)) 在执行前从队列中消失，本次拷贝已中止",
                              level: .error, taskID: taskID)
            return
        }

        updateTask(taskID: taskID, status: .running)
        applyPhase(taskID: taskID, text: "正在启动拷贝…")

        let engine = copyEngine
        let log = logService
        // Separate indices prevent cross-volume matches during concurrent jobs.
        let dedup: DedupService? = (queuedTask.enableHashDedup ?? deduplicationEnabled) ? DedupService() : nil

        do {
            let result = try await engine.run(
                task: queuedTask,
                control: control,
                resumeFromJournal: true,
                deduplication: dedup,
                phase: { text in
                    Task { @MainActor [weak self] in
                        self?.applyPhase(taskID: taskID, text: text)
                    }
                },
                progress: { snapshot in
                    Task { @MainActor [weak self] in
                        self?.applyProgress(taskID: taskID, snapshot: snapshot)
                    }
                },
                itemUpdate: { record in
                    Task { @MainActor [weak self] in
                        self?.applyItem(taskID: taskID, record: record)
                    }
                }
            )

            applyResult(result, taskID: taskID)
        } catch let error as CopyEngineError {
            if case .cancelled = error {
                updateTask(taskID: taskID, status: .cancelled)
                applyPhase(taskID: taskID, text: "已取消")
                log.append("任务已取消：\(queuedTask.name)", level: .warning, taskID: taskID)
                // Keep the stage and recovery plan. Only an explicit retry may write again.
            } else {
                updateTask(taskID: taskID, status: .failed)
                // 失败原因必须直接显示在任务卡上，而不是只留在日志里
                applyPhase(taskID: taskID, text: "失败：\(error.localizedDescription)")
                log.append("任务失败：\(queuedTask.name)（\(error.localizedDescription)）", level: .error, taskID: taskID)
            }
        } catch {
            updateTask(taskID: taskID, status: .failed)
            applyPhase(taskID: taskID, text: "失败：\(error.localizedDescription)")
            log.append("任务失败：\(queuedTask.name)（\(error.localizedDescription)）", level: .error, taskID: taskID)
        }
    }

    /// 成功路径：统计结果、落日志、按需安全弹出
    private func applyResult(_ result: CopyTask, taskID: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else {
            appendSmokeLog("applyResult 找不到任务 \(taskID.uuidString.prefix(8))，结果未回写")
            return
        }

        tasks[index].items = result.items
        tasks[index].startedAt = result.startedAt
        tasks[index].finishedAt = result.finishedAt ?? Date()
        // 完整回写引擎产出的进度快照：completedItems / totalItems / skippedItems 都要落地，
        // 否则任务已完成，任务卡却仍显示「0/2」「0/0 — 剩余 —」（用户实机看到的正是这个现象）。
        let finishedPhase = tasks[index].progress.phaseText
        tasks[index].progress = result.progress
        tasks[index].progress.phaseText = finishedPhase
        tasks[index].progress.bytesPerSecond = 0
        tasks[index].progress.completedItems = result.completedItems
        tasks[index].progress.totalItems = result.items.count
        tasks[index].progress.failedItems = result.failedItems
        tasks[index].progress.skippedItems = result.skippedItems

        let failed = result.failedItems
        let succeeded = result.completedItems
        let skipped = result.skippedItems
        // 走统一回写出口：同时写完成任务时间、清理运行集合，并记一条「状态切换」日志
        updateTask(taskID: taskID, status: failed == 0 ? .completed : .failed)
        // 结束文案要能区分「全部拷入」和「被去重跳过」，否则用户看到「已完成 0/2」会以为没干活
        let finishedText: String
        if failed > 0 {
            finishedText = "失败：\(failed) 个文件未能拷贝（成功 \(succeeded) 个）"
        } else if skipped > 0 && succeeded == 0 {
            finishedText = "已完成（\(skipped) 个文件与目标库重复，已跳过）"
        } else if skipped > 0 {
            finishedText = "已完成（成功 \(succeeded) 个，跳过 \(skipped) 个重复文件）"
        } else {
            finishedText = "已完成"
        }
        applyPhase(taskID: taskID, text: finishedText)

        if failed == 0 {
            logService.append("任务完成：\(result.name)，成功 \(succeeded) 个，跳过 \(skipped) 个",
                              level: .success,
                              taskID: taskID)
        } else {
            logService.append("任务结束：\(result.name)，成功 \(succeeded) 个，失败 \(failed) 个，跳过 \(skipped) 个",
                              level: .error,
                              taskID: taskID)
        }

        for item in result.abnormalItems {
            logService.append("源文件异常：\(item.fileName)（尝试 \(item.attemptCount) 次仍失败）",
                              level: .error,
                              relativePath: item.relativePath,
                              taskID: taskID)
        }

        if !result.abnormalItems.isEmpty {
            abnormalTaskID = taskID
        }

        registerLog(for: result)
        if failed == 0 {
            recovery.remove(taskID)
            copyEngine.clearJournal(taskID: taskID, destinationRoot: result.destinationRootURL)
        }

        if result.autoEjectWhenDone && failed == 0 && result.status == .completed &&
            !tasks.contains(where: { $0.id != taskID && !$0.status.isFinished &&
                ($0.sourceVolumeID == result.sourceVolumeID || SafeDestination.contains(result.sourceRootURL, $0.destinationRootURL)) }) {
            ejecting.insert(result.sourceVolumeID)
            let volumeName = result.sourceVolumeName
            let mountURL = result.sourceRootURL
            Task { [weak self] in
                guard let self else { return }
                defer { self.ejecting.remove(result.sourceVolumeID); self.dispatch() }
                do {
                    try SafeDestination.checkVolume(at: mountURL, expected: result.sourceVolumeUUID)
                    try await self.ejectService.eject(volumeAt: mountURL)
                    self.logService.append("已安全弹出存储卡：\(volumeName)", level: .success, taskID: taskID)
                } catch {
                    self.logService.append("安全弹出失败：\(volumeName)（\(error.localizedDescription)）",
                                           level: .warning,
                                           taskID: taskID)
                }
            }
        }
    }

    private func registerLog(for task: CopyTask) {
        let log = logService.makeLog(for: task)
        logService.register(log: log)
    }

    private func finish(taskID: UUID) {
        volumeSlots = volumeSlots.filter { $0.value != taskID }
        workers[taskID]?.cancel()
        workers.removeValue(forKey: taskID)
        controls.removeValue(forKey: taskID)
        itemIndices.removeValue(forKey: taskID)
        runningTaskIDs.remove(taskID)
        stageHearts.removeValue(forKey: taskID)
        lastProgressEmit.removeValue(forKey: taskID)
        if activeTaskID == taskID {
            activeTaskID = runningTaskIDs.first
        }
        if runningTaskIDs.isEmpty { stopHeartbeat() }
        dispatch()
    }

    // MARK: - 回写

    func updateTask(taskID: UUID, progress: CopyProgressSnapshot) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].progress = progress
    }

    func updateTask(taskID: UUID, status: CopyTaskStatus) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        tasks[index].status = status
        appendSmokeLog("状态切换 -> \(status.displayName)（\(tasks[index].name)）")
        if status.isFinished {
            tasks[index].finishedAt = Date()
            runningTaskIDs.remove(taskID)
            if activeTaskID == taskID {
                activeTaskID = runningTaskIDs.first
            }
        }
    }

    /// 自测日志（仅在设置 REELCOPY_SMOKE_LOG 时写文件）
    private func appendSmokeLog(_ message: String) {
        guard let path = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_LOG"],
              !path.isEmpty else { return }
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(stamp.string(from: Date()))] \(message)\n"
        let url = URL(fileURLWithPath: path)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            if let data = line.data(using: .utf8) { handle.write(data) }
            try? handle.close()
        } else {
            try? line.data(using: .utf8)?.write(to: url)
        }
    }

    private func applyProgress(taskID: UUID, snapshot: CopyProgressSnapshot) {
        guard runningTaskIDs.contains(taskID) else { return }
        // 回写节流：上万个小文件时每文件一次主线程刷新会把界面刷到卡顿，这里限到约 10 次/秒
        let now = Date()
        if let last = lastProgressEmit[taskID], now.timeIntervalSince(last) < 0.1 {
            return
        }
        lastProgressEmit[taskID] = now
        if stageHearts[taskID] != nil {
            stageHearts[taskID]?.lastSignal = now
        }
        updateTask(taskID: taskID, progress: snapshot)
    }

    /// 准备阶段文案（调用方已切到主线程）
    private func applyPhase(taskID: UUID, text: String?) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else {
            appendSmokeLog("applyPhase 找不到任务 \(taskID.uuidString.prefix(8))，阶段文案「\(text ?? "nil")」未回写")
            return
        }
        tasks[index].progress.phaseText = text
        let now = Date()
        if let text, !text.isEmpty {
            stageHearts[taskID] = StageHeartbeat(base: text, startedAt: now, lastSignal: now, warned: false)
            startHeartbeatIfNeeded()
        } else {
            stageHearts.removeValue(forKey: taskID)
        }
        guard let text,
              let path = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_LOG"],
              !path.isEmpty else { return }
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(stamp.string(from: Date()))] 阶段：\(text)\n"
        let url = URL(fileURLWithPath: path)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            if let data = line.data(using: .utf8) { handle.write(data) }
            try? handle.close()
        } else {
            try? line.data(using: .utf8)?.write(to: url)
        }
    }

    // MARK: - 阶段心跳

    /// 记录某任务当前阶段文案与起始时间，用于「长时间无进展」时仍能在任务卡上看秒数在动
    private struct StageHeartbeat {
        var base: String
        var startedAt: Date
        var lastSignal: Date
        var warned: Bool
    }

    private func startHeartbeatIfNeeded() {
        guard heartbeatTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.heartbeatTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    /// 每秒刷新：阶段若 2 秒没有新进展，就在文案后缀上已用时长，让「仍在处理」可见；
    /// 前置阶段超过 120 秒则记一条可读告警，避免用户面对静默的「准备中」。
    private func heartbeatTick() {
        let now = Date()
        for index in tasks.indices {
            let id = tasks[index].id
            guard runningTaskIDs.contains(id), let beat = stageHearts[id] else { continue }
            let idle = now.timeIntervalSince(beat.lastSignal)
            let elapsed = Int(now.timeIntervalSince(beat.startedAt))
            // 只要 1 秒没有新进展，就在阶段文案后追加「仍在处理」，让用户看得出没死
            if idle >= 1 {
                tasks[index].progress.phaseText = "\(beat.base)（本阶段已用 \(elapsed) 秒，仍在处理…）"
            }
            if elapsed >= 120, !beat.warned {
                stageHearts[id]?.warned = true
                logService.append("阶段耗时异常：\(beat.base) 已持续 \(elapsed) 秒，可点「取消」中止",
                                  level: .warning, taskID: id)
            }
        }
    }

    private func applyItem(taskID: UUID, record: CopyItemRecord) {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
        if runningTaskIDs.contains(taskID), let itemIndex = itemIndices[taskID]?[record.id] {
            tasks[index].items[itemIndex] = record
        }
    }
}
