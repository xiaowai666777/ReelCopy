//
//  ThumbnailService.swift
//  ReelCopy（拓卡）
//
//  异步缩略图生成 + 内存缓存。
//  图片 / RAW：ImageIO（优先内嵌预览，次选首帧解码后降采样）；视频：AVAssetImageGenerator 取首帧，
//  失败时回退 QuickLook。失败必须携带可定位原因，调用方据此在界面上说明，而不是静默占位。
//

import AppKit
import AVFoundation
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

// MARK: - 失败原因

enum ThumbnailFailure: Error, Equatable {
    /// 文件不存在或路径为空
    case fileMissing(String)
    /// 进程无读取权限（沙盒 / 隐私授权拒绝）
    case unreadable(String)
    /// 图像解码失败
    case decodeFailed(String)
    /// 视频无可用画面
    case noVideoFrame(String)
    /// 任务被取消
    case cancelled

    var reasonText: String {
        switch self {
        case .fileMissing(let detail):
            return "文件不存在或已被移除：\(detail)"
        case .unreadable(let detail):
            return "无法读取文件内容：\(detail)"
        case .decodeFailed(let detail):
            return "解码失败：\(detail)"
        case .noVideoFrame(let detail):
            return "取首帧失败：\(detail)"
        case .cancelled:
            return "生成已取消"
        }
    }
}

// MARK: - 跨线程传递包装

/// NSImage 的 Sendable 一致性在 macOS 14 才可用，这里用显式包装跨隔离域传递解码结果。
struct ThumbnailBox: @unchecked Sendable {
    let image: NSImage
}

// MARK: - 服务

final class ThumbnailService: @unchecked Sendable {

    /// 缓存值：连同生成尺寸一起存，避免不同尺寸互相覆盖
    private struct Entry {
        let image: NSImage
    }

    private let cache = NSCache<NSString, NSImage>()
    private let ioQueue: DispatchQueue
    private let lock = NSLock()
    /// 同一缓存键正在生成的任务，重复请求共享同一个 Task，避免重复解码
    private var inFlight: [String: Task<ThumbnailBox, Error>] = [:]

    /// 供界面显示的统计（命中 / 未命中 / 失败），便于自测核对
    private(set) var hitCount = 0
    private(set) var missCount = 0
    private(set) var failureCount = 0

    init(cacheLimitMB: Int = 256) {
        cache.countLimit = 4_000
        cache.totalCostLimit = cacheLimitMB * 1024 * 1024
        ioQueue = DispatchQueue(label: "com.reelcopy.thumbnail.io",
                                qos: .utility,
                                attributes: .concurrent)
    }

    // MARK: 尺寸换算

    /// 请求 0（或 <= 1）表示按原始分辨率解码，用于预览浮层
    static let originalResolution: CGFloat = 0

    /// 把「点尺寸」换算成解码像素尺寸：乘以屏幕 backingScale（Retina = 2），
    /// 再留 headroom 倍余量供 .fill 裁切与轻微放大，避免放大后发虚。
    static func retinaPixelSize(forPointSize points: CGFloat,
                                displayScale: CGFloat? = nil,
                                headroom: CGFloat = 2) -> CGFloat {
        let scale = displayScale ?? Self.currentDisplayScale
        let raw = points * max(1, scale) * max(1, headroom)
        return max(64, raw.rounded(.up))
    }

    /// 主屏 backingScale（Retina 为 2.0，外接 1x 屏为 1.0）
    static var currentDisplayScale: CGFloat {
        NSScreen.main?.backingScaleFactor ?? 2
    }

    // MARK: 缓存键

    /// 缓存键 = 规范化绝对路径 + 请求的最大像素边长。
    /// 路径不含时序信息，不同目录的同名文件不会互相命中；尺寸不同也不会复用同一张图。
    static func cacheKey(url: URL, maxPixelSize: CGFloat) -> String {
        let path = url.standardizedFileURL.path
        return "v2|\(path)|\(Int(maxPixelSize.rounded()))"
    }

    func cachedImage(for url: URL, maxPixelSize: CGFloat) -> NSImage? {
        cache.object(forKey: Self.cacheKey(url: url, maxPixelSize: maxPixelSize) as NSString)
    }

    func invalidate(url: URL) {
        for size in [0, 96, 192, 160, 320, 600, 640, 1024, 2048] {
            cache.removeObject(forKey: Self.cacheKey(url: url, maxPixelSize: CGFloat(size)) as NSString)
        }
    }

    func clearCache() {
        cache.removeAllObjects()
        lock.lock()
        inFlight.removeAll()
        lock.unlock()
    }

    // MARK: 入口

