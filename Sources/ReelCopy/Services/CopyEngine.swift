//
//  CopyEngine.swift
//  ReelCopy（拓卡）
//
//  拷贝引擎：4MB 分块流式读写 → 实时速度 / 剩余时间 → SHA-256 双端校验 → 失败重拷（默认 3 次）
//  → 仍失败标记源文件异常 → journal 断点续拷。
//  约束：全程不允许整块读入内存；不允许阻塞主线程；取消 / 暂停可在分块粒度即时响应。
//

#if canImport(CryptoKit)
import CryptoKit
#endif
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

    static let currentVersion = 2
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
        save(force: false)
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
        #if canImport(Darwin)
        do {
            let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let capacity = values.volumeAvailableCapacityForImportantUsage {
                return Int64(capacity)
            }
        } catch {
            // 回退到 syscall
        }
        #endif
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
                  preserveTimestamps: Bool = true,
                  chunkOverride: Int? = nil,
                  control: CopyControl? = nil,
                  checkpoint: ((Int64) -> Void)? = nil,
                  progress: ((CopyItemProgressUpdate) -> Void)? = nil) async throws -> CopyItemRecord {
        let destination = destinationURL.standardizedFileURL
        let chunk = min(32 * 1024 * 1024, max(Self.minimumChunkSize, chunkOverride ?? chunkSize))
        let attempts = 1 + min(10, max(0, maxRetryCount))

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let record = try CopyEngine.performCopy(item: item,
                                                            destination: destination,
                                                            verificationMode: verificationMode,
                                                            maxAttempts: attempts,
                                                            preserveTimestamps: preserveTimestamps,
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
        let sourceRoot = task.sourceRootURL
        #if os(macOS)
        let originalSource = task.sourceVolumeUUID
        let originalTarget = task.destinationVolumeUUID
        #endif
        try await runOffMain {
            try SafeDestination.validate(source: sourceRoot, destination: root)
            #if os(macOS)
            try SafeDestination.checkVolume(at: sourceRoot, expected: originalSource)
            try SafeDestination.checkVolume(at: root, expected: originalTarget)
            #endif
            guard FileManager.default.fileExists(atPath: sourceRoot.path),
                  FileManager.default.fileExists(atPath: root.path) else {
                throw CopyEngineError.destinationUnwritable(path: root.path, reason: "来源或目标已断开，请重新连接")
            }
            try self.ensureDestinationWritable(root)
            _ = try SafeDestination.child(root: root, relative: ".reelcopy/journal")
            _ = try SafeDestination.child(root: root, relative: ".reelcopy/dedup-index.json")
        }
        try control?.throwIfCancelled()

        // 2) 去重索引：可能递归遍历上万文件，必须离开主线程，并逐段回报进度、可随时取消
        if let deduplication {
            try await prepareDeduplication(deduplication, root: root, control: control, phase: phase)
            try control?.throwIfCancelled()
        }

        let copyable = task.items.filter { $0.status != .completed && $0.status != .skipped }
        guard !copyable.isEmpty else { throw CopyEngineError.noCopyableItems }

        // 跳过已有副本后，再逐文件检查空间。续拷只需预留尚未写入的字节。
        try control?.throwIfCancelled()

        // 4) journal 读取（磁盘 I/O）也放后台，避免首帧卡顿
        phase?("正在准备断点续拷记录…")
        let journalStore = try await runOffMainValue { self.makeJournalStore(for: task, root: root, resume: resumeFromJournal) }

        defer {
            journalStore.save(force: true)
            if let saved = Self.loadJournal(at: journalStore.fileURL) {
                cache(journal: saved, root: root)
            }
        }
        let tracker = TaskProgressTracker(totalItems: task.items.count,
                                          totalBytes: task.items.reduce(Int64(0)) { $0 + max($1.fileSize, 0) },
                                          skippedItems: task.items.filter { $0.status == .skipped }.count,
                                          completedItems: task.items.filter { $0.status == .completed }.count,
                                          finishedBytes: task.items.filter { $0.status.isSuccess }.reduce(0) { $0 + $1.fileSize })

        task.startedAt = task.startedAt ?? Date()
        if task.status == .pending || task.status == .preparing {
            task.status = .running
        }
        phase?(nil)

        for index in task.items.indices {
            let item = task.items[index]
            if item.status == .completed || item.status == .skipped { continue }


            try control?.waitUntilResumed()
            try control?.throwIfCancelled()

            #if os(macOS)
            try SafeDestination.checkVolume(at: sourceRoot, expected: originalSource)
            try SafeDestination.checkVolume(at: root, expected: originalTarget)
            #endif
            let relative = item.relativePath.isEmpty ? item.fileName : item.relativePath
            let destination = try SafeDestination.child(root: root, relative: relative)
            guard SafeDestination.contains(sourceRoot, item.sourceURL),
                  !SafeDestination.contains(root, item.sourceURL),
                  !SafeDestination.isLink(item.sourceURL) else {
                throw CopyEngineError.sourceUnreadable(path: item.sourceURL.path, reason: "来源越界或为符号链接")
            }
            tracker.beginItem(item.fileName)
            guard SafeDestination.matchesSnapshot(item.sourceURL, size: item.fileSize, modified: item.sourceModifiedAt) else {
                var changed = item
                changed.status = .failed
                changed.lastError = "来源已改变或不可读，请重新扫描"
                task.items[index] = changed
                tracker.finishItem(changed)
                journalStore.noteItem(changed, destinationPath: destination.path)
                itemUpdate?(changed)
                continue
            }

            // Only an item-specific staging file can be resumed. Never append to a named user file.
            let stage = SafeDestination.stage(for: destination, itemID: item.id)
            let staged = SafeDestination.regularSize(stage, singleLink: true) ?? 0
            let startOffset: Int64 = resumeFromJournal && staged > 0 && staged <= item.fileSize ? staged : 0
            if let deduplication,
               let skippedRecord = try duplicate(item: item, planned: destination, root: root,
                                                  service: deduplication, control: control) {
                task.items[index] = skippedRecord
                tracker.finishItem(skippedRecord)
                journalStore.noteItem(skippedRecord, destinationPath: skippedRecord.destinationURL?.path ?? destination.path)
                itemUpdate?(skippedRecord)
                if let snapshot = tracker.snapshot(includeCurrent: false) {
                    progress?(snapshot)
                }
                continue
            }

            do {
                try checkSpace(requiredBytes: max(0, item.fileSize - startOffset), at: root)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true,
                                                        attributes: nil)
            } catch {
                var record = item
                record.status = .failed
                record.lastError = error.localizedDescription
                record.destinationURL = destination
                task.items[index] = record
                tracker.finishItem(record)
                journalStore.noteItem(record, destinationPath: destination.path)
                itemUpdate?(record)
                continue
            }

            var pending = item
            pending.copiedBytes = startOffset
            pending.status = .copying
            journalStore.noteItem(pending, destinationPath: destination.path)
            var record: CopyItemRecord
            Self.smoke("开始拷贝 \(item.fileName) size=\(item.fileSize)")
            do {
                record = try await copyItem(item,
                                            to: destination,
                                            verificationMode: task.verificationMode,
                                            maxRetryCount: task.maxRetryCount,
                                            startOffset: startOffset,
                                            preserveTimestamps: task.preserveTimestamps ?? true,
                                            chunkOverride: task.chunkSizeBytes,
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
                    cancelledRecord.copiedBytes = SafeDestination.regularSize(stage, singleLink: true) ?? 0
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
            } catch {
                record = item
                record.status = .failed
                record.lastError = error.localizedDescription
                record.destinationURL = destination
            }

            let published = record.destinationURL ?? destination
            record.destinationURL = published
            if published.lastPathComponent != destination.lastPathComponent {
                record.fileName = published.lastPathComponent
                record.relativePath = ((relative as NSString).deletingLastPathComponent as NSString)
                    .appendingPathComponent(record.fileName)
            }
            task.items[index] = record
            tracker.finishItem(record)
            journalStore.noteItem(record, destinationPath: published.path)
            if record.status == .completed, let deduplication {
                // 逐条只更新内存索引，落盘在任务收尾统一做一次（原来每拷完一个文件就整表落盘，上万文件时是 O(n²)）
                deduplication.register(fileName: record.fileName,
                                       fileSize: record.fileSize,
                                       absolutePath: published.path,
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
    private static let smokeLock = NSLock()
    nonisolated static func smoke(_ message: String) {
        guard let path = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_LOG"],
              !path.isEmpty else { return }
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(stamp.string(from: Date()))] engine: \(message)\n"
        let url = URL(fileURLWithPath: path)
        smokeLock.lock()
        defer { smokeLock.unlock() }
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

    /// Re-read the actual destination in this task's root. A cached hash is never proof of a backup.
    private func duplicate(item: CopyItemRecord, planned: URL, root: URL, service: DedupService,
                           control: CopyControl?) throws -> CopyItemRecord? {
        guard SafeDestination.regularSize(item.sourceURL) == item.fileSize else { return nil }
        var candidates = service.entries(matchingFileName: item.fileName)
            .filter { $0.fileSize == item.fileSize }.map { URL(fileURLWithPath: $0.absolutePath) }
        var index = 1
        while index <= 100_000 {
            try control?.waitUntilResumed()
            let url = SafeDestination.numbered(planned, index: index)
            guard FileManager.default.fileExists(atPath: url.path) else { break }
            candidates.append(url)
            index += 1
        }
        var visited = Set<String>()
        var sourceDigest: String?
        for url in candidates {
            try control?.waitUntilResumed()
            guard visited.insert(url.path).inserted, SafeDestination.contains(root, url),
                  SafeDestination.regularSize(url) == item.fileSize else { continue }
            if sourceDigest == nil {
                sourceDigest = try? HashService.sha256HexSynchronously(of: item.sourceURL, control: control)
                try control?.throwIfCancelled()
            }
            guard let hash = sourceDigest else { return nil }
            let saved = try? HashService.sha256HexSynchronously(of: url, control: control)
            try control?.throwIfCancelled()
            guard saved == hash,
                  SafeDestination.matchesSnapshot(item.sourceURL, size: item.fileSize, modified: item.sourceModifiedAt),
                  SafeDestination.regularSize(url) == item.fileSize else { continue }
            let relative = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            var match = item
            match.destinationURL = url
            match.relativePath = relative
            match.status = .skipped
            match.lastError = nil
            match.isSourceSuspected = false
            match.sourceHash = hash
            match.destinationHash = saved
            match.dedupNote = "目标库中内容一致，已跳过（\(relative)）"
            return match
        }
        return nil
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

        if resume, let loaded = Self.loadJournal(at: url),
           loaded.version == CopyJournal.currentVersion, loaded.taskID == task.id,
           loaded.destinationRootPath == root.path {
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
        journalRoots.removeValue(forKey: taskID)
        journalLock.unlock()

        if let root, let url = try? SafeDestination.child(root: root, relative: ".reelcopy/journal/\(taskID.uuidString).json"),
           SafeDestination.regularSize(url, singleLink: true) != nil {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - 单个文件的同步实现

    private static func performCopy(item: CopyItemRecord,
                                    destination: URL,
                                    verificationMode: VerificationMode,
                                    maxAttempts: Int,
                                    preserveTimestamps: Bool,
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

        guard sourceURL.standardizedFileURL != destination,
              SafeDestination.matchesSnapshot(sourceURL, size: item.fileSize, modified: item.sourceModifiedAt),
              let totalBytes = SafeDestination.regularSize(sourceURL), totalBytes == item.fileSize else {
            record.status = .failed
            record.lastError = "源文件在扫描后发生变化，或目标与源文件相同"
            return record
        }
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalDate = try manager.attributesOfItem(atPath: sourceURL.path)[.modificationDate] as? Date
        var stage = SafeDestination.stage(for: destination, itemID: item.id)
        var offset = min(max(0, startOffset), totalBytes)
        if offset == 0 && manager.fileExists(atPath: stage.path) {
            stage = SafeDestination.stage(for: destination, itemID: UUID())
        }
        var lastFailure: CopyEngineError?
        var sourceSuspected = false

        for attempt in 1...maxAttempts {
            record.attemptCount = attempt
            do {
                try control?.waitUntilResumed()
                let result = try transfer(source: sourceURL,
                                          destination: stage,
                                          totalBytes: totalBytes,
                                          startOffset: offset,
                                          chunkSize: chunkSize,
                                          verificationMode: verificationMode,
                                          control: control,
                                          checkpoint: checkpoint,
                                          progress: progress)

                try control?.waitUntilResumed()
                let after = try manager.attributesOfItem(atPath: sourceURL.path)[.modificationDate] as? Date
                guard originalDate == after, SafeDestination.regularSize(sourceURL) == totalBytes else {
                    throw CopyEngineError.sourceUnreadable(path: sourceURL.path, reason: "拷贝时源文件已改变")
                }
                if preserveTimestamps, let date = originalDate {
                    try manager.setAttributes([.modificationDate: date], ofItemAtPath: stage.path)
                }
                record.destinationURL = try SafeDestination.publish(stage, to: destination, control: control)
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
            } catch {
                lastFailure = .destinationUnwritable(path: destination.path,
                                                     reason: error.localizedDescription)
            }
            // Keep only this item's private staging file. Never delete or truncate the final destination.
            offset = SafeDestination.regularSize(stage, singleLink: true) ?? 0
            if offset > totalBytes { break }
        }

        record.copiedBytes = offset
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
        let destinationHandle = try SafeDestination.handle(for: destination, resumeAt: startOffset)
        defer { try? destinationHandle.close() }
        var written: Int64 = 0
        // Even with optional final verification disabled, never accept a stale or damaged prefix.
        while written < startOffset {
            try control?.waitUntilResumed()
            let count = Int(min(Int64(chunkSize), startOffset - written))
            guard let prefix = try sourceHandle.read(upToCount: count), prefix.count == count,
                  let prior = try destinationHandle.read(upToCount: count), prefix == prior else {
                try sourceHandle.seek(toOffset: 0)
                try destinationHandle.truncate(atOffset: 0)
                try destinationHandle.seek(toOffset: 0)
                written = 0
                hasher = SHA256()
                break
            }
            hasher.update(data: prefix)
            written += Int64(count)
            progress?(CopyItemProgressUpdate(copiedBytes: written, totalBytes: totalBytes,
                                             bytesPerSecond: 0, phase: .verifying))
        }
        var meter = TransferSpeedMeter()
        meter.reset(bytes: written)

        var lastCheckpointAt = Date()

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

            if verificationMode.isEnabled { hasher.update(data: chunk) }
            written += Int64(chunk.count)

            let speed = meter.update(totalBytes: written)
            progress?(CopyItemProgressUpdate(copiedBytes: written,
                                             totalBytes: totalBytes,
                                             bytesPerSecond: speed,
                                             phase: .copying))

            let now = Date()
            if now.timeIntervalSince(lastCheckpointAt) >= 2 {
                lastCheckpointAt = now
                try destinationHandle.synchronize()
                checkpoint?(written)
            }
        }

        try destinationHandle.synchronize()

        // 尺寸校验：目标必须与源一致，否则视为写失败
        let writtenSize = SafeDestination.regularSize(destination, singleLink: true) ?? -1
        guard written == totalBytes, writtenSize == totalBytes else {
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
                                                                     chunkSize: chunkSize, control: control)
        } catch {
            try control?.throwIfCancelled()
            throw CopyEngineError.destinationUnwritable(path: destination.path,
                                                        reason: "目标文件读取失败")
        }

        let sourceHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()

        if verificationMode == .strict {
            // 严格模式：源文件从磁盘重新读取复算一次，排除读取过程中的偶发错误
            let recheck: String
            do {
                recheck = try HashService.sha256HexSynchronously(of: source, chunkSize: chunkSize, control: control)
            } catch {
                try control?.throwIfCancelled()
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

    init(totalItems: Int, totalBytes: Int64, skippedItems: Int, completedItems: Int, finishedBytes: Int64 = 0) {
        self.finishedBytes = finishedBytes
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
