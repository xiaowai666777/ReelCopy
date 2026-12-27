//
//  StorageVolume.swift
//  ReelCopy（拓卡）
//
//  存储卷模型：挂载信息、容量、可移除判定、BSD 设备标识、扫描状态。
//

import Foundation

// MARK: - 扫描状态

enum VolumeScanState: Equatable, Hashable {
    case idle
    case scanning
    case ready
    case failed(String)

    var isScanning: Bool {
        if case .scanning = self { return true }
        return false
    }

    var displayName: String {
        switch self {
        case .idle: return "未扫描"
        case .scanning: return "扫描中"
        case .ready: return "已就绪"
        case .failed: return "扫描失败"
        }
    }
}

// MARK: - 存储卷

struct StorageVolume: Identifiable, Hashable {

    /// 稳定标识：优先 BSD 名（如 disk4s1），回退挂载路径
    let id: String

    var name: String
    var mountURL: URL
    var fileSystemType: String
    var fileSystemDescription: String
    var totalCapacity: Int64
    var availableCapacity: Int64
    var isRemovable: Bool
    var isEjectable: Bool
    var isInternal: Bool
    var isLocal: Bool
    var isSystemVolume: Bool
    var bsdName: String?
    var deviceModel: String?
    let volumeUUID: String?

    var scanState: VolumeScanState
    var lastScanDate: Date?

    /// 是否已经完成过一次扫描（用于区分「尚未扫描」与「已扫描但没有素材」两种空态）
    var isScanned: Bool {
        if case .ready = scanState { return true }
        return lastScanDate != nil
    }
    var assetCount: Int
    var assetBytes: Int64

    init(id: String,
         name: String,
         mountURL: URL,
         fileSystemType: String = "",
         fileSystemDescription: String = "",
         totalCapacity: Int64 = 0,
         availableCapacity: Int64 = 0,
         isRemovable: Bool = false,
         isEjectable: Bool = false,
         isInternal: Bool = true,
         isLocal: Bool = true,
         isSystemVolume: Bool = false,
         bsdName: String? = nil,
         deviceModel: String? = nil,
         scanState: VolumeScanState = .idle,
         lastScanDate: Date? = nil,
         assetCount: Int = 0,
         assetBytes: Int64 = 0) {
        self.id = id
        self.name = name
        self.mountURL = mountURL
        self.fileSystemType = fileSystemType
        self.fileSystemDescription = fileSystemDescription
        self.totalCapacity = totalCapacity
        self.availableCapacity = availableCapacity
        self.isRemovable = isRemovable
        self.isEjectable = isEjectable
        self.isInternal = isInternal
        self.isLocal = isLocal
        self.isSystemVolume = isSystemVolume
        self.bsdName = bsdName
        self.deviceModel = deviceModel
        self.volumeUUID = try? mountURL.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        self.scanState = scanState
        self.lastScanDate = lastScanDate
        self.assetCount = assetCount
        self.assetBytes = assetBytes
    }

    // MARK: - 派生属性

    var usedCapacity: Int64 {
        max(0, totalCapacity - availableCapacity)
    }

    /// 已用比例 0...1
    var usedFraction: Double {
        guard totalCapacity > 0 else { return 0 }
        return min(1, max(0, Double(usedCapacity) / Double(totalCapacity)))
    }

    /// 是否允许作为拷卡源 / 格式化目标（系统卷与根卷一律拦截）
    var isCopyEligible: Bool {
        !isSystemVolume
    }

    /// 是否是被支持的「存储卡 / 读卡器」卷。
    /// 判定只看介质是否可移除 / 可弹出：内置磁盘（Macintosh HD、Recovery 等）
    /// 的介质既不可移除也不可弹出，因此一律不满足——既不展示也不允许扫描遍历。
    /// 注意：机身内置读卡器插槽会把自己的卡报成 internal，但介质本身 removable，
    /// 这种卷仍应视为存储卡，所以这里不能用 isInternal 一刀切。
    var isCardLike: Bool {
        !isSystemVolume && (isRemovable || isEjectable)
    }

    /// 允许格式化的卷：可移除且非系统盘
    var isFormattable: Bool {
        isCopyEligible && (isRemovable || isEjectable) && !isInternal
    }

    /// 允许弹出
    var isEjectSupported: Bool {
        isEjectable || isRemovable
    }

    var totalCapacityText: String {
        ByteCountFormatter.string(fromByteCount: totalCapacity, countStyle: .file)
    }

    var availableCapacityText: String {
        ByteCountFormatter.string(fromByteCount: availableCapacity, countStyle: .file)
    }

    var usedCapacityText: String {
        ByteCountFormatter.string(fromByteCount: usedCapacity, countStyle: .file)
    }

    var capacitySummary: String {
        "可用 \(availableCapacityText) / 共 \(totalCapacityText)"
    }

    var formattedFileSystem: String {
        if !fileSystemDescription.isEmpty { return fileSystemDescription }
        return fileSystemType.isEmpty ? "未知格式" : fileSystemType
    }

    var mediaBadge: String {
        if isRemovable { return "可移除" }
        if isInternal { return "内置" }
        return "外置"
    }

    /// 扫描完成后的概要："1,284 个素材 · 96.3 GB"
    var scanSummary: String? {
        if assetCount > 0 {
            let sizeText = ByteCountFormatter.string(fromByteCount: assetBytes, countStyle: .file)
            return "\(assetCount) 个素材 · \(sizeText)"
        }
        // 已扫描但素材被清空（如整场删除）时仍给出明确计数，避免回落到「已就绪」看不出结果
        return isScanned ? "0 个素材" : nil
    }
}