    /// 取缩略图。命中缓存立即返回；否则异步生成，同一键的并发请求共享同一次生成。
    func thumbnail(for url: URL,
                   kind: MediaKind,
                   maxPixelSize: CGFloat = 320) async throws -> NSImage {
        let key = Self.cacheKey(url: url, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: key as NSString) {
            bump { hitCount += 1 }
            return hit
        }

        let task: Task<ThumbnailBox, Error> = sharedTask(key: key) {
            Task<ThumbnailBox, Error> { [weak self] in
                guard let self else { throw ThumbnailFailure.cancelled }
                let image = try await self.generate(url: url, kind: kind, maxPixelSize: maxPixelSize)
                self.store(image, key: key, maxPixelSize: maxPixelSize)
                return ThumbnailBox(image: image)
            }
        }

        defer { releaseInFlight(key: key) }

        do {
            bump { missCount += 1 }
            return try await task.value.image
        } catch let failure as ThumbnailFailure {
            bump { failureCount += 1 }
            throw failure
        } catch {
            bump { failureCount += 1 }
            throw ThumbnailFailure.decodeFailed(error.localizedDescription)
        }
    }

    /// 同步加锁取出/登记同键任务（避免在异步上下文中直接使用 NSLock）
    private func sharedTask(key: String,
                            make: () -> Task<ThumbnailBox, Error>) -> Task<ThumbnailBox, Error> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = inFlight[key] { return existing }
        let created = make()
        inFlight[key] = created
        return created
    }

    private func releaseInFlight(key: String) {
        lock.lock()
        if inFlight[key] != nil { inFlight[key] = nil }
        lock.unlock()
    }

    private func store(_ image: NSImage, key: String, maxPixelSize: CGFloat) {
        let cost = Int(max(maxPixelSize, 64) * max(maxPixelSize, 64) * 4)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    private func bump(_ body: () -> Void) {
        lock.lock()
        body()
        lock.unlock()
    }

    // MARK: 生成分发

    private func generate(url: URL,
                          kind: MediaKind,
                          maxPixelSize: CGFloat) async throws -> NSImage {
        guard !url.path.isEmpty else { throw ThumbnailFailure.fileMissing("空路径") }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ThumbnailFailure.fileMissing(url.lastPathComponent)
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw ThumbnailFailure.unreadable("无读取权限（\(url.lastPathComponent)）")
        }

        switch kind {
        case .image, .raw:
            return try await imageThumbnail(url: url, kind: kind, maxPixelSize: maxPixelSize)
        case .video:
            return try await videoThumbnail(url: url, maxPixelSize: maxPixelSize)
        case .sidecar:
            return await MainActor.run { NSWorkspace.shared.icon(forFile: url.path) }
        }
    }

    // MARK: 图片 / RAW

    private func imageThumbnail(url: URL,
                                kind: MediaKind,
                                maxPixelSize: CGFloat) async throws -> NSImage {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                continuation.resume(with: Result {
                    try Self.makeImageThumbnail(url: url, kind: kind, maxPixelSize: maxPixelSize)
                })
            }
        }
    }

    /// 原图长边像素：用于「按原始分辨率解码」时把 WithTransform 的缩放上限设成原尺寸
    /// （显式给上限才能真正触发缩略图管线的方向校正，同时不损失有效分辨率）
    static func longEdgePixelSize(of source: CGImageSource) -> Int {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return 4096
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return max(max(width, height), 1)
    }

    private static func makeImageThumbnail(url: URL,
                                           kind: MediaKind,
                                           maxPixelSize: CGFloat) throws -> NSImage {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            throw ThumbnailFailure.unreadable("ImageIO 无法打开（\(url.lastPathComponent)）")
        }
        guard CGImageSourceGetCount(source) > 0 else {
            throw ThumbnailFailure.decodeFailed("图像源不含任何画面")
        }

        let typeName = CGImageSourceGetType(source).flatMap { $0 as String } ?? "未知类型"
        let wantsOriginal = maxPixelSize <= 1

        // 0. 预览浮层：按原始分辨率解码，绝不用缩略图放大。
        //    11x：必须带 kCGImageSourceCreateThumbnailWithTransform，否则 EXIF Orientation
        //    不会被应用，竖拍照片（缓存 4032×3024 + 方向 6）会横着显示成横构图。
        //    这里把「最大像素边长」设为原图长边，等效于原分辨率解码但方向已摆正。
        if wantsOriginal {
            let longEdge = Self.longEdgePixelSize(of: source)
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longEdge,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            // 极少数文件只能取到内嵌预览时，也取尽可能大的边长而不是直接失败
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }

        // 1. 相机 JPEG 常见的坑：内嵌 EXIF 缩略图只有 160px 左右，
        //    用 FromImageIfAbsent 会直接返回这张小图再被放大 → 糊。
        //    先看内嵌缩略图实际尺寸，够大才用；不够就强制从原图重采样。
        if !wantsOriginal, kind != .raw {
            if let embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary) {
                return NSImage(cgImage: embedded, size: NSSize(width: embedded.width, height: embedded.height))
            }
        }

        // 2. RAW：优先内嵌预览（不解码整张原始数据，代价可控）
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }

        // 2. RAW 无内嵌预览：退化为解码首帧并降采样
        if kind == .raw,
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
               kCGImageSourceShouldCacheImmediately: true
           ] as CFDictionary) {
            let scaled = Self.downscaled(cgImage, maxPixelSize: maxPixelSize)
            return NSImage(cgImage: scaled, size: NSSize(width: scaled.width, height: scaled.height))
        }

        // 3. 普通图片兜底：直接解码首帧再降采样（少数带损坏缩略图段的文件）
        if let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) {
            let scaled = Self.downscaled(cgImage, maxPixelSize: maxPixelSize)
            return NSImage(cgImage: scaled, size: NSSize(width: scaled.width, height: scaled.height))
        }

        let status = CGImageSourceGetStatus(source).rawValue
        throw ThumbnailFailure.decodeFailed("\(typeName) 状态码 \(status)")
    }

    /// 按最长边等比缩小，避免大图整体驻留内存
    static func downscaled(_ cgImage: CGImage, maxPixelSize: CGFloat) -> CGImage {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let longest = max(width, height)
        guard longest > maxPixelSize, maxPixelSize > 1 else { return cgImage }
        let scale = maxPixelSize / longest
        let targetWidth = Int((width * scale).rounded())
        let targetHeight = Int((height * scale).rounded())

        guard let context = CGContext(data: nil,
                                      width: max(1, targetWidth),
                                      height: max(1, targetHeight),
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return cgImage
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage() ?? cgImage
    }

    // MARK: 视频

    private func videoThumbnail(url: URL, maxPixelSize: CGFloat) async throws -> NSImage {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])

        let duration: CMTime
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard !tracks.isEmpty else {
                throw ThumbnailFailure.noVideoFrame("未找到视频轨（\(url.lastPathComponent)）")
            }
            duration = (try? await asset.load(.duration)) ?? .zero
        } catch let failure as ThumbnailFailure {
            throw failure
        } catch {
            throw ThumbnailFailure.noVideoFrame(error.localizedDescription)
        }

        let candidates: [CMTime] = {
            var times: [CMTime] = [CMTime(seconds: 0.1, preferredTimescale: 600)]
            let seconds = duration.seconds
            if seconds.isFinite, seconds > 0.6 {
                times.append(CMTime(seconds: min(seconds * 0.5, 3.0), preferredTimescale: 600))
            }
            times.append(.zero)
            return times
        }()

        if #available(macOS 13.0, *) {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)

            var lastError = "无可用帧"
            for time in candidates {
                do {
                    let (cgImage, _) = try await generator.image(at: time)
                    return NSImage(cgImage: cgImage,
                                   size: NSSize(width: cgImage.width, height: cgImage.height))
                } catch {
                    lastError = error.localizedDescription
                }
            }

            // 生成器失败时的第二层兜底：QuickLook
            if let image = await Self.quickLookThumbnail(url: url, maxPixelSize: maxPixelSize) {
                return image
            }
            throw ThumbnailFailure.noVideoFrame(lastError)
        }

        if let image = await Self.quickLookThumbnail(url: url, maxPixelSize: maxPixelSize) {
            return image
        }
        throw ThumbnailFailure.noVideoFrame("QuickLook 未能生成缩略图")
    }

    private static func quickLookThumbnail(url: URL, maxPixelSize: CGFloat) async -> NSImage? {
        let generator = QLThumbnailGenerator.shared
        let request = QLThumbnailGenerator.Request(fileAt: url,
                                                   size: CGSize(width: maxPixelSize, height: maxPixelSize),
                                                   scale: 1,
                                                   representationTypes: .thumbnail)
        return await withCheckedContinuation { continuation in
            generator.generateBestRepresentation(for: request) { representation, _ in
                guard let representation else {
                    continuation.resume(returning: nil)
                    return
                }
                let cgImage = representation.cgImage
                continuation.resume(returning: NSImage(cgImage: cgImage,
                                                       size: NSSize(width: cgImage.width,
                                                                    height: cgImage.height)))
            }
        }
    }
}

// MARK: - NSLock 便捷封装

extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
