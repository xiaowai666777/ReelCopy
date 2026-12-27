//
//  EjectService.swift
//  ReelCopy（拓卡）
//
//  安全弹出：NSWorkspace unmountAndEjectDevice，带占用重试与错误映射。
//

import AppKit
import Foundation

enum EjectError: LocalizedError {
    case notEjectable(volumeName: String)
    case volumeMissing(volumeName: String)
    case busy(volumeName: String)
    case failed(volumeName: String, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .notEjectable(let name):
            return "「\(name)」不支持安全弹出"
        case .volumeMissing(let name):
            return "「\(name)」已不在挂载状态，无需弹出"
        case .busy(let name):
            return "「\(name)」正被其他程序占用，请关闭相关程序后重试"
        case .failed(let name, let underlying):
            return "「\(name)」弹出失败：\(underlying.localizedDescription)"
        }
    }
}

final class EjectService: @unchecked Sendable {

    /// 重试进度回调（在主线程外触发，调用方自行切回主线程）
    typealias ProgressHandler = @Sendable (String) -> Void

    /// 指数退避节奏（秒）：0.4 → 0.8 → 1.6 → 2.4。
    /// fseventsd / mdfind / 缩略图守护进程对刚写入的卡只是「瞬时占用」，
    /// 1 秒级的重试窗口必然撞在占用未释放的瞬间，退避重试总窗口约 6–8 秒才够用。
    private let retryBackoff: [TimeInterval] = [0.4, 0.8, 1.6, 2.4]
    /// 1 次首发 + 4 次重试 = 最多 5 次尝试（外层仍有 20 秒总超时兜底）
    private var maxAttempts: Int { retryBackoff.count + 1 }

    // MARK: - 对外接口

    /// 安全弹出指定卷
    /// - Parameter progress: 每次重试前的进度文案回调，用于让界面显示「正在等待系统释放占用…」
    func eject(volume: StorageVolume, progress: ProgressHandler? = nil) async throws {
        guard volume.isEjectSupported else {
            throw EjectError.notEjectable(volumeName: volume.name)
        }
        try await eject(mountURL: volume.mountURL, volumeName: volume.name, progress: progress)
    }

    /// 仅凭挂载路径弹出（任务完成后自动弹出使用）
    func eject(volumeAt mountURL: URL,
               volumeName: String? = nil,
               progress: ProgressHandler? = nil) async throws {
        try await eject(mountURL: mountURL,
                        volumeName: volumeName ?? mountURL.lastPathComponent,
                        progress: progress)
    }

    /// 批量弹出（任务结束后调用），返回失败卷名
    func ejectAll(volumes: [StorageVolume]) async -> [String] {
        var failures: [String] = []
        for volume in volumes where volume.isEjectSupported {
            do {
                try await eject(volume: volume)
            } catch {
                failures.append(volume.name)
            }
        }
        return failures
    }

    // MARK: - 内部实现

    private func eject(mountURL: URL,
                       volumeName: String,
                       progress: ProgressHandler? = nil) async throws {
        let path = mountURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw EjectError.volumeMissing(volumeName: volumeName)
        }

        var lastError: Error?
        for attempt in 1...maxAttempts {
            do {
                try await performEject(mountURL: mountURL, volumeName: volumeName)
                return
            } catch let error as EjectError {
                lastError = error
                if case .volumeMissing = error { throw error }
            } catch {
                lastError = error
            }

            if attempt < maxAttempts {
                // 系统进程（fseventsd / mdworker 等）通常几百毫秒内放开占用，
                // 指数退避等待而不是"一次失败即判死"
                let delay = retryBackoff[min(attempt - 1, retryBackoff.count - 1)]
                progress?("正在等待系统释放占用…（第 \(attempt) 次重试）")
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }

        if let lastError {
            throw lastError
        }
        throw EjectError.failed(volumeName: volumeName,
                                underlying: NSError(domain: "ReelCopy.Eject", code: -1))
    }

    private func performEject(mountURL: URL, volumeName: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: mountURL)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: EjectService.mapError(error, volumeName: volumeName))
                }
            }
        }
    }

    private static func mapError(_ error: Error, volumeName: String) -> Error {
        let nsError = error as NSError
        let busyCodes: Set<Int> = [Int(EBUSY), Int(EAGAIN), Int(ETXTBSY)]
        // Cocoa 错误码：260 = 文件（卷）不存在；POSIX 忙 / 权限类错误映射为占用
        if nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError {
            return EjectError.volumeMissing(volumeName: volumeName)
        }
        if nsError.code == NSFileWriteVolumeReadOnlyError {
            return EjectError.busy(volumeName: volumeName)
        }
        if nsError.domain == NSPOSIXErrorDomain && busyCodes.contains(nsError.code) {
            return EjectError.busy(volumeName: volumeName)
        }
        // OSStatus -47 = fBsyErr：卷被占用（NSWorkspace 卸载失败最常见的原因）
        if nsError.domain == NSOSStatusErrorDomain && nsError.code == -47 {
            return EjectError.busy(volumeName: volumeName)
        }
        return EjectError.failed(volumeName: volumeName, underlying: error)
    }
}
