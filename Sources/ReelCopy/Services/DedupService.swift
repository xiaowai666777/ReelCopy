//
//  DedupService.swift
//  ReelCopy（拓卡）
//
//  去重：文件名 + 大小预筛，SHA-256 终判；目标库索引持久化到 <目标根>/.reelcopy/dedup-index.json。
//  设计要点：索引只缓存已知哈希，缺失哈希时返回 needsHashCheck 由 CopyEngine 现场比对，避免每次全库重算。
//

import Foundation

// MARK: - 索引条目

struct DedupEntry: Hashable, Codable {
    var fileName: String
    var fileSize: Int64
    var sha256: String?
    var relativePath: String
    var absolutePath: String

    init(fileName: String,
         fileSize: Int64,
         sha256: String? = nil,
         relativePath: String = "",
         absolutePath: String = "") {
        self.fileName = fileName
        self.fileSize = fileSize
        self.sha256 = sha256
        self.relativePath = relativePath
        self.absolutePath = absolutePath
    }
}

// MARK: - 去重判定结果

enum DedupVerdict: Equatable {
    case unique
    /// 同名但大小不同：保留，重命名写入
    case sameNameDifferentSize
    /// 同名同大小但内容不同：保留，重命名写入
    case sameNameDifferentContent
    /// 同名同大小：需要哈希确认
    case needsHashCheck(matched: DedupEntry)
    /// 哈希一致：跳过
    case duplicate(matched: DedupEntry)

    var shouldSkip: Bool {
        if case .duplicate = self { return true }
        return false
    }

    var needsHashing: Bool {
        if case .needsHashCheck = self { return true }
        return false
    }

    var displayNote: String? {
        switch self {
        case .unique:
            return nil
        case .sameNameDifferentSize:
            return "同名不同大小，已重命名写入"
        case .sameNameDifferentContent:
            return "同名但内容不同，已重命名写入"
        case .needsHashCheck(let matched):
            return "同名同大小，待哈希确认（\(matched.relativePath.isEmpty ? matched.fileName : matched.relativePath)）"
        case .duplicate(let matched):
            return "已存在相同文件，已跳过（\(matched.relativePath.isEmpty ? matched.fileName : matched.relativePath)）"
        }
    }
}

// MARK: - 服务

final class DedupService: @unchecked Sendable {

    /// 目标库元数据目录名（所有索引 / 日志 / journal 都放这里）
    static let metadataDirectoryName = ".reelcopy"
    static let indexFileName = "dedup-index.json"
    static let indexVersion = 1

    private struct IndexFile: Codable {
        var version: Int
        var rootPath: String
        var updatedAt: Date
        var entries: [DedupEntry]
    }

    private let lock = NSLock()
    private var index: [String: [DedupEntry]] = [:]
    private var rootPath: String?
    private var lastBuiltAt: Date?
    private var isDirty = false

    // MARK: - 状态查询

