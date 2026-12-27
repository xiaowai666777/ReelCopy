//
//  MetadataService.swift
//  ReelCopy（拓卡）
//
//  元数据提取：
//  - 图片 / RAW：ImageIO（EXIF DateTimeOriginal、像素尺寸、机型、镜头）
//  - 视频：AVFoundation（时长、分辨率、帧率、creationDate）
//  - MXF / AVI / M2TS：轻量头部解析（AVI 可解析宽高/帧率/帧数，MXF/M2TS 仅识别容器）
//  - 全部失败时回退文件系统创建 / 修改时间
//

import AVFoundation
import Foundation
import ImageIO

// MARK: - 元数据结果

struct MediaMetadata {
    var captureDate: Date?
    var captureDateSource: CaptureDateSource
    var pixelWidth: Int
    var pixelHeight: Int
    var frameRate: Double?
    var duration: TimeInterval?
    var cameraModel: String?
    var lensModel: String?
    var fileSize: Int64

    static func fallback(fileSize: Int64) -> MediaMetadata {
        MediaMetadata(
            captureDate: nil,
            captureDateSource: .fileModification,
            pixelWidth: 0,
            pixelHeight: 0,
            frameRate: nil,
            duration: nil,
            cameraModel: nil,
            lensModel: nil,
            fileSize: fileSize
        )
    }
}

// MARK: - 服务

/// 无内部可变状态，可安全跨线程使用
final class MetadataService: @unchecked Sendable {

    private let fileManager = FileManager.default

    // MARK: - 统一入口

    func metadata(for url: URL, kind: MediaKind) async -> MediaMetadata {
        var result: MediaMetadata

        switch kind {
        case .image, .raw:
            result = imageMetadata(for: url)
        case .video:
            result = await videoMetadata(for: url)
        case .sidecar:
            result = .fallback(fileSize: 0)
        }

        result.fileSize = Self.fileSize(at: url)

        // 时间回退链
        if result.captureDate == nil {
            let fallback = fileSystemDate(for: url)
            result.captureDate = fallback.date
            result.captureDateSource = fallback.source
        }

        return result
    }

    // MARK: - 图片 / RAW

    func imageMetadata(for url: URL) -> MediaMetadata {
        var metadata = MediaMetadata.fallback(fileSize: Self.fileSize(at: url))

        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return metadata
        }

        if let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue {
            // 11x：iPhone 等竖拍照片的像素缓存是横的（如 4032×3024），真正的竖构图
            // 记录在 EXIF Orientation（5…8 表示旋转 90°/270°）。这里按方向把宽高换成
            // 「显示尺寸」，否则界面会把竖图当横图（分辨率显示错、缩略图按横框裁切）。
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if orientation >= 5 && orientation <= 8 {
                metadata.pixelWidth = height
                metadata.pixelHeight = width
            } else {
                metadata.pixelWidth = width
                metadata.pixelHeight = height
            }
        }

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        if let model = tiff?[kCGImagePropertyTIFFModel] as? String, !model.isEmpty {
            metadata.cameraModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let lens = exif?[kCGImagePropertyExifLensModel] as? String, !lens.isEmpty {
            metadata.lensModel = lens.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let original = exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
           let date = Self.parseExifDate(original,
                                         offsetTime: exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String) {
            metadata.captureDate = date
            metadata.captureDateSource = .exifOriginal
        } else if let digitized = exif?[kCGImagePropertyExifDateTimeDigitized] as? String,
                  let date = Self.parseExifDate(digitized, offsetTime: nil) {
            metadata.captureDate = date
            metadata.captureDateSource = .exifOriginal
        }

        return metadata
    }

    // MARK: - 视频

    func videoMetadata(for url: URL) async -> MediaMetadata {
        var metadata = MediaMetadata.fallback(fileSize: Self.fileSize(at: url))

        // AVI / MXF / M2TS 先做容器头部探测（AVFoundation 覆盖有限）
        let probe = ContainerProbe.probe(url: url)
        if let probe {
            metadata.pixelWidth = probe.pixelWidth ?? 0
            metadata.pixelHeight = probe.pixelHeight ?? 0
            metadata.frameRate = probe.frameRate
            metadata.duration = probe.duration
        }

        let asset = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: false
        ])

