//
//  VolumeScannerService.swift
//  ReelCopy（拓卡）
//
//  存储卡递归扫描：扩展名过滤、系统隐藏目录跳过、元数据并发提取、可取消、进度回调。
//

import Foundation

// MARK: - 扫描选项

struct ScanOptions {
    /// 是否递归子目录
    var recursive: Bool = true
    /// 是否包含隐藏文件 / 目录
    var includeHidden: Bool = false
    /// 跳过系统目录（.Spotlight-V100 / .Trashes 等）
    var skipSystemDirectories: Bool = true
    /// 小于该大小的文件忽略
    var minimumFileSize: Int64 = 0
    /// 元数据并发提取数量
    var metadataConcurrency: Int = 4

    static let `default` = ScanOptions()
}

// MARK: - 扫描进度

struct ScanProgress {
    var phase: Phase
    var discoveredFiles: Int
    var processedFiles: Int
    var currentFileName: String
    var discoveredBytes: Int64

    enum Phase: String {
        case enumerating
        case readingMetadata
        case finished

        var displayName: String {
            switch self {
            case .enumerating: return "正在枚举文件"
            case .readingMetadata: return "正在读取元数据"
            case .finished: return "扫描完成"
            }
        }
    }
}

// MARK: - 扫描结果

struct ScanResult {
    var volumeID: String
    var volumeName: String
    var assets: [MediaAsset]
    var startedAt: Date
    var finishedAt: Date
    /// 无法读取的路径
    var unreadablePaths: [String]
    /// 跳过的系统目录
    var skippedDirectories: [String]

    var totalBytes: Int64 { assets.totalBytes }
    var kindCounts: [MediaKind: Int] { assets.kindCounts }

    var duration: TimeInterval {
        max(0, finishedAt.timeIntervalSince(startedAt))
    }

    var summaryText: String {
        "\(assets.count) 个素材 · \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))"
    }
}

// MARK: - 扫描错误

enum ScanError: LocalizedError {
    case volumeNotMounted(path: String)
    case notADirectory(path: String)
    case unsupportedVolume(name: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .volumeNotMounted(let path): return "存储卡未挂载：\(path)"
        case .notADirectory(let path): return "目标不是目录：\(path)"
        case .unsupportedVolume(let name): return "「\(name)」不是外接存储卡 / 读卡器，已拒绝扫描"
        case .cancelled: return "扫描已取消"
        }
    }
}

// MARK: - 服务

final class VolumeScannerService: @unchecked Sendable {

    private let metadataService: MetadataService

    /// 系统 / 卡内垃圾目录（小写比较）
    private static let skippedDirectoryNames: Set<String> = [
        ".spotlight-v100",
        ".trashes",
        ".fseventsd",
        ".temporaryitems",
        ".documentrevisions-v100",
        ".pkinstallssandboxmanager",
        ".com.apple.timemachine.donotpresent",
        ".appledouble",
        ".reelcopy",
        "system volume information",
        "$recycle.bin",
        "network trash folder",
        "found.000"
    ]

    init(metadataService: MetadataService = MetadataService()) {
        self.metadataService = metadataService
    }

    // MARK: - 扫描入口

    func scan(volume: StorageVolume,
              options: ScanOptions = .default,
              progress: ((ScanProgress) -> Void)? = nil) async throws -> ScanResult {

        let root = volume.mountURL
        // 内置磁盘 / 系统盘绝不进入遍历：扫描器自身兜底拦截，
        // 避免任何调用路径（含自测探针）去遍历 Macintosh HD 之类的卷。
        guard volume.isCardLike else {
            throw ScanError.unsupportedVolume(name: volume.name)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ScanError.notADirectory(path: root.path)
        }

        let startedAt = Date()

        // 1. 枚举候选文件
        let enumeration = try enumerateCandidates(root: root, options: options, progress: progress)
        let candidates = enumeration.candidates
        let skippedDirectories = enumeration.skippedDirectories
        let unreadablePaths = enumeration.unreadablePaths

        if Task.isCancelled {
            throw ScanError.cancelled
        }

        // 2. 并发读取元数据
        let assets = await buildAssets(candidates: candidates, options: options, progress: progress)

        return ScanResult(
            volumeID: volume.id,
            volumeName: volume.name,
            assets: assets,
            startedAt: startedAt,
            finishedAt: Date(),
            unreadablePaths: unreadablePaths,
            skippedDirectories: skippedDirectories
        )
    }

    // MARK: - 枚举

    private struct Candidate {
        var url: URL
        var kind: MediaKind
        var fileSize: Int64
        var modified: Date?
        /// 相对卷根的来源文件夹路径（如 DCIM/100MEDIA），根目录为空串
        var sourceFolder: String
    }

    /// 计算素材所在目录相对卷根的路径；素材直接位于卷根时返回空串
    static func relativeSourceFolder(for url: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let parentPath = url.deletingLastPathComponent().standardizedFileURL.path
        guard parentPath != rootPath else { return "" }
        guard parentPath.hasPrefix(rootPath) else { return parentPath }
        var relative = String(parentPath.dropFirst(rootPath.count))
        while relative.hasPrefix("/") { relative.removeFirst() }
        return relative
    }

    private struct EnumerationOutput {
        var candidates: [Candidate] = []
        var skippedDirectories: [String] = []
        var unreadablePaths: [String] = []
    }

    private func enumerateCandidates(root: URL,
                                     options: ScanOptions,
                                     progress: ((ScanProgress) -> Void)?) throws -> EnumerationOutput {

        var skippedDirectories: [String] = []
        var unreadablePaths: [String] = []

        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .nameKey]
        var enumeratorOptions: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !options.includeHidden {
            enumeratorOptions.insert(.skipsHiddenFiles)
        }