    /// 当前索引对应的目标根路径（供上层判断是否需要重建索引）
    var indexedRootPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return rootPath
    }

    var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return index.values.reduce(0) { $0 + $1.count }
    }

    var indexedRoot: String? {
        lock.lock()
        defer { lock.unlock() }
        return rootPath
    }

    var indexedAt: Date? {
        lock.lock()
        defer { lock.unlock() }
        return lastBuiltAt
    }

    var hasUnsavedChanges: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isDirty
    }

    /// 索引文件位置
    static func indexURL(for root: URL) -> URL {
        root.appendingPathComponent(metadataDirectoryName, isDirectory: true)
            .appendingPathComponent(indexFileName, isDirectory: false)
    }

    // MARK: - 索引构建

    /// 建立索引（扫描目标根目录下全部媒体文件）
    ///
    /// - Parameters:
    ///   - root: 目标根目录
    ///   - persist: 构建完成后是否立即落盘
    ///   - shouldCancel: 每个文件回调一次，返回 true 时中止扫描（已扫到的结果不提交）
    ///   - progress: 扫描进度回调（已扫描文件数、最近一个文件所在路径），**在后台线程调用**
    @discardableResult
    func buildIndex(at root: URL,
                    persist: Bool = true,
                    shouldCancel: (() -> Bool)? = nil,
                    progress: ((Int, String) -> Void)? = nil) -> [String: [DedupEntry]] {
        let fileManager = FileManager.default
        let standardRoot = root.standardizedFileURL
        let rootPathText = standardRoot.path

        // 旧索引的哈希快照：一次取完，避免逐文件加锁遍历全表（原来在上万文件时是 O(n²)）
        let previousHashes = existingHashMap()

        var result: [String: [DedupEntry]] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        var scanned = 0
        var cancelled = false

        if let enumerator = fileManager.enumerator(at: standardRoot,
                                                   includingPropertiesForKeys: keys,
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                   errorHandler: nil) {
            while let url = enumerator.nextObject() as? URL {
                if scanned % 64 == 0, shouldCancel?() == true {
                    cancelled = true
                    break
                }
                let name = url.lastPathComponent
                // 元数据目录整个剪掉，不再深入（journal / 索引文件都在这里）
                if name == Self.metadataDirectoryName {
                    enumerator.skipDescendants()
                    continue
                }
                scanTick: do {
                    guard MediaKind.kind(for: url) != nil else { break scanTick }
                    guard let values = try? url.resourceValues(forKeys: Set(keys)),
                          values.isRegularFile == true,
                          values.isSymbolicLink != true else { break scanTick }

                    let relative = url.path.hasPrefix(rootPathText)
                        ? String(url.path.dropFirst(rootPathText.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        : name
                    let entry = DedupEntry(fileName: name,
                                           fileSize: Int64(values.fileSize ?? 0),
                                           sha256: previousHashes[url.path],
                                           relativePath: relative,
                                           absolutePath: url.path)
                    result[name.lowercased(), default: []].append(entry)
                }
                scanned += 1
                if scanned % 128 == 0 {
                    progress?(scanned, url.path)
                }
            }
        }

        if cancelled {
            progress?(scanned, "已取消")
            let snapshot: [String: [DedupEntry]]
            lock.lock()
            snapshot = index
            lock.unlock()
            return snapshot
        }

        progress?(scanned, "扫描完成")

        lock.lock()
        index = result
        rootPath = rootPathText
        lastBuiltAt = Date()
        isDirty = true
        lock.unlock()

        if persist {
            persistIndex(at: standardRoot)
        }
        return result
    }

    /// 现有索引的「绝对路径 → SHA-256」快照
    private func existingHashMap() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        var map: [String: String] = [:]
        for entries in index.values {
            for entry in entries where entry.sha256 != nil {
                map[entry.absolutePath] = entry.sha256
            }
        }
        return map
    }

    /// 已有索引中相同路径的记录可复用哈希，避免重建索引时重复计算
    private func knownHash(forAbsolutePath path: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        for entries in index.values {
            if let matched = entries.first(where: { $0.absolutePath == path && $0.sha256 != nil }) {
                return matched.sha256
            }
        }
        return nil
    }

    // MARK: - 持久化

    /// 从磁盘载入索引（不存在或损坏时返回 false）
    @discardableResult
    func loadIndex(at root: URL) -> Bool {
        let url = Self.indexURL(for: root.standardizedFileURL)
        guard let data = try? Data(contentsOf: url) else { return false }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(IndexFile.self, from: data) else { return false }

        var grouped: [String: [DedupEntry]] = [:]
        for entry in file.entries {
            grouped[entry.fileName.lowercased(), default: []].append(entry)
        }

        lock.lock()
        index = grouped
        rootPath = file.rootPath
        lastBuiltAt = file.updatedAt
        isDirty = false
        lock.unlock()
        return true
    }

    /// 写入磁盘（原子写入，失败静默返回 false）
    @discardableResult
    func persistIndex(at root: URL) -> Bool {
        let standardRoot = root.standardizedFileURL

        lock.lock()
        let flat = index.values.flatMap { $0 }
        let rootText = rootPath ?? standardRoot.path
        lock.unlock()

        let directory = standardRoot.appendingPathComponent(Self.metadataDirectoryName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true,
                                                    attributes: nil)
            let file = IndexFile(version: Self.indexVersion,
                                 rootPath: rootText,
                                 updatedAt: Date(),
                                 entries: flat)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(file)
            try data.write(to: Self.indexURL(for: standardRoot), options: .atomic)

            lock.lock()
            isDirty = false
            lock.unlock()
            return true
        } catch {
            return false
        }
    }

    // MARK: - 判定

    /// 文件名 + 大小预筛（sourceHash 已有时可直接终判）
    func evaluate(fileName: String,
                  fileSize: Int64,
                  sourceHash: String? = nil) -> DedupVerdict {
        let key = fileName.lowercased()

        lock.lock()
        let candidates = index[key] ?? []
        lock.unlock()

        guard !candidates.isEmpty else { return .unique }

        let sameSize = candidates.filter { $0.fileSize == fileSize }
        guard !sameSize.isEmpty else { return .sameNameDifferentSize }

        if let sourceHash {
            if let duplicate = sameSize.first(where: { $0.sha256 == sourceHash }) {
                return .duplicate(matched: duplicate)
            }
            if sameSize.contains(where: { $0.sha256 == nil }) {
                return .needsHashCheck(matched: sameSize.first { $0.sha256 == nil } ?? sameSize[0])
            }
            return .sameNameDifferentContent
        }

        if let hashed = sameSize.first(where: { $0.sha256 != nil }) {
            return .needsHashCheck(matched: hashed)
        }
        return .needsHashCheck(matched: sameSize[0])
    }

    /// 兼容旧签名：按素材 + 目标文件名判定
    func evaluate(asset: MediaAsset, prospectiveFileName: String) -> DedupVerdict {
        evaluate(fileName: prospectiveFileName, fileSize: asset.fileSize, sourceHash: nil)
    }

    /// 哈希确认后落定判定
    func resolve(entry: DedupEntry, sourceHash: String, destinationHash: String) -> DedupVerdict {
        sourceHash == destinationHash ? .duplicate(matched: entry) : .sameNameDifferentContent
    }

    /// 目标库中该文件名下的所有条目（UI 展示用）
    func entries(matchingFileName fileName: String) -> [DedupEntry] {
        lock.lock()
        defer { lock.unlock() }
        return index[fileName.lowercased()] ?? []
    }

    // MARK: - 登记

    func register(asset: MediaAsset,
                  fileName: String,
                  relativePath: String,
                  sha256: String?) {
        register(fileName: fileName,
                 fileSize: asset.fileSize,
                 absolutePath: nil,
                 relativePath: relativePath,
                 sha256: sha256)
    }

    /// 新写入文件登记进索引（可选立即落盘）
    func register(fileName: String,
                  fileSize: Int64,
                  absolutePath: String?,
                  relativePath: String,
                  sha256: String?,
                  persistTo root: URL? = nil) {
        let entry = DedupEntry(fileName: fileName,
                               fileSize: fileSize,
                               sha256: sha256,
                               relativePath: relativePath,
                               absolutePath: absolutePath ?? "")

        lock.lock()
        var bucket = index[fileName.lowercased()] ?? []
        if let existing = bucket.firstIndex(where: { $0.absolutePath == entry.absolutePath && $0.relativePath == entry.relativePath }) {
            bucket[existing] = entry
        } else {
            bucket.append(entry)
        }
        index[fileName.lowercased()] = bucket
        isDirty = true
        lock.unlock()

        if let root {
            persistIndex(at: root)
        }
    }

    /// 回填某条目的哈希（避免重复计算）
    func updateHash(_ sha256: String, forAbsolutePath path: String) {
        lock.lock()
        defer { lock.unlock() }
        for (key, entries) in index {
            if let offset = entries.firstIndex(where: { $0.absolutePath == path }) {
                var bucket = entries
                bucket[offset].sha256 = sha256
                index[key] = bucket
                isDirty = true
                return
            }
        }
    }

    /// 目标文件被删除 / 移动后同步移除
    func forget(absolutePath: String) {
        lock.lock()
        defer { lock.unlock() }
        for (key, entries) in index {
            let filtered = entries.filter { $0.absolutePath != absolutePath }
            if filtered.isEmpty {
                index.removeValue(forKey: key)
            } else if filtered.count != entries.count {
                index[key] = filtered
                isDirty = true
            }
        }
    }

    func reset() {
        lock.lock()
        index.removeAll()
        rootPath = nil
        lastBuiltAt = nil
        isDirty = false
        lock.unlock()
    }

    /// 快照（调试 / 自测用）
    func snapshot() -> [DedupEntry] {
        lock.lock()
        defer { lock.unlock() }
        return index.values.flatMap { $0 }
    }
}
