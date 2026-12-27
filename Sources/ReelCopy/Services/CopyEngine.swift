//
//  CopyEngine.swift
//  ReelCopy（拓卡）
//
//  拷贝引擎：4MB 分块流式读写 → 实时速度 / 剩余时间 → SHA-256 双端校验 → 失败重拷（默认 3 次）
//  → 仍失败标记源文件异常 → journal 断点续拷。
//  约束：全程不允许整块读入内存；不允许阻塞主线程；取消 / 暂停可在分块粒度即时响应。
//

import CryptoKit
import Foundation

// MARK: - 进度数据结构

struct CopyItemProgressUpdate {
    enum Phase {
        case copying
        case verifying
    }

    var copiedBytes: Int64
    var totalBytes: Int64
    var bytesPerSecond: Double
    var phase: Phase

    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(copiedBytes) / Double(totalBytes)))
    }

    var etaSeconds: Double? {
        guard bytesPerSecond > 1, totalBytes > copiedBytes else { return nil }
        return Double(totalBytes - copiedBytes) / bytesPerSecond
    }
}

// 任务级进度沿用 Models/CopyTask.swift 中的 CopyProgressSnapshot

// MARK: - 控制信号

/// 暂停 / 继续 / 取消（线程安全，可在分块粒度生效）
final class CopyControl: @unchecked Sendable {

    private let lock = NSLock()
    private var paused = false
    private var cancelled = false

    var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func pause() {
        lock.lock()
        paused = true
        lock.unlock()
    }

    func resume() {
        lock.lock()
        paused = false
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        paused = false
        lock.unlock()
    }

    func reset() {
        lock.lock()
        paused = false
        cancelled = false
        lock.unlock()
    }

    /// 暂停时原地等待；已取消则抛出
    func waitUntilResumed() throws {
        while true {
            lock.lock()
            let isPaused = paused
            let isCancelled = cancelled
            lock.unlock()

            if isCancelled { throw CopyEngineError.cancelled }
            if !isPaused { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    func throwIfCancelled() throws {
        lock.lock()
        let isCancelled = cancelled
        lock.unlock()
        if isCancelled { throw CopyEngineError.cancelled }
    }
}

// MARK: - 错误

enum CopyEngineError: LocalizedError {
    case cancelled
    case destinationNotWritable(path: String)
    case insufficientSpace(requiredBytes: Int64, availableBytes: Int64)
    case sourceUnreadable(path: String, reason: String)
    case destinationUnwritable(path: String, reason: String)
    case verificationFailed(fileName: String, sourceHash: String, destinationHash: String)
    case noCopyableItems

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "拷贝已取消"
        case .destinationNotWritable(let path):
            return "目标位置不可写入：\(path)"
        case .insufficientSpace(let required, let available):
            return "目标空间不足：需要 \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file))，可用 \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))"
        case .sourceUnreadable(let path, let reason):
            return "源文件不可读取：\((path as NSString).lastPathComponent)（\(reason)）"
        case .destinationUnwritable(let path, let reason):
            return "目标文件写入失败：\((path as NSString).lastPathComponent)（\(reason)）"
        case .verificationFailed(let name, _, _):
            return "校验失败：\(name)"
        case .noCopyableItems:
            return "没有需要拷贝的素材"
        }
    }

    /// 是否应判定为源文件异常（相机卡读不稳定 / 素材损坏）
    var impliesSourceProblem: Bool {
        switch self {
        case .sourceUnreadable, .verificationFailed:
            return true
        default:
            return false
        }
    }
}

// MARK: - 速度计

struct TransferSpeedMeter {

    private var window: [(time: TimeInterval, bytes: Int64)] = []
    private var smoothed: Double = 0
    private let windowSeconds: TimeInterval = 3

    var bytesPerSecond: Double { smoothed }

    mutating func reset(bytes: Int64 = 0, at time: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        window = [(time, bytes)]
        smoothed = 0
    }

    mutating func update(totalBytes: Int64,
                         at time: TimeInterval = Date().timeIntervalSinceReferenceDate) -> Double {
        window.append((time, totalBytes))
        while window.count > 2, let first = window.first, time - first.time > windowSeconds {
            window.removeFirst()
        }
        guard let first = window.first, let last = window.last, last.time > first.time else {
            return smoothed
        }
        let deltaBytes = Double(last.bytes - first.bytes)
        let deltaTime = last.time - first.time
        guard deltaBytes > 0, deltaTime > 0 else { return smoothed }
        let instant = deltaBytes / deltaTime
        smoothed = smoothed <= 0 ? instant : smoothed * 0.7 + instant * 0.3
        return smoothed
    }
}

// MARK: - 断点续拷 journal

struct CopyJournalEntry: Codable {
    var sourcePath: String
    var destinationPath: String
    var relativePath: String
    var fileSize: Int64
    var copiedBytes: Int64
    var status: String
    var attemptCount: Int
    var sourceHash: String?
    var destinationHash: String?
    var updatedAt: Date
}

struct CopyJournal: Codable {
    var version: Int
    var taskID: UUID
    var taskName: String
    var destinationRootPath: String
    var createdAt: Date
    var updatedAt: Date
    var entries: [String: CopyJournalEntry]

