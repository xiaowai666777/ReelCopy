//
//  HashService.swift
//  ReelCopy（拓卡）
//
//  流式 SHA-256：CryptoKit 增量计算，FileHandle 4MB 分块读取，不整块载入内存。
//

#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#endif
import Foundation

// MARK: - 进度

struct HashProgress {
    var processedBytes: Int64
    var totalBytes: Int64

    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(processedBytes) / Double(totalBytes)))
    }
}

// MARK: - 错误

enum HashError: LocalizedError {
    case cannotOpen(url: URL)
    case readFailed(url: URL, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .cannotOpen(let url):
            return "无法打开文件进行校验：\(url.lastPathComponent)"
        case .readFailed(let url, let underlying):
            return "读取文件失败：\(url.lastPathComponent)（\(underlying.localizedDescription)）"
        }
    }
}

// MARK: - 服务

/// 无内部可变状态，可并发调用
final class HashService: @unchecked Sendable {

    static let defaultChunkSize = 4 * 1024 * 1024
    static let minimumChunkSize = 64 * 1024

    // MARK: - 文件哈希

    /// 计算文件 SHA-256（十六进制小写）
    /// - Parameters:
    ///   - progress: 进度回调；在后台线程触发，界面层需自行切回主线程
    func sha256Hex(of url: URL,
                   chunkSize: Int = HashService.defaultChunkSize,
                   useNoCache: Bool = true,
                   progress: ((HashProgress) -> Void)? = nil) async throws -> String {
        let totalBytes = Self.fileSize(at: url)
        let normalizedChunk = max(Self.minimumChunkSize, chunkSize)

        return try await Task.detached(priority: .utility) { () throws -> String in
            try Self.computeSHA256(url: url,
                                   totalBytes: totalBytes,
                                   chunkSize: normalizedChunk,
                                   useNoCache: useNoCache,
                                   progress: progress)
        }.value
    }

    /// 校验源文件与目标文件是否一致
    func verifyCopy(source: URL,
                    destination: URL,
                    chunkSize: Int = HashService.defaultChunkSize,
                    progress: ((HashProgress) -> Void)? = nil) async throws -> Bool {
        let sourceHash = try await sha256Hex(of: source, chunkSize: chunkSize, progress: nil)
        let destinationHash = try await sha256Hex(of: destination, chunkSize: chunkSize, progress: progress)
        return sourceHash == destinationHash
    }

    /// 计算两个文件哈希并返回结果对
    func hashPair(source: URL, destination: URL) async throws -> (source: String, destination: String) {
        let sourceHash = try await sha256Hex(of: source)
        let destinationHash = try await sha256Hex(of: destination)
        return (sourceHash, destinationHash)
    }

    // MARK: - 便捷

    /// 同步计算 SHA-256（供已经在后台线程内运行的拷贝引擎直接复用，避免二次切线程）
    static func sha256HexSynchronously(of url: URL,
                                       chunkSize: Int = HashService.defaultChunkSize,
                                       useNoCache: Bool = true,
                                       control: CopyControl? = nil,
                                       progress: ((HashProgress) -> Void)? = nil) throws -> String {
        try computeSHA256(url: url,
                          totalBytes: HashService.fileSize(at: url),
                          chunkSize: max(HashService.minimumChunkSize, chunkSize),
                          useNoCache: useNoCache,
                          control: control,
                          progress: progress)
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func fileSize(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
            return Int64(size)
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? NSNumber {
            return size.int64Value
        }
        return 0
    }

    // MARK: - 同步核心

    private static func computeSHA256(url: URL,
                                      totalBytes: Int64,
                                      chunkSize: Int,
                                      useNoCache: Bool,
                                      control: CopyControl? = nil,
                                      progress: ((HashProgress) -> Void)?) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw HashError.cannotOpen(url: url)
        }
        defer { try? handle.close() }

        if useNoCache {
            // 避免大文件哈希污染系统文件缓存
            #if canImport(Darwin)
            _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
            #endif
        }

        var hasher = SHA256()
        var processed: Int64 = 0

        while true {
            try control?.waitUntilResumed()
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: chunkSize)
            } catch {
                throw HashError.readFailed(url: url, underlying: error)
            }

            guard let chunk, !chunk.isEmpty else { break }

            hasher.update(data: chunk)
            processed += Int64(chunk.count)
            progress?(HashProgress(processedBytes: processed, totalBytes: totalBytes))
        }

        try control?.throwIfCancelled()
        guard processed == totalBytes else {
            throw HashError.readFailed(url: url, underlying: CocoaError(.fileReadCorruptFile))
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
