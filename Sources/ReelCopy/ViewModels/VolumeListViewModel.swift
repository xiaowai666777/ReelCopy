//
//  VolumeListViewModel.swift
//  ReelCopy（拓卡）
//
//  存储卡列表 / 扫描 / 弹出 / 格式化的视图模型。
//

import AppKit
import Combine
import Foundation

@MainActor
final class VolumeListViewModel: ObservableObject {

    private let env: AppEnvironment
    private var scanTask: Task<Void, Never>?

    @Published private(set) var scanningVolumeID: String?
    @Published private(set) var scanPhaseText: String = ""
    @Published private(set) var scanDetailText: String = ""
    @Published private(set) var scanFraction: Double = 0
    @Published private(set) var isCancellingScan = false
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    /// 正在弹出的卷 ID：非 nil 时该卡按钮进入「正在弹出…」只读态，避免重复点击
    @Published private(set) var ejectingVolumeID: String?
    /// 弹出过程中的细粒度进度（如「正在等待系统释放占用…（第 2 次重试）」）
    @Published private(set) var ejectProgressText: String?
    /// 弹出失败终态：界面用它渲染「红色错误 + 重试弹出 + 可操作引导」，而不是绿色成功样式
    @Published private(set) var ejectFailure: EjectFailure?

    /// 一次弹出失败的完整描述（带上卷 ID，便于原位重试）
    struct EjectFailure: Identifiable, Sendable {
        let id = UUID()
        let volumeID: String
        let volumeName: String
        let reason: String
    }
    /// 弹出流程超时上限（秒）：超时必须给出明确失败原因，不能让界面看起来卡住
    private let ejectTimeout: TimeInterval = 20
    /// 「正在弹出…」状态的最短可见时长（秒），避免极快的弹出导致状态一闪而过
    private let minimumEjectFeedback: TimeInterval = 0.7
    private var ejectStartedAt: Date?
    private var ejectTask: Task<Void, Never>?

    /// 扫描成功后回调（由 WorkspaceViewModel 装配，写入场次与素材）
    var onScanFinished: ((ScanResult, StorageVolume) -> Void)?
    /// 弹出成功回调（由 WorkspaceViewModel 装配，与卷消失共用同一套清理）
    var onEjectSucceeded: ((StorageVolume) -> Void)?
    /// 发起弹出前的自清理回调（由 WorkspaceViewModel 装配：清缩略图缓存与扫描句柄，减少自身占用）
    var onWillEject: ((StorageVolume) -> Void)?

    init(env: AppEnvironment) {
        self.env = env
    }

    // MARK: - 派生

    var volumes: [StorageVolume] { env.volumes }

    // MARK: - 侧栏分组（仅存储卡）

    /// 「存储卡」分组：仅可移除或外置介质。
    /// 内置磁盘在 DeviceMonitorService 层就被排除，不会进入 volumes，
    /// 因此这里只需保留外接存储卡 / 读卡器卷。
    var cardVolumes: [StorageVolume] {
        volumes.filter { $0.isCardLike }
    }

    /// 用于侧栏标题的存储卡数量
    var cardVolumeCount: Int { cardVolumes.count }

    var selectedVolume: StorageVolume? { env.selectedVolume }

    var isScanning: Bool { scanningVolumeID != nil }

    func isScanning(volume: StorageVolume) -> Bool { scanningVolumeID == volume.id }

    var emptyHint: String {
        if cardVolumes.isEmpty {
            return "未检测到外接存储卡 / 读卡器"
        }
        return "请在左侧选择一张存储卡"
    }

    // MARK: - 选择

    func select(volumeID: String) {
        guard env.selectedVolumeID != volumeID else { return }
        env.selectedVolumeID = volumeID
        env.updateSettings { $0.lastSelectedVolumeID = volumeID }
    }

    // MARK: - 扫描

    func scanSelectedVolume() {
        guard let volume = selectedVolume else {
            errorMessage = emptyHint
            return
        }
        scan(volume: volume)
    }