    static let currentVersion = 1
}

/// journal 持久化（线程安全、原子写、按间隔节流）
final class CopyJournalStore: @unchecked Sendable {

    private let lock = NSLock()
    private let url: URL
    private var journal: CopyJournal
    private var lastSaveAt: Date
    private let saveInterval: TimeInterval

    init(url: URL, journal: CopyJournal, saveInterval: TimeInterval = 2) {
        self.url = url
        self.journal = journal
        self.lastSaveAt = .distantPast
        self.saveInterval = saveInterval
    }

    var fileURL: URL { url }

    func noteItem(_ record: CopyItemRecord, destinationPath: String) {
        lock.lock()
        journal.entries[record.sourceURL.path] = CopyJournalEntry(
            sourcePath: record.sourceURL.path,
            destinationPath: destinationPath,
            relativePath: record.relativePath,
            fileSize: record.fileSize,
            copiedBytes: record.copiedBytes,
            status: record.status.rawValue,
            attemptCount: record.attemptCount,
            sourceHash: record.sourceHash,
            destinationHash: record.destinationHash,
            updatedAt: Date()
        )
        journal.updatedAt = Date()
        lock.unlock()
        save(force: true)
    }

    func noteProgress(sourcePath: String, copiedBytes: Int64) {
        lock.lock()
        if var entry = journal.entries[sourcePath] {
            entry.copiedBytes = copiedBytes
            entry.status = CopyItemStatus.copying.rawValue
            entry.updatedAt = Date()
            journal.entries[sourcePath] = entry
        }
        journal.updatedAt = Date()
        lock.unlock()
        save(force: false)
    }

    func entry(forSourcePath path: String) -> CopyJournalEntry? {
        lock.lock()
        defer { lock.unlock() }
        return journal.entries[path]
    }

    var entries: [CopyJournalEntry] {
        lock.lock()
        defer { lock.unlock() }
        return Array(journal.entries.values)
    }

    func save(force: Bool) {
        lock.lock()
        let now = Date()
        if !force, now.timeIntervalSince(lastSaveAt) < saveInterval {
            lock.unlock()
            return
        }
        lastSaveAt = now
        journal.updatedAt = now
        let snapshot = journal
        lock.unlock()

        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory,
                                                 withIntermediateDirectories: true,
                                                 attributes: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - 引擎

final class CopyEngine: @unchecked Sendable {

    static let defaultChunkSize = HashService.defaultChunkSize
    static let minimumChunkSize = HashService.minimumChunkSize
    static let journalDirectoryName = "journal"

    /// 单块大小（默认 4MB）
    let chunkSize: Int

    private let hashService = HashService()
    private let journalLock = NSLock()
    private var journalCache: [UUID: CopyJournal] = [:]
    private var journalRoots: [UUID: URL] = [:]

    init(chunkSize: Int = CopyEngine.defaultChunkSize) {
        self.chunkSize = max(CopyEngine.minimumChunkSize, chunkSize)
    }

    // MARK: - 空间与权限

    /// 目标剩余空间是否足够（预留 1% + 64MB 余量）
    func checkSpace(requiredBytes: Int64, at destinationRoot: URL) throws {
        guard requiredBytes > 0 else { return }
        if let available = availableBytes(at: destinationRoot) {
            let reserved = requiredBytes / 100 + 64 * 1024 * 1024
            if available < requiredBytes + reserved {
                throw CopyEngineError.insufficientSpace(requiredBytes: requiredBytes + reserved,
                                                        availableBytes: available)
            }
        }
    }

    func availableBytes(at url: URL) -> Int64? {
        do {
            let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let capacity = values.volumeAvailableCapacityForImportantUsage {
                return Int64(capacity)
            }
        } catch {
            // 回退到 syscall
        }
        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
           let free = attributes[.systemFreeSize] as? NSNumber {
            return free.int64Value
        }
        return nil
    }

    /// 目标目录可写性
    func ensureDestinationWritable(_ root: URL) throws {
        var isDirectory: ObjCBool = false
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw CopyEngineError.destinationNotWritable(path: root.path)
            }
        } else {
            do {
                try fileManager.createDirectory(at: root,
                                                withIntermediateDirectories: true,
                                                attributes: nil)
            } catch {
                throw CopyEngineError.destinationNotWritable(path: root.path)
            }
        }
        guard fileManager.isWritableFile(atPath: root.path) else {
            throw CopyEngineError.destinationNotWritable(path: root.path)
        }
    }

