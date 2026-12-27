//
//  MediaKind.swift
//  ReelCopy（拓卡）
//
//  素材大类：图片 / RAW / 视频。集中维护扩展名映射，供扫描、筛选、格式子文件夹使用。
//

import Foundation

enum MediaKind: String, Codable, CaseIterable, Identifiable, Hashable {
    case image
    case raw
    case video

    var id: String { rawValue }

    /// 界面显示名
    var displayName: String {
        switch self {
        case .image: return "图片"
        case .raw: return "RAW"
        case .video: return "视频"
        }
    }

    /// 格式子文件夹名
    var folderName: String {
        switch self {
        case .image: return "图片"
        case .raw: return "RAW"
        case .video: return "视频"
        }
    }

    var symbolName: String {
        switch self {
        case .image: return "photo"
        case .raw: return "camera.aperture"
        case .video: return "film"
        }
    }

    /// 排序权重：图片 → RAW → 视频
    var sortIndex: Int {
        switch self {
        case .image: return 0
        case .raw: return 1
        case .video: return 2
        }
    }

    var preferredFileExtensions: [String] {
        switch self {
        case .image:
            return ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "webp", "bmp", "gif"]
        case .raw:
            return ["arw", "cr3", "cr2", "dng", "nef", "raf", "orf", "rw2", "pef", "srw",
                    "sr2", "3fr", "erf", "kdc", "mrw", "nrw", "x3f", "rwl", "iiq", "mos", "dcr"]
        case .video:
            return ["mp4", "mov", "mxf", "avi", "mts", "m2ts", "m4v", "mpg", "mpeg", "mkv"]
        }
    }

    /// 是否优先走 ImageIO 解析
    var isImageIOPreferred: Bool {
        switch self {
        case .image, .raw: return true
        case .video: return false
        }
    }

    // MARK: - 扩展名索引

    static let imageExtensions: Set<String> = Set(MediaKind.image.preferredFileExtensions)
    static let rawExtensions: Set<String> = Set(MediaKind.raw.preferredFileExtensions)
    static let videoExtensions: Set<String> = Set(MediaKind.video.preferredFileExtensions)

    static let allSupportedExtensions: Set<String> =
        imageExtensions.union(rawExtensions).union(videoExtensions)

    /// 依据扩展名判定素材大类（大小写不敏感，可传入带点或不带点的扩展名）
    static func kind(forExtension fileExtension: String) -> MediaKind? {
        var ext = fileExtension.lowercased()
        if ext.hasPrefix(".") {
            ext.removeFirst()
        }
        guard !ext.isEmpty else { return nil }
        if videoExtensions.contains(ext) { return .video }
        if rawExtensions.contains(ext) { return .raw }
        if imageExtensions.contains(ext) { return .image }
        return nil
    }

    static func kind(for url: URL) -> MediaKind? {
        kind(forExtension: url.pathExtension)
    }

    static func isSupported(url: URL) -> Bool {
        kind(for: url) != nil
    }
}
