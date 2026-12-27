//
//  MediaAsset.swift
//  ReelCopy（拓卡）
//
//  单个素材实体：路径、类型、大小、拍摄时间、技术元数据、选择状态、缩略图状态。
//

import Foundation

// MARK: - 拍摄时间来源

enum CaptureDateSource: String, Codable, CaseIterable, Hashable {
    /// EXIF DateTimeOriginal（图片 / RAW）
    case exifOriginal
    /// 容器元数据（视频 creationDate 等）
    case containerMetadata
    /// 文件系统创建时间
    case fileCreation
    /// 文件系统修改时间
    case fileModification
    case companion

    var displayName: String {
        switch self {
        case .exifOriginal: return "EXIF 拍摄时间"
        case .containerMetadata: return "容器元数据"
        case .fileCreation: return "文件创建时间"
        case .fileModification: return "文件修改时间"
        case .companion: return "同名素材时间"
        }
    }

    /// 是否为高可信时间
    var isReliable: Bool {
        switch self {
        case .exifOriginal, .containerMetadata: return true
        case .fileCreation, .fileModification, .companion: return false
        }
    }
}

// MARK: - 缩略图状态

enum ThumbnailState: String, Codable, CaseIterable, Hashable {
    case notLoaded
    case loading
    case loaded
    case failed

    var isLoading: Bool { self == .loading }
}

// MARK: - 素材

struct MediaAsset: Identifiable, Hashable, Codable {

    /// 稳定标识：规范化绝对路径
    let id: String

    var url: URL
    var kind: MediaKind
    var fileSize: Int64
    var sourceModifiedAt: Date?
    var captureDate: Date
    var captureDateSource: CaptureDateSource
    var pixelWidth: Int
    var pixelHeight: Int
    var frameRate: Double?
    var duration: TimeInterval?
    var cameraModel: String?
    var lensModel: String?
    /// 来源文件夹：相对存储卡根目录的目录路径（如 DCIM/100MEDIA、PRIVATE/M4ROOT/CLIP）。
    /// 为空串表示素材直接位于存储卡根目录；未知（旧数据）为 nil。
    var sourceFolder: String?
    var isSelected: Bool
    var thumbnailState: ThumbnailState

    init(url: URL,
         kind: MediaKind,
         fileSize: Int64,
         captureDate: Date,
         sourceModifiedAt: Date? = nil,
         captureDateSource: CaptureDateSource = .fileModification,
         pixelWidth: Int = 0,
         pixelHeight: Int = 0,
         frameRate: Double? = nil,
         duration: TimeInterval? = nil,
         cameraModel: String? = nil,
         lensModel: String? = nil,
         sourceFolder: String? = nil,
         isSelected: Bool = false,
         thumbnailState: ThumbnailState = .notLoaded) {
        self.id = MediaAsset.makeID(for: url)
        self.url = url
        self.kind = kind
        self.fileSize = fileSize
        self.sourceModifiedAt = sourceModifiedAt
        self.captureDate = captureDate
        self.captureDateSource = captureDateSource
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frameRate = frameRate
        self.duration = duration
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.sourceFolder = sourceFolder
        self.isSelected = isSelected
        self.thumbnailState = thumbnailState
    }

    // MARK: - 来源文件夹

    /// 归一化后的来源文件夹路径（未知按根目录处理）
    var sourceFolderPath: String { sourceFolder ?? "" }

    /// 界面展示名：根目录下的素材显示为「（根目录）」
    var sourceFolderDisplayName: String {
        sourceFolderPath.isEmpty ? "（根目录）" : sourceFolderPath
    }

    static func makeID(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    // MARK: - 基础信息

    var fileName: String { url.lastPathComponent }

    var fileExtension: String { url.pathExtension.lowercased() }

    var displayName: String { fileName }

    // MARK: - 格式化文本

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var formattedCaptureDate: String {
        Self.dateTimeFormatter.string(from: captureDate)
    }

    var captureTimeText: String {
        Self.timeFormatter.string(from: captureDate)
    }

    var resolutionText: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "—" }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    /// 显示宽高比（宽 / 高）。像素尺寸已按 EXIF 方向校正，竖拍照片返回 < 1；
    /// 未知尺寸（部分 RAW / 容器探测失败）回退 4:3，保证卡片不会拉成细条。
    var displayAspectRatio: CGFloat {
        guard pixelWidth > 0, pixelHeight > 0 else { return 4.0 / 3.0 }
        return CGFloat(pixelWidth) / CGFloat(pixelHeight)
    }

    /// 是否竖构图（用于缩略图框按竖屏撑高、不裁切主体）
    var isPortrait: Bool { displayAspectRatio < 1 }

    var durationText: String? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        let totalSeconds = Int(duration.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var frameRateText: String? {
        guard let frameRate, frameRate > 0 else { return nil }
        return String(format: "%.2f fps", frameRate)
    }

    var cameraText: String? {
        guard let cameraModel, !cameraModel.isEmpty else { return nil }
        return cameraModel
    }

    /// 列表视图副标题："4000 × 3000 · 24.50 MB · 14:32:05"
    var detailSummary: String {
        var parts: [String] = []
        if kind == .video {
            if let durationText { parts.append(durationText) }
            parts.append(resolutionText)
            if let frameRateText { parts.append(frameRateText) }
        } else {
            parts.append(resolutionText)
        }
        parts.append(formattedFileSize)
        parts.append(captureTimeText)
        return parts.joined(separator: " · ")
    }

    // MARK: - 类型便捷判断

    var isVideo: Bool { kind == .video }
    var isImage: Bool { kind == .image }
    var isRaw: Bool { kind == .raw }

    // MARK: - 格式化器

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}

// MARK: - 集合便捷操作

extension Collection where Element == MediaAsset {

    var totalBytes: Int64 {
        reduce(into: Int64(0)) { $0 += $1.fileSize }
    }

    var selectedAssets: [MediaAsset] {
        filter { $0.isSelected }
    }

    var selectedBytes: Int64 {
        selectedAssets.totalBytes
    }

    func groupedByKind() -> [MediaKind: [MediaAsset]] {
        var result: [MediaKind: [MediaAsset]] = [:]
        for asset in self {
            result[asset.kind, default: []].append(asset)
        }
        return result
    }

    var kindCounts: [MediaKind: Int] {
        groupedByKind().mapValues { $0.count }
    }
}