    // MARK: - 单文件拷贝

    /// 拷贝单个素材（返回带最终状态的记录；仅取消会抛错，其余失败体现在 status 上）
    func copyItem(_ item: CopyItemRecord,
                  to destinationURL: URL,
                  verificationMode: VerificationMode = .sha256,
                  maxRetryCount: Int = 3,
                  startOffset: Int64 = 0,
                  control: CopyControl? = nil,
                  checkpoint: ((Int64) -> Void)? = nil,
                  progress: ((CopyItemProgressUpdate) -> Void)? = nil) async throws -> CopyItemRecord {
        let destination = destinationURL.standardizedFileURL
        let chunk = chunkSize
        let attempts = max(1, maxRetryCount)

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let record = try CopyEngine.performCopy(item: item,
                                                            destination: destination,
                                                            verificationMode: verificationMode,
                                                            maxAttempts: attempts,
                                                            startOffset: startOffset,
                                                            chunkSize: chunk,
                                                            control: control,
                                                            checkpoint: checkpoint,
                                                            progress: progress)
                    continuation.resume(returning: record)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - 任务级拷贝

    /// 执行整份拷贝任务（支持 journal 断点续拷）
    ///
    /// 所有前置 I/O（建目录 / 建去重索引 / 校验空间 / 读 journal）都通过 `runOffMain` 切到后台队列，
    /// 主线程只接收阶段文案与进度回调，因此目标目录内文件再多也不会冻结界面。
    ///
    /// - Parameter phase: 准备阶段文案回调（如「正在建立去重索引…」），在后台线程调用，进入写入阶段后回调 nil
    func run(task: CopyTask,
             control: CopyControl? = nil,
             resumeFromJournal: Bool = true,
             deduplication: DedupService? = nil,
             phase: ((String?) -> Void)? = nil,
             progress: ((CopyProgressSnapshot) -> Void)? = nil,
             itemUpdate: ((CopyItemRecord) -> Void)? = nil) async throws -> CopyTask {

        var task = task
        let root = task.destinationRootURL.standardizedFileURL
        task.destinationRootURL = root
        Self.smoke("engine.run 开始 items=\(task.items.count)")

        try control?.throwIfCancelled()

        // 1) 目标目录可写性：可能触发 createDirectory，放到后台
        phase?("正在检查目标目录…")
        try await runOffMain { try self.ensureDestinationWritable(root) }
        try control?.throwIfCancelled()

        // 2) 去重索引：可能递归遍历上万文件，必须离开主线程，并逐段回报进度、可随时取消
        if let deduplication {
            try await prepareDeduplication(deduplication, root: root, control: control, phase: phase)
            try control?.throwIfCancelled()
        }

        let copyable = task.items.filter { $0.status != .completed && $0.status != .skipped }
        guard !copyable.isEmpty else { throw CopyEngineError.noCopyableItems }

        // 3) 空间校验：volumeAvailableCapacity 也是同步 syscall，同样放后台
        let requiredBytes = copyable.reduce(Int64(0)) { $0 + max($1.fileSize, 0) }
        phase?("正在校验可用空间…")
        try await runOffMain { try self.checkSpace(requiredBytes: requiredBytes, at: root) }
        try control?.throwIfCancelled()

        // 4) journal 读取（磁盘 I/O）也放后台，避免首帧卡顿
        phase?("正在准备断点续拷记录…")
        let journalStore = try await runOffMainValue { self.makeJournalStore(for: task, root: root, resume: resumeFromJournal) }

        let tracker = TaskProgressTracker(totalItems: task.items.count,
                                          totalBytes: task.items.reduce(Int64(0)) { $0 + max($1.fileSize, 0) },
                                          skippedItems: task.items.filter { $0.status == .skipped }.count,
                                          completedItems: task.items.filter { $0.status == .completed }.count)

        task.startedAt = task.startedAt ?? Date()
        if task.status == .pending || task.status == .preparing {
            task.status = .running
        }
        phase?(nil)

        for index in task.items.indices {
            let item = task.items[index]
            if item.status == .completed || item.status == .skipped { continue }
            if item.status == .cancelled { continue }

            try control?.waitUntilResumed()
            try control?.throwIfCancelled()

            let relative = item.relativePath.isEmpty ? item.fileName : item.relativePath
            let destination = root.appendingPathComponent(relative)
            tracker.beginItem(item.fileName)

            // journal 断点续拷：目标已有部分内容且大小吻合才续传
            var startOffset: Int64 = 0
            if resumeFromJournal,
               let entry = journalStore.entry(forSourcePath: item.sourceURL.path),
               entry.status != CopyItemStatus.completed.rawValue,
               entry.copiedBytes > 0,
               entry.copiedBytes < max(item.fileSize, 1),
               let size = existingFileSize(at: destination),
               size == entry.copiedBytes {
                startOffset = entry.copiedBytes
            }

            // 去重（文件名 + SHA-256 双判）：命中则跳过该项，不重复写入
            if let deduplication,
               let note = deduplicationSkipNote(item: item,
                                                service: deduplication,
                                                resumeOffset: startOffset) {
                var skippedRecord = item
                skippedRecord.status = .skipped
                skippedRecord.dedupNote = note
                skippedRecord.destinationURL = destination
                task.items[index] = skippedRecord
                tracker.finishItem(skippedRecord)
                journalStore.noteItem(skippedRecord, destinationPath: destination.path)
                itemUpdate?(skippedRecord)
                if let snapshot = tracker.snapshot(includeCurrent: false) {
                    progress?(snapshot)
                }
                continue
            }

            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true,
                                                        attributes: nil)
            } catch {
                var record = item
                record.status = .failed
                record.lastError = CopyEngineError.destinationUnwritable(path: destination.path,
                                                                          reason: "无法创建目标目录").localizedDescription
                record.destinationURL = destination
                task.items[index] = record
                tracker.finishItem(record)
                journalStore.noteItem(record, destinationPath: destination.path)
                itemUpdate?(record)
                continue
            }

            var record: CopyItemRecord
            Self.smoke("开始拷贝 \(item.fileName) size=\(item.fileSize)")
            do {
                record = try await copyItem(item,
                                            to: destination,
                                            verificationMode: task.verificationMode,
                                            maxRetryCount: task.maxRetryCount,
                                            startOffset: startOffset,
                                            control: control,
                                            checkpoint: { copied in
                                                journalStore.noteProgress(sourcePath: item.sourceURL.path,
                                                                          copiedBytes: copied)
                                                if let snapshot = tracker.update(itemBytes: copied) {
                                                    progress?(snapshot)
                                                }
                                            },
                                            progress: { update in
                                                if let snapshot = tracker.update(itemProgress: update) {
                                                    progress?(snapshot)
                                                }
                                            })
            } catch let error as CopyEngineError {
                if case .cancelled = error {
                    var cancelledRecord = item
                    cancelledRecord.status = .cancelled
                    task.items[index] = cancelledRecord
                    journalStore.noteItem(cancelledRecord, destinationPath: destination.path)
                    journalStore.save(force: true)
                    task.status = .cancelled
                    task.finishedAt = Date()
                    throw error
                }
                var failedRecord = item
                failedRecord.status = .failed
                failedRecord.lastError = error.localizedDescription
                failedRecord.destinationURL = destination
                record = failedRecord
            }

            record.destinationURL = destination
            task.items[index] = record
            tracker.finishItem(record)
            journalStore.noteItem(record, destinationPath: destination.path)
            if record.status == .completed, let deduplication {
                // 逐条只更新内存索引，落盘在任务收尾统一做一次（原来每拷完一个文件就整表落盘，上万文件时是 O(n²)）
                deduplication.register(fileName: record.fileName,
                                       fileSize: record.fileSize,
                                       absolutePath: destination.path,
                                       relativePath: record.relativePath,
                                       sha256: record.destinationHash ?? record.sourceHash,
                                       persistTo: nil)
            }
            itemUpdate?(record)

            if let snapshot = tracker.snapshot(includeCurrent: false) {
                task.progress = snapshot
                progress?(snapshot)
            }
        }

