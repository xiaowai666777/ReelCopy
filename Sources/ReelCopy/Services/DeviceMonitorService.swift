//
//  DeviceMonitorService.swift
//  ReelCopy（拓卡）
//
//  存储卡自动检测：NSWorkspace 卷挂载/卸载通知 + 启动枚举 + DiskArbitration 可移除介质判定。
//  多卡并存：每卷独立 StorageVolume，卸载时移除，扫描状态在刷新时保留。
//

import AppKit
import Combine
import DiskArbitration
import Foundation

@MainActor
final class DeviceMonitorService: ObservableObject {

    // MARK: - 输出

    @Published private(set) var volumes: [StorageVolume] = []
    @Published private(set) var lastEventDescription: String?

    // MARK: - 内部状态

    private var observers: [NSObjectProtocol] = []
    private var isMonitoring = false
    private var diskSession: DASession?

    private static let resourceKeys: [URLResourceKey] = [
        .volumeNameKey,
        .volumeLocalizedNameKey,
        .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey,
        .volumeIsRemovableKey,
        .volumeIsEjectableKey,
        .volumeIsInternalKey,
        .volumeIsLocalKey,
        .volumeIsRootFileSystemKey,
        .volumeURLForRemountingKey
    ]

    /// 扫描时忽略的系统级隐藏卷
    private static let ignoredVolumeNames: Set<String> = [
        "com.apple.TimeMachine.localsnapshots",
        "Recovery",
        "VM"
    ]

    init() {
        diskSession = DASessionCreate(kCFAllocatorDefault)
    }

    deinit {
        // NotificationCenter 的 observer 在 stop() 中移除；deinit 里无法安全访问非 Sendable 状态
    }

    // MARK: - 生命周期

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        registerNotifications()
        refresh()
    }

    func stop() {
        guard isMonitoring else { return }
        isMonitoring = false
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
    }

    // MARK: - 通知注册

    private func registerNotifications() {
        let center = NSWorkspace.shared.notificationCenter

        observers.append(
            center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
                let path = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastEventDescription = "已挂载：\(path ?? "未知卷")"
                    self.refresh()
                }
            }
        )

        observers.append(
            center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
                let path = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastEventDescription = "已卸载：\(path ?? "未知卷")"
                    self.refresh()
                }
            }
        )

        observers.append(
            center.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] note in
                let path = (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.lastEventDescription = "即将卸载：\(path ?? "未知卷")"
                }
            }
        )
    }

    // MARK: - 枚举与刷新

    /// 重新枚举当前已挂载卷
    func refresh() {
        let mountedURLs = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Self.resourceKeys,
            options: [.skipHiddenVolumes]
        ) ?? []

        var scanned: [StorageVolume] = []
        for url in mountedURLs {
            guard let volume = makeVolume(from: url) else { continue }
            guard !Self.ignoredVolumeNames.contains(volume.name) else { continue }
            scanned.append(volume)
        }

        let merged = merge(existing: volumes, scanned: scanned)
        volumes = merged.sorted { lhs, rhs in
            if lhs.isRemovable != rhs.isRemovable { return lhs.isRemovable }
            if lhs.isSystemVolume != rhs.isSystemVolume { return !lhs.isSystemVolume }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 保留既有卷的扫描状态（避免刷新时丢失已扫描素材统计）
    private func merge(existing: [StorageVolume], scanned: [StorageVolume]) -> [StorageVolume] {
        guard !existing.isEmpty else { return scanned }
        var merged: [StorageVolume] = []
        for var volume in scanned {
            if let old = existing.first(where: { $0.id == volume.id && $0.mountURL.path == volume.mountURL.path && $0.volumeUUID == volume.volumeUUID }) {
                volume.scanState = old.scanState
                volume.lastScanDate = old.lastScanDate
                volume.assetCount = old.assetCount
                volume.assetBytes = old.assetBytes
            }
            merged.append(volume)
        }
        return merged
    }

    // MARK: - 卷信息构建

    private func makeVolume(from url: URL) -> StorageVolume? {
        guard let values = try? url.resourceValues(forKeys: Set(Self.resourceKeys)) else { return nil }

        let isRoot = values.volumeIsRootFileSystem ?? (url.path == "/")
        let name = values.volumeName ?? values.volumeLocalizedName ?? url.lastPathComponent

        let diskInfo = DiskInfo.read(at: url.path, session: diskSession)
        let bsdName = diskInfo.bsdName
        let identifier = bsdName ?? url.standardizedFileURL.path
        let fileSystem = fileSystemType(at: url)

        let isRemovable = diskInfo.isRemovable ?? values.volumeIsRemovable ?? false
        let isEjectable = diskInfo.isEjectable ?? values.volumeIsEjectable ?? isRemovable
        let isInternal = diskInfo.isInternal ?? values.volumeIsInternal ?? true

        // 内置磁盘一律不作为候选卷：本应用只服务可插拔存储卡 / 读卡器，
        // 把内置盘挡在卷列表之外后，侧栏不会出现 Macintosh HD 之类的条目，
        // 卷列表中也就没有任何入口能触发对内置盘的遍历扫描。
        // 根文件系统（Macintosh HD）与其余内置卷一律不作为候选卷：
        // 本应用只服务可插拔存储卡 / 读卡器，把内置盘挡在卷列表之外后，
        // 侧栏不会出现 Macintosh HD 之类的条目，也就没有任何入口能触发对内置盘的遍历扫描。
        guard !isRoot else { return nil }
        // 介质必须可移除或可弹出才算存储卡；内置磁盘两种都不满足，直接排除
        guard isRemovable || isEjectable else { return nil }
        // 内置、不可移除的卷（含各 APFS 系统辅助卷）再排除一次
        guard !(isInternal && !isRemovable && !isEjectable) else { return nil }

        return StorageVolume(
            id: identifier,
            name: name,
            mountURL: url,
            fileSystemType: fileSystem,
            fileSystemDescription: fileSystemDescription(for: fileSystem),
            totalCapacity: Int64(values.volumeTotalCapacity ?? 0),
            availableCapacity: Int64(values.volumeAvailableCapacity ?? 0),
            isRemovable: isRemovable && !isRoot,
            isEjectable: isEjectable && !isRoot,
            isInternal: isInternal,
            isLocal: values.volumeIsLocal ?? true,
            isSystemVolume: isRoot,
            bsdName: bsdName,
            deviceModel: diskInfo.deviceModel
        )
    }

    // MARK: - 查询

    func volume(withID id: String) -> StorageVolume? {
        volumes.first { $0.id == id }
    }

    func volume(at url: URL) -> StorageVolume? {
        let path = url.standardizedFileURL.path
        return volumes.first { volume in
            let mountPath = volume.mountURL.standardizedFileURL.path
            return path == mountPath || path.hasPrefix(mountPath.hasSuffix("/") ? mountPath : mountPath + "/")
        }
    }

    /// 状态更新（扫描完成后回写统计）
    func updateScanState(volumeID: String,
                         state: VolumeScanState,
                         assetCount: Int? = nil,
                         assetBytes: Int64? = nil) {
        guard let index = volumes.firstIndex(where: { $0.id == volumeID }) else { return }
        volumes[index].scanState = state
        if let assetCount { volumes[index].assetCount = assetCount }
        if let assetBytes { volumes[index].assetBytes = assetBytes }
        if case .ready = state { volumes[index].lastScanDate = Date() }
    }
}

