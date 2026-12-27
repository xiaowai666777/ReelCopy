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
    case sidecar

    var id: String { rawValue }

    /// 界面显示名
    var displayName: String {
        switch self {
        case .image: return "图片"
        case .raw: return "RAW"
        case .video: return "视频"
        case .sidecar: return "附属"
        }
    }

    /// 格式子文件夹名
    var folderName: String {
        switch self {
        case .image: return "图片"
        case .raw: return "RAW"
        case .video: return "视频"
        case .sidecar: return "附属"
        }
    }

    var symbolName: String {
        switch self {
        case .image: return "photo"
        case .raw: return "camera.aperture"
        case .video: return "film"
        case .sidecar: return "doc.on.doc"
        }
    }

    /// 排序权重：图片 → RAW → 视频
    var sortIndex: Int {
        switch self {
        case .image: return 0
        case .raw: return 1
        case .video: return 2
        case .sidecar: return 3
        }
    }

    var preferredFileExtensions: [String] {
        switch self {
        case .image:
            return ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "webp", "bmp", "gif", "avif", "jxl", "hif"]
        case .raw:
            return ["arw", "cr3", "cr2", "dng", "nef", "raf", "orf", "rw2", "pef", "srw",
                    "sr2", "3fr", "erf", "kdc", "mrw", "nrw", "x3f", "rwl", "iiq", "mos", "dcr", "crw", "raw"]
        case .sidecar:
            return ["xmp", "srt", "thm", "aae", "dop", "wav", "bmn"]
        case .video:
            return ["mp4", "mov", "mxf", "avi", "mts", "m2ts", "m4v", "mpg", "mpeg", "mkv", "webm", "wmv", "braw", "r3d", "insv", "lrv", "m2t", "ts"]
        }
    }

    /// 是否优先走 ImageIO 解析
    var isImageIOPreferred: Bool {
        switch self {
        case .image, .raw: return true
        case .video, .sidecar: return false
        }
    }

    // MARK: - 扩展名索引

    static let imageExtensions: Set<String> = Set(MediaKind.image.preferredFileExtensions)
    static let rawExtensions: Set<String> = Set(MediaKind.raw.preferredFileExtensions)
    static let videoExtensions: Set<String> = Set(MediaKind.video.preferredFileExtensions)

    static let sidecarExtensions = Set(MediaKind.sidecar.preferredFileExtensions)
    static let allSupportedExtensions: Set<String> =
        imageExtensions.union(rawExtensions).union(videoExtensions).union(sidecarExtensions)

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
        if sidecarExtensions.contains(ext) { return .sidecar }
        return nil
    }

    static func kind(for url: URL) -> MediaKind? {
        kind(forExtension: url.pathExtension)
    }

    static func isSupported(url: URL) -> Bool {
        kind(for: url) != nil
    }
}