        task.finishedAt = Date()
        Self.smoke("engine.run 循环结束 completed=\(task.items.filter { $0.status == .completed }.count) failed=\(task.items.filter { $0.status == .failed }.count) skipped=\(task.items.filter { $0.status == .skipped }.count)")
        if let snapshot = tracker.snapshot(includeCurrent: false) {
            task.progress = snapshot
            progress?(snapshot)
        }
        if task.items.contains(where: { $0.status == .failed }) {
            task.status = .failed
        } else {
            task.status = .completed
        }

        // 去重索引落盘：整份任务只做一次，且放到后台，避免收尾时卡主线程
        if let deduplication, deduplication.hasUnsavedChanges {
            Self.smoke("engine.run 开始落盘去重索引")
            try await runOffMain { deduplication.persistIndex(at: root) }
        }

        Self.smoke("engine.run 返回 status=\(task.status.displayName)")
        return task
    }

    // MARK: - 后台执行工具

    /// 自测日志（仅在设置 REELCOPY_SMOKE_LOG 时写文件，线程安全）
    nonisolated static func smoke(_ message: String) {
        guard let path = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_LOG"],
              !path.isEmpty else { return }
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(stamp.string(from: Date()))] engine: \(message)\n"
        let url = URL(fileURLWithPath: path)
        objc_sync_enter(CopyEngine.self)
        defer { objc_sync_exit(CopyEngine.self) }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            if let data = line.data(using: .utf8) { handle.write(data) }
            try? handle.close()
        } else {
            try? line.data(using: .utf8)?.write(to: url)
        }
    }

    /// 把同步阻塞工作扔到全局后台队列执行（Void 版本），调用方等待期间主线程不受影响
    private func runOffMain(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try work()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 把同步阻塞工作扔到全局后台队列执行并取回结果
    private func runOffMainValue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - 去重联动

    /// 目标库索引按需构建（同一根目录只扫描一次）
    ///
    /// 扫描在后台队列执行，每 128 个文件回调一次进度，取消信号来自 `CopyControl`，
    /// 因此「建立去重索引」阶段界面可正常交互，也能立刻取消。
    private func prepareDeduplication(_ service: DedupService,
                                      root: URL,
                                      control: CopyControl?,
                                      phase: ((String?) -> Void)?) async throws {
        if service.indexedRootPath == root.path { return }

        phase?("正在建立去重索引…")
        // 取证钩子（仅 REELCOPY_HB_DEMO 环境变量存在时生效）：人为让该前置阶段停顿若干秒，
        // 用于验证「阶段长时间无进展时任务卡仍显示仍在处理」的心跳兜底，不影响正常运行。
        if let demo = ProcessInfo.processInfo.environment["REELCOPY_HB_DEMO"],
           let seconds = Double(demo), seconds > 0 {
            try await runOffMain { Thread.sleep(forTimeInterval: seconds) }
        }
        try await runOffMain {
            var lastReport = Date.distantPast
            service.buildIndex(at: root,
                               persist: false,
                               shouldCancel: { control?.isCancelled ?? false },
                               progress: { count, path in
                                   guard Date().timeIntervalSince(lastReport) > 0.25 else { return }
                                   lastReport = Date()
                                   let name = (path as NSString).lastPathComponent
                                   phase?("正在建立去重索引…已扫描 \(count) 个文件（\(name)）")
                               })
        }
    }

    /// 双判去重：同名 + 同大小 + 同 SHA-256 才跳过；返回跳过原因，未命中返回 nil
    private func deduplicationSkipNote(item: CopyItemRecord,
                                       service: DedupService,
                                       resumeOffset: Int64) -> String? {
        // 断点续拷场景不参与去重（目标文件未写完，属同一个待完成条目）
        guard resumeOffset == 0 else { return nil }

        let verdict = service.evaluate(fileName: item.fileName, fileSize: item.fileSize)

        switch verdict {
        case .duplicate:
            return "目标库已存在同名且内容一致的素材（SHA-256 相同），已跳过"
        case let .needsHashCheck(matched):
            guard let sourceHash = try? HashService.sha256HexSynchronously(of: item.sourceURL) else {
                return nil
            }
            let matchedURL = URL(fileURLWithPath: matched.absolutePath)
            guard let destinationHash = try? HashService.sha256HexSynchronously(of: matchedURL) else {
                return nil
            }
            service.updateHash(destinationHash, forAbsolutePath: matched.absolutePath)
            let resolved = service.resolve(entry: matched,
                                           sourceHash: sourceHash,
                                           destinationHash: destinationHash)
            guard resolved.shouldSkip else { return nil }
            return "目标库已存在同名同大小且 SHA-256 一致的素材（\(matched.relativePath)），已跳过"
        case .unique, .sameNameDifferentSize, .sameNameDifferentContent:
            return nil
        }
    }

    // MARK: - journal 访问

    static func journalURL(taskID: UUID, destinationRoot: URL) -> URL {
        destinationRoot
            .appendingPathComponent(DedupService.metadataDirectoryName, isDirectory: true)
            .appendingPathComponent(journalDirectoryName, isDirectory: true)
            .appendingPathComponent("\(taskID.uuidString).json", isDirectory: false)
    }

    private func makeJournalStore(for task: CopyTask, root: URL, resume: Bool) -> CopyJournalStore {
        let url = Self.journalURL(taskID: task.id, destinationRoot: root)
        var journal: CopyJournal

        if resume, let cached = cachedJournal(taskID: task.id) {
            journal = cached
        } else if resume, let loaded = Self.loadJournal(at: url) {
            journal = loaded
        } else {
            journal = CopyJournal(version: CopyJournal.currentVersion,
                                  taskID: task.id,
                                  taskName: task.name,
                                  destinationRootPath: root.path,
                                  createdAt: Date(),
                                  updatedAt: Date(),
                                  entries: [:])
        }

        journal.destinationRootPath = root.path
        journal.updatedAt = Date()
        cache(journal: journal, root: root)

        let store = CopyJournalStore(url: url, journal: journal)
        store.save(force: true)
        return store
    }

    private func cache(journal: CopyJournal, root: URL) {
        journalLock.lock()
        journalCache[journal.taskID] = journal
        journalRoots[journal.taskID] = root
        journalLock.unlock()
    }

    private func cachedJournal(taskID: UUID) -> CopyJournal? {
        journalLock.lock()
        defer { journalLock.unlock() }
        return journalCache[taskID]
    }

    static func loadJournal(at url: URL) -> CopyJournal? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CopyJournal.self, from: data)
    }

    /// 历史遗留 / 已完成的记录（UI 展示断点信息）
    func resumeState(for taskID: UUID) -> [CopyItemRecord] {
        guard let journal = cachedJournal(taskID: taskID) else { return [] }
        return journal.entries.values.compactMap { entry in
            guard entry.copiedBytes > 0, entry.status != CopyItemStatus.completed.rawValue else { return nil }
            let url = URL(fileURLWithPath: entry.sourcePath)
            let kind = MediaKind.kind(for: url) ?? .image
            var record = CopyItemRecord(sourceURL: url,
                                        destinationURL: URL(fileURLWithPath: entry.destinationPath),
                                        relativePath: entry.relativePath,
                                        fileName: url.lastPathComponent,
                                        kind: kind,
                                        fileSize: entry.fileSize)
            record.copiedBytes = entry.copiedBytes
            record.status = CopyItemStatus(rawValue: entry.status) ?? .pending
            record.attemptCount = entry.attemptCount
            record.sourceHash = entry.sourceHash
            record.destinationHash = entry.destinationHash
            return record
        }
    }

    /// 任务完成（或用户放弃）后清理 journal
    func clearJournal(taskID: UUID, destinationRoot: URL? = nil) {
        journalLock.lock()
        let root = destinationRoot ?? journalRoots[taskID]
        journalCache.removeValue(forKey: taskID)
        journalLock.unlock()

        if let root {
            try? FileManager.default.removeItem(at: Self.journalURL(taskID: taskID, destinationRoot: root))
        }
    }

    private func existingFileSize(at url: URL) -> Int64? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
            return Int64(size)
        }
        return nil
    }

    // MARK: - 单个文件的同步实现

    private static func performCopy(item: CopyItemRecord,
                                    destination: URL,
                                    verificationMode: VerificationMode,
                                    maxAttempts: Int,
                                    startOffset: Int64,
                                    chunkSize: Int,
                                    control: CopyControl?,
                                    checkpoint: ((Int64) -> Void)?,
                                    progress: ((CopyItemProgressUpdate) -> Void)?) throws -> CopyItemRecord {

        var record = item
        let sourceURL = item.sourceURL

        guard FileManager.default.isReadableFile(atPath: sourceURL.path) else {
            record.status = .failed
            record.isSourceSuspected = true
            record.lastError = CopyEngineError.sourceUnreadable(path: sourceURL.path, reason: "文件不存在或无读取权限").localizedDescription
            return record
        }

        let totalBytes = max(item.fileSize, HashService.fileSize(at: sourceURL))
        record.fileSize = totalBytes

        var offset = min(max(0, startOffset), totalBytes)
        var lastFailure: CopyEngineError?
        var sourceSuspected = false

        for attempt in 1...maxAttempts {
            record.attemptCount = attempt
            if attempt > 1 {
                offset = 0
                try? FileManager.default.removeItem(at: destination)
            }

            do {
                try control?.waitUntilResumed()
                let result = try transfer(source: sourceURL,
                                          destination: destination,
                                          totalBytes: totalBytes,
                                          startOffset: offset,
                                          chunkSize: chunkSize,
                                          verificationMode: verificationMode,
                                          control: control,
                                          checkpoint: checkpoint,
                                          progress: progress)

                record.copiedBytes = totalBytes
                record.sourceHash = result.sourceHash
                record.destinationHash = result.destinationHash
                record.status = .completed
                record.lastError = nil
                record.isSourceSuspected = false
                return record
            } catch let error as CopyEngineError {
                if case .cancelled = error {
                    record.status = .cancelled
                    record.lastError = error.localizedDescription
                    throw error
                }
                lastFailure = error
                if error.impliesSourceProblem {
                    sourceSuspected = true
                }
                // 续传起点失效：下一轮从头开始
                offset = 0
            } catch {
                lastFailure = .destinationUnwritable(path: destination.path,
                                                     reason: error.localizedDescription)
            }
        }

        record.status = .failed
        record.isSourceSuspected = sourceSuspected
        record.lastError = lastFailure?.localizedDescription ?? "拷贝失败"
        return record
    }

    // MARK: - 分块传输 + 校验

    private struct TransferResult {
        var sourceHash: String?
        var destinationHash: String?
    }

    private static func transfer(source: URL,
                                 destination: URL,
                                 totalBytes: Int64,
                                 startOffset: Int64,
                                 chunkSize: Int,
                                 verificationMode: VerificationMode,
                                 control: CopyControl?,
                                 checkpoint: ((Int64) -> Void)?,
                                 progress: ((CopyItemProgressUpdate) -> Void)?) throws -> TransferResult {

        let sourceHandle: FileHandle
        do {
            sourceHandle = try FileHandle(forReadingFrom: source)
        } catch {
            throw CopyEngineError.sourceUnreadable(path: source.path, reason: error.localizedDescription)
        }
        defer { try? sourceHandle.close() }

        var hasher = SHA256()
        var resumeOffset = startOffset

        if resumeOffset > 0 {
            do {
                try sourceHandle.seek(toOffset: UInt64(resumeOffset))
            } catch {
                throw CopyEngineError.sourceUnreadable(path: source.path, reason: error.localizedDescription)
            }
        } else {
            hasher = SHA256()
        }

        let opened = try openDestination(at: destination, resumeOffset: resumeOffset)
        let destinationHandle = opened.handle
        resumeOffset = opened.offset
        defer { try? destinationHandle.close() }

        var written = resumeOffset
        var meter = TransferSpeedMeter()
        meter.reset(bytes: written)

        var lastCheckpointAt = Date.distantPast

        while true {
            try control?.waitUntilResumed()

            let chunk: Data?
            do {
                chunk = try sourceHandle.read(upToCount: chunkSize)
            } catch {
                throw CopyEngineError.sourceUnreadable(path: source.path, reason: error.localizedDescription)
            }
            guard let chunk, !chunk.isEmpty else { break }

            do {
                try destinationHandle.write(contentsOf: chunk)
            } catch {
                throw CopyEngineError.destinationUnwritable(path: destination.path,
                                                            reason: error.localizedDescription)
            }

            if resumeOffset == 0 { hasher.update(data: chunk) }
            written += Int64(chunk.count)

            let speed = meter.update(totalBytes: written)
            progress?(CopyItemProgressUpdate(copiedBytes: written,
                                             totalBytes: totalBytes,
                                             bytesPerSecond: speed,
                                             phase: .copying))

            let now = Date()
            if now.timeIntervalSince(lastCheckpointAt) >= 2 {
                lastCheckpointAt = now
                try? destinationHandle.synchronize()
                checkpoint?(written)
            }
        }

        try? destinationHandle.synchronize()

        // 尺寸校验：目标必须与源一致，否则视为写失败
        let writtenSize = HashService.fileSize(at: destination)
        guard writtenSize == totalBytes else {
            throw CopyEngineError.destinationUnwritable(path: destination.path,
                                                        reason: "写入长度不一致（\(writtenSize)/\(totalBytes)）")
        }

        guard verificationMode.isEnabled else {
            return TransferResult(sourceHash: nil, destinationHash: nil)
        }

        progress?(CopyItemProgressUpdate(copiedBytes: totalBytes,
                                         totalBytes: totalBytes,
                                         bytesPerSecond: meter.bytesPerSecond,
                                         phase: .verifying))

        let destinationHash: String
        do {
            destinationHash = try HashService.sha256HexSynchronously(of: destination,
                                                                     chunkSize: chunkSize)
        } catch {
            throw CopyEngineError.destinationUnwritable(path: destination.path,
                                                        reason: "目标文件读取失败")
        }

        let sourceHash: String
        if resumeOffset == 0 {
            // 边拷边算，无需重读源文件
            sourceHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } else {
            do {
                sourceHash = try HashService.sha256HexSynchronously(of: source, chunkSize: chunkSize)
            } catch {
                throw CopyEngineError.sourceUnreadable(path: source.path,
                                                       reason: "源文件复算哈希失败")
            }
        }

        if verificationMode == .strict {
            // 严格模式：源文件从磁盘重新读取复算一次，排除读取过程中的偶发错误
            let recheck: String
            do {
                recheck = try HashService.sha256HexSynchronously(of: source, chunkSize: chunkSize)
            } catch {
                throw CopyEngineError.sourceUnreadable(path: source.path, reason: "源文件复算哈希失败")
            }
            guard recheck == sourceHash else {
                throw CopyEngineError.sourceUnreadable(path: source.path, reason: "两次读取哈希不一致")
            }
        }

        guard sourceHash == destinationHash else {
            throw CopyEngineError.verificationFailed(fileName: source.lastPathComponent,
                                                     sourceHash: sourceHash,
                                                     destinationHash: destinationHash)
        }

        return TransferResult(sourceHash: sourceHash, destinationHash: destinationHash)
    }

    /// 打开（或续开）目标文件
    private static func openDestination(at url: URL, resumeOffset: Int64) throws -> (handle: FileHandle, offset: Int64) {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(),
                                         withIntermediateDirectories: true,
                                         attributes: nil)

        if resumeOffset > 0,
           fileManager.fileExists(atPath: url.path),
           let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize,
           Int64(size) == resumeOffset {
            do {
                let handle = try FileHandle(forUpdating: url)
                try handle.seek(toOffset: UInt64(resumeOffset))
                return (handle, resumeOffset)
            } catch {
                throw CopyEngineError.destinationUnwritable(path: url.path, reason: "无法续写目标文件")
            }
        }

        guard fileManager.createFile(atPath: url.path, contents: nil, attributes: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            throw CopyEngineError.destinationUnwritable(path: url.path, reason: "无法创建目标文件")
        }
        return (handle, 0)
    }
}

