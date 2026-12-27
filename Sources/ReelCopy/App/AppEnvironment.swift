//
//  AppEnvironment.swift
//  ReelCopy（拓卡）
//
//  全局依赖容器 + 应用级状态。所有 Service 在此实例化，供 View / ViewModel 共享。
//

import Combine
import Foundation
import SwiftUI

// MARK: - 侧栏分区

enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case devices
    case tasks
    case history
    case presets

    var id: String { rawValue }

    var title: String {
        switch self {
        case .devices: return "设备"
        case .tasks: return "任务队列"
        case .history: return "历史记录"
        case .presets: return "预设"
        }
    }

    var symbolName: String {
        switch self {
        case .devices: return "sdcard"
        case .tasks: return "arrow.triangle.2.circlepath"
        case .history: return "clock.arrow.circlepath"
        case .presets: return "slider.horizontal.3"
        }
    }
}

// MARK: - 素材浏览布局

enum AssetLayout: String, CaseIterable, Identifiable, Hashable {
    case grid
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return "网格"
        case .list: return "列表"
        }
    }

    var symbolName: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

// MARK: - 应用环境

@MainActor
final class AppEnvironment: ObservableObject {

    static let shared = AppEnvironment()

    // 应用级状态
    @Published var settings: AppSettings
    @Published var selectedSection: SidebarSection = .devices
    @Published var selectedVolumeID: String?
    @Published var assetLayout: AssetLayout = .grid
    @Published var isShowingSettings: Bool = false
    @Published var bannerMessage: String?
    /// 提示弹窗里的「在访达中显示」目标：非空时弹窗多给一个定位按钮
    @Published var bannerRevealURL: URL?

    /// 设备列表镜像（便于视图统一 @EnvironmentObject 观察）
    @Published private(set) var volumes: [StorageVolume] = []

    // 服务
    let deviceMonitor: DeviceMonitorService
    let metadataService: MetadataService
    let scanner: VolumeScannerService
    let thumbnailService: ThumbnailService
    let hashService: HashService
    let sessionClassifier: SessionClassifier
    let namingEngine: NamingEngine
    let dedupService: DedupService
    let copyEngine: CopyEngine
    let taskQueue: TaskQueueService
    let ejectService: EjectService
    let formatService: FormatService
    let deletionService: SessionDeletionService
    let logService: LogService

    private var cancellables = Set<AnyCancellable>()
    private var didStart = false

    init(settings: AppSettings = AppSettings.load()) {
        let deviceMonitor = DeviceMonitorService()
        self.settings = settings
        self.deviceMonitor = deviceMonitor

        let metadataService = MetadataService()
        self.metadataService = metadataService
        self.scanner = VolumeScannerService(metadataService: metadataService)
        self.thumbnailService = ThumbnailService()
        self.hashService = HashService()
        self.sessionClassifier = SessionClassifier()
        self.namingEngine = NamingEngine()
        let dedupService = DedupService()
        let copyEngine = CopyEngine()
        let logService = LogService()
        self.dedupService = dedupService
        self.copyEngine = copyEngine
        self.logService = logService
        self.taskQueue = TaskQueueService(copyEngine: copyEngine,
                                          logService: logService,
                                          dedupService: dedupService)
        self.taskQueue.deduplicationEnabled = settings.enableHashDedup
        self.ejectService = EjectService()
        self.formatService = FormatService()
        self.deletionService = SessionDeletionService()

        self.selectedVolumeID = settings.lastSelectedVolumeID
        self.volumes = deviceMonitor.volumes

        bindDeviceMonitor()
    }

    deinit {
        cancellables.forEach { $0.cancel() }
    }

    // MARK: - 生命周期

    func start() {
        guard !didStart else { return }
        didStart = true
        deviceMonitor.start()
        syncSelectionWithVolumes(deviceMonitor.volumes)
    }

    func shutdown() {
        deviceMonitor.stop()
        thumbnailService.clearCache()
        settings.lastSelectedVolumeID = selectedVolumeID
        settings.save()
    }

    // MARK: - 设备绑定

    private func bindDeviceMonitor() {
        deviceMonitor.$volumes
            .sink { [weak self] newVolumes in
                guard let self else { return }
                Task { @MainActor in
                    self.volumes = newVolumes
                    self.syncSelectionWithVolumes(newVolumes)
                }
            }
            .store(in: &cancellables)
    }

    private func syncSelectionWithVolumes(_ newVolumes: [StorageVolume]) {
        // 自测：REELCOPY_SMOKE_VOLUME 可按卷名锁定扫描源，避免自动化跑在用户的真实存储卡上
        if let wanted = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_VOLUME"],
           !wanted.isEmpty,
           let locked = newVolumes.first(where: { $0.name == wanted }) {
            if selectedVolumeID != locked.id { selectedVolumeID = locked.id }
            return
        }
        if let current = selectedVolumeID,
           let currentVolume = newVolumes.first(where: { $0.id == current }) {
            // 已选卷仍然存在：若它是不可移动的本地盘、而当前插入了可移动存储卡，
            // 则自动切换到存储卡，避免用户误把系统盘当作拷贝源。
            let removable = newVolumes.first(where: { $0.isCopyEligible && ($0.isRemovable || $0.isEjectable) })
            if !(currentVolume.isRemovable || currentVolume.isEjectable), let removable {
                selectedVolumeID = removable.id
            }
            return
        }
        // 优先选中可移动存储卡，其次内建数据盘，最后才回退到任意卷；
        // 避免默认落到系统盘上造成误导。
        if let removable = newVolumes.first(where: { $0.isCopyEligible && ($0.isRemovable || $0.isEjectable) }) {
            selectedVolumeID = removable.id
        } else if let eligible = newVolumes.first(where: { $0.isCopyEligible }) {
            selectedVolumeID = eligible.id
        } else {
            selectedVolumeID = newVolumes.first?.id
        }
    }

    // MARK: - 派生数据

    var selectedVolume: StorageVolume? {
        guard let selectedVolumeID else { return nil }
        return volumes.first { $0.id == selectedVolumeID }
    }

    /// 可用于拷卡的卷（排除系统卷 / 根卷）
    var copyableVolumes: [StorageVolume] {
        volumes.filter { $0.isCopyEligible }
    }

    var removableVolumes: [StorageVolume] {
        volumes.filter { $0.isRemovable }
    }

    // MARK: - 设置

    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
        settings.save()
        taskQueue.deduplicationEnabled = copy.enableHashDedup
    }
}