        // 时长
        if metadata.duration == nil, let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite, seconds > 0 {
                metadata.duration = seconds
            }
        }

        // 视频轨：分辨率与帧率
        if let tracks = try? await asset.loadTracks(withMediaType: .video), let track = tracks.first {
            if metadata.pixelWidth == 0 || metadata.pixelHeight == 0 {
                if let naturalSize = try? await track.load(.naturalSize),
                   let transform = try? await track.load(.preferredTransform) {
                    let transformed = naturalSize.applying(transform)
                    metadata.pixelWidth = Int(abs(transformed.width).rounded())
                    metadata.pixelHeight = Int(abs(transformed.height).rounded())
                }
            }

            if metadata.frameRate == nil, let rate = try? await track.load(.nominalFrameRate), rate > 0 {
                metadata.frameRate = Double(rate)
            }
        }

        // 拍摄时间：容器 creationDate
        if let creationDate = try? await asset.load(.creationDate),
           let date = creationDate.dateValue {
            metadata.captureDate = date
            metadata.captureDateSource = .containerMetadata
        } else if let common = try? await asset.load(.commonMetadata) {
            if let item = common.first(where: { $0.commonKey == .commonKeyCreationDate }),
               let date = item.dateValue {
                metadata.captureDate = date
                metadata.captureDateSource = .containerMetadata
            }
        }

        return metadata
    }

    // MARK: - 文件系统回退

    func fileSystemDate(for url: URL) -> (date: Date, source: CaptureDateSource) {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        if let created = values?.creationDate {
            return (created, .fileCreation)
        }
        if let modified = values?.contentModificationDate {
            return (modified, .fileModification)
        }
        return (Date(timeIntervalSince1970: 0), .fileModification)
    }

    // MARK: - 工具

    static func fileSize(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize {
            return Int64(size)
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? NSNumber {
            return size.int64Value
        }
        return 0
    }

    private static func parseExifDate(_ raw: String, offsetTime: String?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"

        if let offsetTime, let offset = timeZone(fromOffset: offsetTime) {
            formatter.timeZone = offset
        } else {
            formatter.timeZone = TimeZone.current
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let date = formatter.date(from: trimmed) {
            return date
        }

        // 部分机型返回 "yyyy-MM-dd HH:mm:ss"
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let date = formatter.date(from: trimmed) {
            return date
        }

        // 仅有日期
        formatter.dateFormat = "yyyy:MM:dd"
        return formatter.date(from: trimmed)
    }

    /// "+08:00" / "+0800" → TimeZone
    private static func timeZone(fromOffset offset: String) -> TimeZone? {
        let cleaned = offset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 5 else { return nil }
        let sign: Int
        if cleaned.hasPrefix("+") {
            sign = 1
        } else if cleaned.hasPrefix("-") {
            sign = -1
        } else {
            return nil
        }

        var digits = String(cleaned.dropFirst())
        if digits.contains(":") {
            digits = digits.replacingOccurrences(of: ":", with: "")
        }
        guard digits.count >= 4,
              let hours = Int(digits.prefix(2)),
              let minutes = Int(digits.dropFirst(2).prefix(2)) else {
            return nil
        }
        return TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60))
    }
}

// MARK: - 容器头部探测

/// MXF / AVI / M2TS 头部轻量解析（不依赖第三方库）
private enum ContainerProbe {

    struct Result {
        var containerName: String
        var pixelWidth: Int?
        var pixelHeight: Int?
        var frameRate: Double?
        var duration: TimeInterval?
    }

    static func probe(url: URL) -> Result? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 64 * 1024), header.count >= 16 else {
            return nil
        }

        if header.count >= 12,
           header.starts(with: Array("RIFF".utf8)),
           header.subdata(in: 8..<12) == Data("AVI ".utf8) {
            return parseAVI(header: header)
        }

        // MXF：SMPTE 377M 分区包前缀 06 0E 2B 34
        if header.count >= 4,
           header[0] == 0x06, header[1] == 0x0E, header[2] == 0x2B, header[3] == 0x34 {
            return Result(containerName: "MXF", pixelWidth: nil, pixelHeight: nil, frameRate: nil, duration: nil)
        }

        // M2TS / MTS：192 字节对齐的 0x47 同步字节
        if header.count > 200,
           header[0] != 0x47, header[4] == 0x47, header[min(196, header.count - 1)] == 0x47 {
            return Result(containerName: "M2TS", pixelWidth: nil, pixelHeight: nil, frameRate: nil, duration: nil)
        }

        return nil
    }

    /// AVI：解析 'avih' 主头（帧率、宽高、总帧数）
    private static func parseAVI(header: Data) -> Result {
        var result = Result(containerName: "AVI", pixelWidth: nil, pixelHeight: nil, frameRate: nil, duration: nil)

        guard let avihRange = header.range(of: Data("avih".utf8)), avihRange.count == 4 else {
            return result
        }

        let start = avihRange.upperBound
        guard header.count >= start + 28 else { return result }

        func readUInt32(at offset: Int) -> UInt32 {
            let base = start + offset
            guard base + 4 <= header.count else { return 0 }
            // 逐字节拼装，避免非对齐内存读取
            var value: UInt32 = 0
            for index in 0..<4 {
                value |= UInt32(header[base + index]) << UInt32(8 * index)
            }
            return value
        }

        // avih 结构：dwMicroSecPerFrame(0) dwMaxBytesPerSec(4) dwPaddingGranularity(8) dwFlags(12)
        //            dwTotalFrames(16) dwInitialFrames(20) dwStreams(24) dwSuggestedBufferSize(28)
        //            dwWidth(32) dwHeight(36)
        let microSecondsPerFrame = readUInt32(at: 0)
        let totalFrames = readUInt32(at: 16)

        if header.count >= start + 40 {
            let width = readUInt32(at: 32)
            let height = readUInt32(at: 36)
            if width > 0 { result.pixelWidth = Int(width) }
            if height > 0 { result.pixelHeight = Int(height) }
        }

        if microSecondsPerFrame > 0 {
            let fps = 1_000_000.0 / Double(microSecondsPerFrame)
            if fps.isFinite, fps > 0, fps < 1000 {
                result.frameRate = fps
                if totalFrames > 0 {
                    result.duration = Double(totalFrames) / fps
                }
            }
        }

        return result
    }
}