// MARK: - 任务级进度聚合

final class TaskProgressTracker: @unchecked Sendable {

    private let lock = NSLock()
    private var meter = TransferSpeedMeter()
    private let totalItems: Int
    private var completedItems: Int
    private var failedItems: Int = 0
    private var skippedItems: Int
    private let totalBytes: Int64
    private var finishedBytes: Int64 = 0
    private var currentItemBytes: Int64 = 0
    private var currentItemName: String = ""
    private var emittedAt: TimeInterval = 0
    private let startedAt = Date()
    private let emitInterval: TimeInterval = 0.1

    init(totalItems: Int, totalBytes: Int64, skippedItems: Int, completedItems: Int) {
        self.totalItems = totalItems
        self.totalBytes = totalBytes
        self.skippedItems = skippedItems
        self.completedItems = completedItems
    }

    func beginItem(_ name: String) {
        lock.lock()
        currentItemName = name
        currentItemBytes = 0
        lock.unlock()
    }

    func update(itemProgress: CopyItemProgressUpdate) -> CopyProgressSnapshot? {
        lock.lock()
        currentItemBytes = itemProgress.copiedBytes
        let bytes = finishedBytes + currentItemBytes
        let speed = meter.update(totalBytes: bytes)
        let snapshot = makeSnapshotLocked(bytes: bytes, speed: speed)
        let shouldEmit = snapshot.emitAllowed
        if shouldEmit { emittedAt = Date().timeIntervalSinceReferenceDate }
        lock.unlock()
        return shouldEmit ? snapshot.snapshot : nil
    }