        guard let enumerator = FileManager.default.enumerator(at: root,
                                                             includingPropertiesForKeys: keys,
                                                             options: enumeratorOptions,
                                                             errorHandler: { url, _ in
            unreadablePaths.append(url.path)
            return true
        }) else {
            throw ScanError.volumeNotMounted(path: root.path)
        }

        var candidates: [Candidate] = []
        let resourceKeys = Set(keys)
        var discoveredBytes: Int64 = 0
        var lastReport = Date.distantPast

        for case let url as URL in enumerator {
            if Task.isCancelled { break }

            let values = try? url.resourceValues(forKeys: resourceKeys)
            guard values != nil else { unreadablePaths.append(url.path); continue }

            if values?.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            if values?.isDirectory == true {
                let name = (values?.name ?? url.lastPathComponent).lowercased()
                if options.skipSystemDirectories, Self.skippedDirectoryNames.contains(name) {
                    skippedDirectories.append(url.path)
                    enumerator.skipDescendants()
                }
                if !options.recursive, url.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path {
                    enumerator.skipDescendants()
                }
                continue
            }

            guard values?.isRegularFile == true else { continue }
            guard let kind = MediaKind.kind(for: url) else { continue }

            let fileSize = Int64(values?.fileSize ?? 0)
            guard fileSize > 0 else { unreadablePaths.append(url.path); continue }
            guard fileSize >= options.minimumFileSize else { continue }

            candidates.append(Candidate(url: url,
                                        kind: kind,
                                        fileSize: fileSize,
                                        modified: values?.contentModificationDate,
                                        sourceFolder: Self.relativeSourceFolder(for: url, root: root)))
            discoveredBytes += fileSize

            // 限频回调，避免刷爆主线程
            let now = Date()
            if now.timeIntervalSince(lastReport) > 0.15 {
                lastReport = now
                progress?(ScanProgress(phase: .enumerating,
                                       discoveredFiles: candidates.count,
                                       processedFiles: 0,
                                       currentFileName: url.lastPathComponent,
                                       discoveredBytes: discoveredBytes))
            }
        }

        progress?(ScanProgress(phase: .enumerating,
                               discoveredFiles: candidates.count,
                               processedFiles: 0,
                               currentFileName: "",
                               discoveredBytes: discoveredBytes))

        return EnumerationOutput(candidates: candidates,
                                 skippedDirectories: skippedDirectories,
                                 unreadablePaths: unreadablePaths)
    }

    // MARK: - 元数据

    private func buildAssets(candidates: [Candidate],
                             options: ScanOptions,
                             progress: ((ScanProgress) -> Void)?) async -> [MediaAsset] {

        guard !candidates.isEmpty else { return [] }

        var assets: [MediaAsset] = []
        assets.reserveCapacity(candidates.count)

        let total = candidates.count
        let batchSize = max(1, options.metadataConcurrency)
        var index = 0
        var lastReport = Date.distantPast

        while index < total {
            if Task.isCancelled { break }

            let upper = min(index + batchSize, total)
            let batch = Array(candidates[index..<upper])

            let metadataList = await withTaskGroup(of: (Int, MediaMetadata).self) { group -> [(Int, MediaMetadata)] in
                for (offset, candidate) in batch.enumerated() {
                    let position = index + offset
                    let service = self.metadataService
                    let url = candidate.url
                    let kind = candidate.kind
                    group.addTask {
                        let metadata = await service.metadata(for: url, kind: kind)
                        return (position, metadata)
                    }
                }

                var collected: [(Int, MediaMetadata)] = []
                collected.reserveCapacity(batch.count)
                for await item in group {
                    collected.append(item)
                }
                return collected.sorted { $0.0 < $1.0 }
            }

            for (position, metadata) in metadataList {
                let candidate = candidates[position]
                assets.append(makeAsset(candidate: candidate, metadata: metadata))
            }

            index = upper

            let now = Date()
            if now.timeIntervalSince(lastReport) > 0.15 || index >= total {
                lastReport = now
                progress?(ScanProgress(phase: .readingMetadata,
                                       discoveredFiles: total,
                                       processedFiles: min(index, total),
                                       currentFileName: assets.last?.fileName ?? "",
                                       discoveredBytes: assets.totalBytes))
            }
        }

        progress?(ScanProgress(phase: .finished,
                               discoveredFiles: total,
                               processedFiles: assets.count,
                               currentFileName: "",
                               discoveredBytes: assets.totalBytes))

        SessionClassifier.alignSidecars(&assets)
        return assets
    }

    private func makeAsset(candidate: Candidate, metadata: MediaMetadata) -> MediaAsset {
        if ProcessInfo.processInfo.environment["RC_DEBUG_META"] != nil {
            let line = "[RC-META] \(candidate.url.lastPathComponent) kind=\(candidate.kind.rawValue) dur=\(metadata.duration.map { String(format: "%.2f", $0) } ?? "nil") size=\(metadata.pixelWidth)x\(metadata.pixelHeight) fps=\(metadata.frameRate.map { String(format: "%.1f", $0) } ?? "nil")\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        return MediaAsset(
            url: candidate.url,
            kind: candidate.kind,
            fileSize: metadata.fileSize > 0 ? metadata.fileSize : candidate.fileSize,
            captureDate: metadata.captureDate ?? Date(timeIntervalSince1970: 0),
            sourceModifiedAt: candidate.modified,
            captureDateSource: metadata.captureDateSource,
            pixelWidth: metadata.pixelWidth,
            pixelHeight: metadata.pixelHeight,
            frameRate: metadata.frameRate,
            duration: metadata.duration,
            cameraModel: metadata.cameraModel,
            lensModel: metadata.lensModel,
            sourceFolder: candidate.sourceFolder
        )
    }
}