    func scan(volume: StorageVolume) {
        guard scanTask == nil else { return }
        // 双保险：即便有人绕过界面直接调用，也不允许对内置磁盘做遍历扫描
        guard volume.isCardLike else {
            errorMessage = "「\(volume.name)」不是外接存储卡 / 读卡器，已跳过扫描"
            return
        }

        scanningVolumeID = volume.id
        scanFraction = 0
        scanPhaseText = "正在枚举文件…"
        scanDetailText = "准备读取「\(volume.name)」"
        isCancellingScan = false
        errorMessage = nil
        infoMessage = nil
        env.deviceMonitor.updateScanState(volumeID: volume.id, state: .scanning)

        let options = ScanOptions(recursive: true,
                                  includeHidden: env.settings.showHiddenFiles,
                                  skipSystemDirectories: true,
                                  minimumFileSize: 0,
                                  metadataConcurrency: 4)

        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.env.scanner.scan(volume: volume, options: options) { progress in
                    Task { @MainActor [weak self] in
                        self?.apply(progress: progress)
                    }
                }
                self.finishScan(result: result, volume: volume)
            } catch {
                self.handleScanFailure(error, volume: volume)
            }
            self.scanTask = nil
            self.scanningVolumeID = nil
            self.isCancellingScan = false
        }
    }

    func cancelScan() {
        guard let task = scanTask else { return }
        isCancellingScan = true
        scanPhaseText = "正在停止扫描…"
        task.cancel()
    }

    /// 弹出前停掉该卡的扫描：扫描句柄同样会占用卷，导致 unmountAndEjectDevice 报 -47
    func cancelScanForEject(volume: StorageVolume) {
        guard scanningVolumeID == volume.id, let task = scanTask else { return }
        isCancellingScan = true
        task.cancel()
        env.logService.append("弹出前已停止「\(volume.name)」的扫描任务", level: .info)
    }

    private func apply(progress: ScanProgress) {
        scanPhaseText = progress.phase.displayName
        scanDetailText = progress.currentFileName.isEmpty
            ? "已发现 \(progress.discoveredFiles) 个素材"
            : progress.currentFileName
        switch progress.phase {
        case .enumerating:
            scanFraction = 0
        case .readingMetadata:
            let total = max(progress.discoveredFiles, 1)
            scanFraction = min(1, Double(progress.processedFiles) / Double(total))
        case .finished:
            scanFraction = 1
        }
    }

    private func finishScan(result: ScanResult, volume: StorageVolume) {
        env.deviceMonitor.updateScanState(volumeID: volume.id,
                                          state: .ready,
                                          assetCount: result.assets.count,
                                          assetBytes: result.totalBytes)
        scanFraction = 1
        scanPhaseText = "扫描完成"
        scanDetailText = result.summaryText
        env.selectedVolumeID = volume.id
        env.updateSettings { $0.lastSelectedVolumeID = volume.id }
        onScanFinished?(result, volume)
    }

    private func handleScanFailure(_ error: Error, volume: StorageVolume) {
        var wasCancelled = error is CancellationError
        if let scanError = error as? ScanError, case .cancelled = scanError {
            wasCancelled = true
        }
        if wasCancelled {
            env.deviceMonitor.updateScanState(volumeID: volume.id, state: .idle)
            scanPhaseText = ""
            scanDetailText = ""
            scanFraction = 0
            infoMessage = "已取消扫描"
            return
        }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        env.deviceMonitor.updateScanState(volumeID: volume.id, state: .failed(message))
        errorMessage = "扫描失败：\(message)"
        scanFraction = 0
    }

    // MARK: - 弹出

    func isEjecting(volume: StorageVolume) -> Bool { ejectingVolumeID == volume.id }

    /// 是否有任意卡正在弹出（用于禁用批量操作，避免命令互相抢占卷）
    var isEjectingAnyVolume: Bool { ejectingVolumeID != nil }

    /// 判断某卷此刻能否点「弹出」：支持弹出且没有别的卡正在弹出流程中
    func canEject(volume: StorageVolume) -> Bool {
        volume.isEjectSupported && (ejectingVolumeID == nil || ejectingVolumeID == volume.id)
    }

    func eject(volume: StorageVolume) {
        guard !env.taskQueue.uses(volume) else { errorMessage = "任务仍在使用此卷，请先结束相关任务"; return }
        guard volume.isEjectSupported else {
            errorMessage = "「\(volume.name)」不支持安全弹出"
            return
        }
        // 防重复点：同一张卡（或另一张卡）正在弹出时不再发起第二次卸载请求
        if let ejectingVolumeID {
            if ejectingVolumeID == volume.id {
                infoMessage = "「\(volume.name)」正在弹出，请稍候…"
            } else {
                errorMessage = "已有存储卡正在弹出，请等待完成后再操作"
            }
            return
        }

        ejectingVolumeID = volume.id
        ejectStartedAt = Date()
        errorMessage = nil
        ejectFailure = nil
        ejectProgressText = nil
        // 点击瞬间就给出可见反馈，界面不再静默
        infoMessage = "正在弹出「\(volume.name)」…请稍候，不要拔卡"
        env.logService.append("开始弹出「\(volume.name)」", level: .info)

        // 先释放自身对该卡的占用：缩略图缓存 / 加载中的缩略图任务 / 扫描句柄 / 预览浮层。
        // 否则自己的句柄就会让 unmountAndEjectDevice 报 fBsyErr(-47)。
        onWillEject?(volume)

        ejectTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.performEject(volume: volume)
            self.finishEject(volume: volume, outcome: outcome)
        }
    }

    /// 失败后是否可原位重试（同一张卡仍在挂载中、且当前没有弹出/扫描在进行）
    var canRetryEject: Bool {
        ejectFailure != nil && ejectingVolumeID == nil && scanningVolumeID == nil
    }

    /// 失败提示的可操作引导文案
    var ejectRetryGuidance: String {
        "可稍等数秒后点「重试弹出」；若仍失败，请先关闭访达预览、Quick Look，以及正在读取该卡的软件再试。"
    }

    /// 重试弹出：复用同一 performEject 流程（不是另开一条路径）
    func retryEject() {
        guard let failure = ejectFailure else { return }
        guard let volume = volumes.first(where: { $0.id == failure.volumeID }) else {
            ejectFailure = nil
            errorMessage = "「\(failure.volumeName)」已不在挂载状态，无需再次弹出"
            return
        }
        env.logService.append("重试弹出「\(volume.name)」", level: .info)
        ejectFailure = nil
        eject(volume: volume)
    }

    func dismissEjectFailure() {
        ejectFailure = nil
    }

    /// 弹出流程的终态（Sendable，避免把 Error 跨任务边界传递）
    private enum EjectOutcome: Sendable {
        case done
        case failed(String)
        case timedOut
    }

    /// 执行弹出，并把「超时」也映射成明确的失败原因（而不是永久等待）
    private func performEject(volume: StorageVolume) async -> EjectOutcome {
        let timeout = ejectTimeout
        let service = env.ejectService
        let volumeName = volume.name
        // 重试进度：把「第 N 次重试」实时回报到界面，避免用户在等待期间以为程序卡死
        let reporter: EjectService.ProgressHandler = { message in
            Task { @MainActor [weak self] in
                guard let self, self.ejectingVolumeID == volume.id else { return }
                // 只更新进行态文案（侧栏行内显示），不改 infoMessage：
                // 那条横幅是绿色成功语义，不该用来承载「重试等待」过程
                self.ejectProgressText = message
                self.env.logService.append("\(volume.name)：\(message)", level: .info)
            }
        }
        return await withTaskGroup(of: EjectOutcome?.self) { group in
            group.addTask {
                do {
                    try await service.eject(volume: volume, progress: reporter)
                    return .done
                } catch {
                    // 卷已不在挂载状态（例如期间被拔出）：按成功处理，交给卷消失清理
                    if let ejectError = error as? EjectError, case .volumeMissing = ejectError {
                        return .done
                    }
                    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    return .failed(detail)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            while let next = await group.next() {
                // 超时分支先到：给出一条可读原因，流程立即收尾
                guard let outcome = next else {
                    group.cancelAll()
                    return .failed("弹出「\(volumeName)」超过 \(Int(timeout)) 秒无响应，可能有程序正在占用该卡，请关闭占用程序后重试")
                }
                group.cancelAll()
                return outcome
            }
            return .failed("弹出「\(volumeName)」未返回结果，请重试")
        }
    }

    private func finishEject(volume: StorageVolume, outcome: EjectOutcome) {
        ejectTask = nil
        let elapsed = ejectStartedAt.map { Date().timeIntervalSince($0) } ?? minimumEjectFeedback
        ejectStartedAt = nil
        // 「正在弹出…」至少可见一小段时间：既避免状态一闪而过，也让用户确认点击已被接收
        let remaining = max(0, minimumEjectFeedback - elapsed)
        guard remaining > 0 else {
            applyEjectOutcome(volume: volume, outcome: outcome)
            return
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            self?.applyEjectOutcome(volume: volume, outcome: outcome)
        }
    }

    private func applyEjectOutcome(volume: StorageVolume, outcome: EjectOutcome) {
        ejectingVolumeID = nil
        ejectProgressText = nil

        switch outcome {
        case .done:
            ejectFailure = nil
            announceEjectSuccess(volume: volume)
        case .timedOut:
            let detail = "弹出超时：「\(volume.name)」仍在使用中，请关闭相关程序后重试"
            // 失败不再复用绿色成功横幅：统一走 ejectFailure（红色 + 重试按钮 + 引导）
            errorMessage = nil
            infoMessage = nil
            ejectFailure = EjectFailure(volumeID: volume.id, volumeName: volume.name, reason: detail)
            env.logService.append("弹出超时：\(volume.name)", level: .error)
        case .failed(let detail):
            // detail 已是可直接阅读的完整句子（含卷名与原因），不再叠加前缀避免重复
            let message = detail.hasPrefix("「") || detail.hasPrefix("弹出") ? detail : "弹出失败：\(detail)"
            errorMessage = nil
            infoMessage = nil
            ejectFailure = EjectFailure(volumeID: volume.id, volumeName: volume.name, reason: message)
            env.logService.append("弹出失败：\(detail)", level: .error)
        }
    }

    private func announceEjectSuccess(volume: StorageVolume) {
        let text = "已安全弹出「\(volume.name)」，现在可以拔卡"
        infoMessage = text
        env.logService.append(text, level: .success)
        onEjectSucceeded?(volume)
    }

    /// 卷已消失（弹出成功 / 物理拔出）：清掉该卷残留的扫描态与提示，避免错误横幅
    func handleVolumeRemoved(volumeID: String) {
        if scanningVolumeID == volumeID {
            scanTask?.cancel()
            scanTask = nil
            scanningVolumeID = nil
            scanPhaseText = ""
            scanDetailText = ""
            scanFraction = 0
            isCancellingScan = false
        }
        if ejectingVolumeID == volumeID { ejectingVolumeID = nil }
        if ejectFailure?.volumeID == volumeID { ejectFailure = nil }
        ejectProgressText = nil
        errorMessage = nil
    }

    // MARK: - 格式化

    func risks(for volume: StorageVolume) -> [FormatRisk] {
        env.formatService.risks(for: volume)
    }

    func canFormat(volume: StorageVolume) -> Bool {
        env.formatService.canFormat(volume: volume)
    }

    func validateConfirmation(_ input: String) -> Bool {
        env.formatService.validateConfirmation(input)
    }

    /// 返回 nil 表示成功，否则返回错误提示
    func format(volume: StorageVolume,
                fileSystem: TargetFileSystem,
                confirmation: String,
                volumeName: String?) async -> String? {
        guard !env.taskQueue.isBusy, !env.taskQueue.uses(volume) else { return "仍有任务使用存储设备，已拒绝格式化" }
        do {
            let outcome = try await env.formatService.format(volume: volume,
                                                             fileSystem: fileSystem,
                                                             confirmation: confirmation,
                                                             volumeName: volumeName)
            env.logService.append(outcome.summaryText, level: .success)
            infoMessage = outcome.summaryText
            return nil
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            env.logService.append("格式化失败：\(message)", level: .error)
            return message
        }
    }
}