    func update(itemBytes: Int64) -> CopyProgressSnapshot? {
        lock.lock()
        currentItemBytes = itemBytes
        let bytes = finishedBytes + currentItemBytes
        let speed = meter.update(totalBytes: bytes)
        let snapshot = makeSnapshotLocked(bytes: bytes, speed: speed)
        let shouldEmit = snapshot.emitAllowed
        if shouldEmit { emittedAt = Date().timeIntervalSinceReferenceDate }
        lock.unlock()
        return shouldEmit ? snapshot.snapshot : nil
    }

    func finishItem(_ record: CopyItemRecord) {
        lock.lock()
        switch record.status {
        case .completed:
            completedItems += 1
            finishedBytes += record.fileSize
        case .skipped:
            skippedItems += 1
            finishedBytes += record.fileSize
        case .failed:
            failedItems += 1
            finishedBytes += max(record.copiedBytes, 0)
        default:
            finishedBytes += max(record.copiedBytes, 0)
        }
        currentItemBytes = 0
        lock.unlock()
    }

    func snapshot(includeCurrent: Bool) -> CopyProgressSnapshot? {
        lock.lock()
        let bytes = includeCurrent ? finishedBytes + currentItemBytes : finishedBytes
        let speed = meter.bytesPerSecond
        let result = makeSnapshotLocked(bytes: bytes, speed: speed)
        lock.unlock()
        return result.snapshot
    }

    private func makeSnapshotLocked(bytes: Int64, speed: Double) -> (snapshot: CopyProgressSnapshot, emitAllowed: Bool) {
        let snapshot = CopyProgressSnapshot(totalBytes: max(totalBytes, bytes),
                                            copiedBytes: bytes,
                                            totalItems: totalItems,
                                            completedItems: completedItems,
                                            failedItems: failedItems,
                                            skippedItems: skippedItems,
                                            bytesPerSecond: speed,
                                            currentFileName: currentItemName,
                                            startedAt: startedAt)
        let now = Date().timeIntervalSinceReferenceDate
        return (snapshot, now - emittedAt >= emitInterval)
    }
}
