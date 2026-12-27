//
//  ShootingSession.swift
//  ReelCopy（拓卡）
//
//  场次模型：同一拍摄日内的素材集合，可选中、改名、排序。
//

import Foundation

struct ShootingSession: Identifiable, Hashable {

    let id: UUID

    /// 所属拍摄日（当天 00:00，本地时区）
    var date: Date

    /// 场次名（默认按顺序生成，如「场次 1」）
    var name: String

    var assets: [MediaAsset]

    var isSelected: Bool

    /// 用户手动排序序号
    var orderIndex: Int

    /// 是否已被用户改名（改名后不再自动生成名称）
    var isUserRenamed: Bool

    /// 所属卷标识（用于多卡并存时区分）
    var volumeID: String?

    init(id: UUID = UUID(),
         date: Date,
         name: String,
         assets: [MediaAsset] = [],
         isSelected: Bool = false,
         orderIndex: Int = 0,
         isUserRenamed: Bool = false,
         volumeID: String? = nil) {
        self.id = id
        self.date = date
        self.name = name
        self.assets = assets
        self.isSelected = isSelected
        self.orderIndex = orderIndex
        self.isUserRenamed = isUserRenamed
        self.volumeID = volumeID
    }

    // MARK: - 时间范围

    var startTime: Date? {
        assets.map(\.captureDate).min()
    }

    var endTime: Date? {
        assets.map(\.captureDate).max()
    }

    var duration: TimeInterval {
        guard let startTime, let endTime else { return 0 }
        return max(0, endTime.timeIntervalSince(startTime))
    }

    // MARK: - 统计

    var assetCount: Int { assets.count }

    var totalBytes: Int64 { assets.totalBytes }

    var formattedTotalBytes: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var kindCounts: [MediaKind: Int] { assets.kindCounts }

    var selectedAssets: [MediaAsset] { assets.filter { $0.isSelected } }

    var selectedCount: Int { selectedAssets.count }

    var selectedBytes: Int64 { assets.selectedBytes }

    /// 三态：全部选中 / 部分选中 / 未选中
    var selectionState: SelectionState {
        if assets.isEmpty { return .none }
        let selected = selectedCount
        if selected == 0 { return .none }
        if selected == assets.count { return .all }
        return .partial
    }

    enum SelectionState: String, Hashable {
        case none
        case partial
        case all
    }

    // MARK: - 展示文本

    var formattedDate: String {
        Self.dayFormatter.string(from: date)
    }

    var timeRangeText: String {
        guard let startTime, let endTime else { return "—" }
        return "\(Self.timeFormatter.string(from: startTime)) – \(Self.timeFormatter.string(from: endTime))"
    }

    var durationText: String {
        let seconds = Int(duration.rounded())
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
        return "\(minutes) 分钟"
    }

    /// "128 个素材 · 图片 96 / RAW 24 / 视频 8 · 12.4 GB"
    var summaryText: String {
        var parts: [String] = ["\(assetCount) 个素材"]
        let counts = kindCounts
        var kindParts: [String] = []
        for kind in MediaKind.allCases {
            if let count = counts[kind], count > 0 {
                kindParts.append("\(kind.displayName) \(count)")
            }
        }
        if !kindParts.isEmpty {
            parts.append(kindParts.joined(separator: " / "))
        }
        parts.append(formattedTotalBytes)
        return parts.joined(separator: " · ")
    }

    // MARK: - 格式化器

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