// MARK: - 文件系统辅助

/// 读取卷的文件系统类型（如 exfat、apfs、hfs）
private func fileSystemType(at url: URL) -> String {
    var info = statfs()
    let status = url.path.withCString { path -> Int32 in
        statfs(path, &info)
    }
    guard status == 0 else { return "" }
    return withUnsafeBytes(of: &info.f_fstypename) { raw -> String in
        guard let base = raw.baseAddress else { return "" }
        return String(cString: base.assumingMemoryBound(to: CChar.self))
    }
}

/// 文件系统类型 → 展示名
private func fileSystemDescription(for rawType: String) -> String {
    switch rawType.lowercased() {
    case "apfs": return "APFS"
    case "hfs": return "Mac OS 扩展"
    case "exfat": return "exFAT"
    case "msdos": return "MS-DOS (FAT)"
    case "ntfs": return "NTFS"
    case "ufs": return "UFS"
    case "": return "未知格式"
    default: return rawType.uppercased()
    }
}

/// 通过 DiskArbitration 读取 BSD 名称、可移除/内置属性、设备型号
private struct DiskInfo {

    var bsdName: String?
    var isRemovable: Bool?
    var isEjectable: Bool?
    var isInternal: Bool?
    var deviceModel: String?

    static func read(at mountPath: String, session: DASession?) -> DiskInfo {
        var info = DiskInfo()

        guard let session,
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault,
                                                    session,
                                                    URL(fileURLWithPath: mountPath) as CFURL) else {
            return info
        }

        if let bsd = DADiskGetBSDName(disk) {
            info.bsdName = String(cString: bsd)
        }

        if let description = DADiskCopyDescription(disk) as? [String: Any] {
            if let removable = description[kDADiskDescriptionMediaRemovableKey as String] as? Bool {
                info.isRemovable = removable
            }
            if let ejectable = description[kDADiskDescriptionMediaEjectableKey as String] as? Bool {
                info.isEjectable = ejectable
            }
            if let internalDisk = description[kDADiskDescriptionDeviceInternalKey as String] as? Bool {
                info.isInternal = internalDisk
            }
            if let model = description[kDADiskDescriptionDeviceModelKey as String] as? String {
                info.deviceModel = model
            }
        }

        return info
    }
}
