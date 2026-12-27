//
//  WorkspaceViewModel.swift
//  ReelCopy（拓卡）
//
//  工作区总装：串起设备扫描、场次分类、素材浏览、拷贝配置、任务队列、历史与设置。
//  子视图模型在此统一装配，视图层只与 Workspace 通信。
//

import AppKit
import Combine
import Foundation

/// 拷贝设置面板需要高亮提示的区块
enum CopySetupFocus {
    case none
    case destination
    case naming
    case format
}

@MainActor
final class WorkspaceViewModel: ObservableObject {

    let env: AppEnvironment

    let volumes: VolumeListViewModel
    let sessions: SessionViewModel
    let browser: BrowserViewModel
    let setup: CopySetupViewModel
    let queue: TaskQueueViewModel
    let history: HistoryViewModel
    let presets: PresetViewModel
    let settingsModel: SettingsViewModel

    // MARK: - 界面状态

    @Published var isShowingCopySetup = false
    /// 兼容旧的「先设置再拷贝」调用入口；新流程下设置即时生效，不再依赖该标志
    @Published var startCopyAfterSetup = false
    /// 打开拷贝设置面板时需要高亮的区块
    @Published var copySetupFocus: CopySetupFocus = .none
    @Published var isShowingNamingEditor = false
    @Published var namingEditor: NamingEditorViewModel?
    @Published var isShowingFormatAskSheet = false
    @Published var formatDecision: FormatSubfolderDecision?
    @Published var isShowingFormatSheet = false
    @Published var formatTargetVolume: StorageVolume?
    @Published var formatConfirmText = ""
    @Published var formatFileSystem: TargetFileSystem = .exFAT
    @Published var formatVolumeName = ""
    @Published var formatAcknowledgedBackup = false
    @Published var isFormatting = false
    @Published var formatErrorMessage: String?

    @Published var isShowingDeleteSessionSheet = false
    @Published var deletePreflight: SessionDeletePreflight?
    @Published var deleteConfirmText = ""
    @Published var isDeletingSession = false
    @Published var deleteProgressCompleted = 0
    @Published var deleteProgressTotal = 0
    @Published var deleteErrorMessage: String?
    @Published var deleteOutcome: SessionDeleteOutcome?
    private var deleteCancelToken: SessionDeletionCancelToken?
    /// 素材放大预览（浮层），nil 表示未打开
    @Published var preview: PreviewViewModel?
    @Published var isShowingCreateFolderSheet = false
    @Published var newFolderName = ""
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    private var cancellables = Set<AnyCancellable>()
    /// 已提示过「拷贝完成」的任务 ID，避免状态回写时重复弹窗
    private var announcedCompletedTaskIDs = Set<UUID>()
    /// 上次可见的卷 ID 集合：用于识别「卷消失」并触发素材清理
    private var knownVolumeIDs: Set<String> = []
    /// 刚发生卷移除时置位：跳过随后由 AppEnvironment 回退选中触发的自动扫描，
    /// 否则清理完的右侧会立刻被另一块盘的内容重新填满
    private var suppressNextAutoScan = false

    init(env: AppEnvironment) {
        self.env = env
        let sessions = SessionViewModel(env: env)
        self.sessions = sessions
        self.volumes = VolumeListViewModel(env: env)
        self.browser = BrowserViewModel(env: env, sessions: sessions)
        self.setup = CopySetupViewModel(env: env, sessions: sessions)
        self.queue = TaskQueueViewModel(env: env)
        self.history = HistoryViewModel(env: env)
        self.presets = PresetViewModel(env: env)
        self.settingsModel = SettingsViewModel(env: env)

        volumes.onScanFinished = { [weak self] result, volume in
            guard let self else { return }
            self.sessions.load(result: result, selectAllByDefault: true)
            self.log("已扫描「\(volume.name)」：\(result.summaryText)", level: .success)
            self.browser.reloadThumbnails(force: true)
            self.runUISmokeAction()
        }

        // 弹出成功与「卷凭空消失（拔出物理卡）」共用同一套清理，避免右侧残留已不存在卡上的素材
        volumes.onEjectSucceeded = { [weak self] volume in
            self?.clearWorkspace(forRemoved: volume, reason: "已安全弹出「\(volume.name)」，现在可以拔卡")
        }

        // 发起弹出前先释放自身占用（预览浮层 / 缩略图读盘任务 / 缩略图缓存 / 扫描句柄）。
        // 自己持有的文件句柄同样会让系统卸载报 fBsyErr(-47)，从而被误判成"卡被别的程序占用"。
        volumes.onWillEject = { [weak self] volume in
            self?.releaseOwnHoldingsBeforeEject(volume: volume)
        }
        knownVolumeIDs = Set(env.volumes.map { $0.id })

        bind()

        // 任务队列是独立 ObservableObject，本视图模型的 canStartCopy / copyButtonTitle /
        // 队列计数等均由它派生；转发变更，否则队列在跑时底部按钮与统计文字也不会刷新。
        // 诊断开关（默认关闭）：设置 REELCOPY_DISABLE_QUEUE_FORWARD=1 可临时停掉转发，
        // 用于对照复现「任务卡永远停在准备中」的历史缺陷，日常运行不受影响。
        if ProcessInfo.processInfo.environment["REELCOPY_DISABLE_QUEUE_FORWARD"] == nil {
        env.taskQueue.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        }

        // 任务完成 → 主动弹出「文件写到哪」并给出一键定位。
        // 旧实现只在任务卡上刷新状态，完成提示还可能被后续 infoMessage 覆盖，
        // 用户切到别的分区后完全感知不到「已经拷完了、文件在哪」。
        env.taskQueue.$tasks
            .sink { [weak self] tasks in
                guard let self else { return }
                for task in tasks where task.status == .completed {
                    guard !self.announcedCompletedTaskIDs.contains(task.id) else { continue }
                    self.announcedCompletedTaskIDs.insert(task.id)
                    let count = task.completedItems + task.skippedItems
                    let path = task.landingDirectoryPath
                    self.env.bannerMessage = "拷贝完成：\(count) 个文件已写入\n\(path)"
                    self.env.bannerRevealURL = URL(fileURLWithPath: path)
                    // 底部信息栏同时收尾，避免「任务已加入队列，正在执行」长期滞留误导用户。
                    self.infoMessage = "拷贝完成：\(count) 个文件已写入 \(path)"
                    self.log("拷贝完成（\(count) 个文件），落盘目录：\(path)", level: .success)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - 绑定

    private func bind() {
        // 选中存储卡后自动开始扫描（免去手动点按钮，核心操作控制在两步内）
        env.$selectedVolumeID
            .removeDuplicates()
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self] volumeID in
                guard let self, let volumeID,
                      let volume = self.env.volumes.first(where: { $0.id == volumeID }),
                      volume.isCopyEligible,
                      self.sessions.volumeID != volumeID,
                      !self.volumes.isScanning else { return }
                // 刚清空过（弹出 / 拔卡）后，不再自动扫描回退选中的盘：
                // 否则右侧会立刻被别的盘内容填满，用户以为没清空
                if self.suppressNextAutoScan {
                    self.suppressNextAutoScan = false
                    self.log("已跳过回退盘的自动扫描：存储卡已移除，等待用户重新插卡或手动扫描", level: .info)
                    return
                }
                // 只有存储卡才自动扫描，内置盘不做无提示的整盘遍历
                guard volume.isCardLike else { return }
                self.volumes.scan(volume: volume)
            }
            .store(in: &cancellables)

        // 卷列表变化 → 识别消失的卷（物理拔出 / 系统卸载）并走同一套清理
        env.$volumes
            .map { $0.map { $0.id } }
            .removeDuplicates()
            .sink { [weak self] ids in
                self?.handleVolumeIDsChanged(Set(ids))
            }
            .store(in: &cancellables)

        Publishers.Merge(sessions.$selectedSessionID.map { _ in () },
                         sessions.$volumeID.map { _ in () })
            .sink { [weak self] _ in
                guard let self else { return }
                self.browser.handleSessionChange()
            }
            .store(in: &cancellables)

        env.taskQueue.$abnormalTaskID
            .compactMap { $0 }
            .sink { [weak self] taskID in
                guard let self else { return }
                self.queue.checkAbnormal()
                if let task = self.env.taskQueue.tasks.first(where: { $0.id == taskID }) {
                    self.queue.abnormalTaskSnapshot = task
                }
                self.queue.isShowingAbnormalSheet = true
            }
            .store(in: &cancellables)
    }

    // MARK: - 卷消失清理（弹出成功 / 物理拔卡共用）

    /// 卷列表变化：识别消失的卷，若消失的正是当前素材所属卡则清理右侧
    private func handleVolumeIDsChanged(_ ids: Set<String>) {
        let removed = knownVolumeIDs.subtracting(ids)
        let inserted = ids.subtracting(knownVolumeIDs)
        knownVolumeIDs = ids
        if !inserted.isEmpty {
            // 有新卡插入：恢复自动扫描能力
            suppressNextAutoScan = false
        }
        guard !removed.isEmpty, let bound = sessions.volumeID, removed.contains(bound) else { return }
        let name = sessions.volumeName.isEmpty ? "存储卡" : sessions.volumeName
        clearWorkspace(forRemovedID: bound,
                       volumeName: name,
                       reason: "「\(name)」已移除，素材列表已清空")
    }

    /// 弹出成功回调入口
    private func clearWorkspace(forRemoved volume: StorageVolume, reason: String) {
        clearWorkspace(forRemovedID: volume.id, volumeName: volume.name, reason: reason)
    }

    /// 弹出前的自清理：把自己对该卡的所有占用先放掉，减少「自己占自己」导致 -47 弹出的概率。
    /// 只释放句柄，不清界面（万一最终失败，右侧素材仍在原处，可直接重试）。
    private func releaseOwnHoldingsBeforeEject(volume: StorageVolume) {
        // 1) 预览浮层可能正持有该卡上的原图
        if preview != nil {
            preview?.tearDown()
            preview = nil
        }

        // 2) 取消正在读盘的缩略图生成任务（保留已渲染结果）
        browser.releaseFileHandlesForEject()

        // 3) 自身缩略图缓存中属于该卡的条目失效，避免缓存对象继续持有解码数据
        let mountPath = volume.mountURL.path
        for asset in sessions.sessions.flatMap({ $0.assets }) where asset.url.path.hasPrefix(mountPath) {
            env.thumbnailService.invalidate(url: asset.url)
        }

        // 4) 停掉该卡仍在跑的扫描任务（扫描句柄同样占用卷）
        volumes.cancelScanForEject(volume: volume)

        log("弹出前已释放自身占用（预览 / 缩略图读盘 / 缓存 / 扫描句柄）", level: .info)
    }

    /// 同一套清理：预览浮层关闭 → 缩略图失效 → 浏览态归零 → 场次清空 → 计数与提示同步
    private func clearWorkspace(forRemovedID volumeID: String, volumeName: String?, reason: String) {
        // 1) 预览浮层若开着直接关闭，避免继续持有已卸载卷上的文件
        if preview != nil {
            preview?.tearDown()
            preview = nil
        }

        // 2) 缩略图缓存中该卷路径的条目失效（只动这张卡的，不清别的盘）
        for asset in sessions.sessions.flatMap({ $0.assets }) {
            env.thumbnailService.invalidate(url: asset.url)
        }

        // 3) 右侧浏览态整体归零：缩略图、失败原因、加载中、焦点、滚动目标、筛选
        browser.resetForVolumeRemoval()

        // 4) 场次列表清空 → 来源文件夹勾选「已选 N 个」「已选 X 个素材」等派生计数同步归零
        sessions.clear()

        // 5) 该卡残留的扫描态与错误横幅收尾
        volumes.handleVolumeRemoved(volumeID: volumeID)

        // 6) 收尾：避免回退选中触发自动扫描，把刚清空的界面重新填满
        suppressNextAutoScan = true
        if isShowingCopySetup { closeCopySetup() }
        if isShowingNamingEditor {
            isShowingNamingEditor = false
            namingEditor = nil
        }
        errorMessage = nil
        infoMessage = reason
        env.bannerRevealURL = nil
        log(reason, level: .success)
    }

    /// 自动化自测入口：扫描完成后按 REELCOPY_UI_SMOKE 触发对应界面动作
    private func runUISmokeAction() {
        guard let action = ProcessInfo.processInfo.environment["REELCOPY_UI_SMOKE"] else { return }
        switch action {
        case "preview":
            if let first = browser.filteredAssets.first { openPreview(asset: first) }
        case "preview-focus":
            // 自测：打开预览后自动关闭，用于取证「关闭后焦点回到原素材格」
            if let first = browser.filteredAssets.first {
                openPreview(asset: first)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    self?.closePreview()
                    self?.smokeLog("preview-focus 已关闭预览，焦点=\(self?.browser.focusedAsset?.fileName ?? "nil")")
                }
            }
        case "preview-video":
            browser.filterKind = .video
            Task { @MainActor [weak self] in
                for _ in 0..<60 {
                    guard let self else { return }
                    if let video = self.browser.filteredAssets.first(where: { $0.isVideo }) {
                        self.smokeLog("preview-video 命中素材「\(video.fileName)」kind=\(video.kind.rawValue) 共 \(self.browser.filteredAssets.count) 个视频")
                        self.openPreview(asset: video)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        case "deletesession":
            // 自测：扫描完成后直接打开第一个场次的「永久删除」弹窗
            if let first = sessions.sessions.first {
                smokeLog("deletesession 打开场次「\(first.name)」素材 \(first.assetCount) 个")
                beginDeleteSession(first.id)
            } else {
                smokeLog("deletesession 没有可用场次")
            }
        case "deleteprobeinternal":
            runDeleteProbeForInternalVolume()
        case "copysetup":
            openCopySetup()
        case "formatcycle":
            openCopySetup(focus: .format)
            runFormatCycleSmoke()
        case "formatalways":
            openCopySetup(focus: .format)
            if sessions.selectedAssets.isEmpty, sessions.totalCount > 0 {
                let ids = Set(sessions.sessions.flatMap { $0.assets }.prefix(12).map { $0.id })
                sessions.setSelected(assetIDs: ids, selected: true)
            }
            setup.formatPolicy = .always
            setup.persistNow()
            smokeLog("formatalways ready policy=\(setup.formatPolicy.rawValue) kinds=\(selectedKindsForSmoke().map { $0.rawValue }) preview=\(setup.pathPreviewText(decision: setup.formatDecision(for: selectedKindsForSmoke()), sampleKinds: selectedKindsForSmoke()))")
        case "bigindex":
            openCopySetup(focus: .format)
            runBigIndexSmoke()
        default:
            break
        }
    }

    /// 自测：用内置启动盘的真实卷信息跑一遍删除预检，验证拦截生效（不执行任何删除）
    func runDeleteProbeForInternalVolume() {
        guard let volume = env.volumes.first(where: { $0.isSystemVolume || ($0.isInternal && !$0.isRemovable) }) else {
            smokeLog("deleteprobeinternal 未找到内置磁盘卷（当前可见卷：\(env.volumes.map(\.name).joined(separator: "、"))）")
            return
        }
        let probeURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/delete-probe.jpg")
        let asset = MediaAsset(url: probeURL, kind: .image, fileSize: 0, captureDate: Date())
        let probeSession = ShootingSession(date: Date(),
                                           name: "预检探针场次",
                                           assets: [asset],
                                           volumeID: volume.id)
        let preflight = env.deletionService.preflight(session: probeSession,
                                                      volume: volume,
                                                      activeTasks: env.taskQueue.tasks)
        smokeLog("deleteprobeinternal 卷=\(volume.name) mount=\(volume.mountURL.path) internal=\(volume.isInternal) removable=\(volume.isRemovable) system=\(volume.isSystemVolume) → isAllowed=\(preflight.isAllowed) 拦截=\(preflight.blockedSummary)")
    }

    /// 自测：删除安全校验探针（越界路径、符号链接、拷贝任务冲突），只做预检、不执行删除
    func runDeleteSafetyProbe() {
        let wanted = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_VOLUME"] ?? "ReelCard"
        guard let volume = env.volumes.first(where: { $0.name == wanted && ($0.isRemovable || $0.isEjectable) })
                ?? env.volumes.first(where: { $0.isRemovable || $0.isEjectable }) else {
            smokeLog("deletesafetyprobe 未找到可移除存储卡卷（当前可见卷：\(env.volumes.map(\.name).joined(separator: "、"))）")
            return
        }
        let root = volume.mountURL.standardizedFileURL
        let realFile = root.appendingPathComponent("DCIM/100/QLIMG01.JPG")
        let escapeFile = URL(fileURLWithPath: root.path + "/../../../../etc/hosts").standardizedFileURL
        let linkURL = root.appendingPathComponent("DCIM/100/QL_LINK_PROBE.JPG")
        try? FileManager.default.createSymbolicLink(at: linkURL,
                                                   withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))

        func asset(_ url: URL, _ name: String) -> MediaAsset {
            MediaAsset(url: url, kind: .image, fileSize: 1_024, captureDate: Date())
        }
        let session = ShootingSession(date: Date(),
                                      name: "安全校验探针场次",
                                      assets: [asset(realFile, "QLIMG01.JPG"),
                                               asset(escapeFile, "越界路径.jpg"),
                                               asset(linkURL, "QL_LINK_PROBE.JPG")],
                                      volumeID: volume.id)
        let normal = env.deletionService.preflight(session: session, volume: volume, activeTasks: [])
        smokeLog("deletesafetyprobe 卷=\(volume.name) root=\(root.path) isAllowed=\(normal.isAllowed) 可删=\(normal.files.count) 拦截=\(normal.blockedSummary)")
        for issue in normal.pathIssues {
            smokeLog("deletesafetyprobe 路径拒绝 \(issue.path) — \(issue.reason)")
        }

        let running = CopyTask(name: "探针拷贝任务",
                               sourceVolumeID: volume.id,
                               sourceVolumeName: volume.name,
                               sourceRootURL: root,
                               destinationRootURL: FileManager.default.homeDirectoryForCurrentUser
                                   .appendingPathComponent("Desktop"),
                               sessionIDs: [session.id],
                               status: .running,
                               createdAt: Date())
        let busy = env.deletionService.preflight(session: session, volume: volume, activeTasks: [running])
        smokeLog("deletesafetyprobe 拷贝任务占用 isAllowed=\(busy.isAllowed) 拦截=\(busy.blockedSummary)")
        try? FileManager.default.removeItem(at: linkURL)
    }

    /// 自测：依次切到三种格式策略并记录时间戳，用于验证每次点击都有可视反馈
    private func runFormatCycleSmoke() {
        if sessions.selectedAssets.isEmpty, sessions.totalCount > 0 {
            let ids = Set(sessions.sessions.flatMap { $0.assets }.prefix(12).map { $0.id })
            sessions.setSelected(assetIDs: ids, selected: true)
        }
        smokeLog("open copysetup, policy=\(setup.formatPolicy.rawValue) single=\(setup.singleFormatSubfolder) kinds=\(selectedKindsForSmoke().map { $0.rawValue })")
        Task { @MainActor [weak self] in
            let steps: [(FormatSubfolderPolicy, Bool)] = [(.always, true), (.never, false), (.ask, true)]
            for (policy, single) in steps {
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                guard let self else { return }
                self.setup.formatPolicy = policy
                self.setup.singleFormatSubfolder = single
                self.setup.persistNow()
                self.smokeLog("policy=\(policy.rawValue) 生效 create=\(self.setup.formatDecision(for: self.selectedKindsForSmoke()).create)")
            }
        }
    }

    /// 自测：把目标根目录指向大目录后直接开始拷贝，记录各准备阶段时间戳
    private func runBigIndexSmoke() {
        if let path = ProcessInfo.processInfo.environment["REELCOPY_TARGET_ROOT"], !path.isEmpty {
            setup.setDestinationBase(URL(fileURLWithPath: path, isDirectory: true))
            setup.persistNow()
        }
        if sessions.selectedAssets.isEmpty, sessions.totalCount > 0 {
            // REELCOPY_SMOKE_PICK 可限定自动勾选数量，用于复现用户实机路径（例如只选 2 个素材）
            let pickLimit = Int(ProcessInfo.processInfo.environment["REELCOPY_SMOKE_PICK"] ?? "") ?? 12
            // REELCOPY_SMOKE_PICK_OFFSET 可从素材列表后段取材，用于验证「真实拷贝」而非全部被去重跳过
            let pickOffset = Int(ProcessInfo.processInfo.environment["REELCOPY_SMOKE_PICK_OFFSET"] ?? "") ?? 0
            let allAssets = sessions.sessions.flatMap { $0.assets }
            let slice = allAssets.dropFirst(max(0, pickOffset)).prefix(max(1, pickLimit))
            var ids = Set(slice.map { $0.id })
            // REELCOPY_SMOKE_PICK_NAMES 可按文件名精确指定素材（用于验证真实拷贝耗时较长的路径）
            if let names = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_PICK_NAMES"],
               names.isEmpty == false {
                let wanted = Set(names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                let picked = allAssets.filter { wanted.contains($0.fileName) }
                if picked.isEmpty == false { ids = Set(picked.map { $0.id }) }
            }
            sessions.setSelected(assetIDs: ids, selected: true)
            smokeLog("auto pick \(ids.count) assets for smoke")
        }
        smokeLog("target=\(setup.destinationBase.path) selected=\(sessions.selectedAssets.count)")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self else { return }
            self.smokeLog("click startCopy")
            self.startCopy()
            self.smokeLog("after startCopy 面板可见=\(self.isShowingCopySetup) 素材数=\(self.sessions.selectedAssets.count)")
            if ProcessInfo.processInfo.environment["REELCOPY_SMOKE_AUTOCONFIRM"] == "1" {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.smokeLog("自测确认面板：保存并开始拷贝")
                self.startCopyFromSetup()
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            self.smokeLog("after startCopy queue=\(self.env.taskQueue.tasks.count) section=\(self.env.selectedSection)")
            // 诊断探针：模型侧状态快照（用于区分「模型没更新」与「界面没重绘」）
            for delay in [2.0, 6.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                let snapshot = self.env.taskQueue.tasks.map { task in
                    "\(task.status.displayName) 进度=\(task.progress.progressText) 阶段=\(task.progress.phaseText ?? "nil")"
                }
                self.smokeLog("模型快照 t+\(Int(delay))s: \(snapshot.joined(separator: " | "))")
            }
        }
    }

    private func selectedKindsForSmoke() -> [MediaKind] {
        sessions.selectedAssets.groupedByKind().keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// 自测日志：写入 REELCOPY_SMOKE_LOG 指定文件，毫秒级时间戳
    func smokeLog(_ text: String) {
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(stamp.string(from: Date()))] \(text)\n"
        log(line.trimmingCharacters(in: .newlines), level: .info)
        guard let path = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_LOG"], !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            if let data = line.data(using: .utf8) { handle.write(data) }
            try? handle.close()
        } else {
            try? line.data(using: .utf8)?.write(to: url)
        }
    }

    // MARK: - 主流程：扫描

    func scanSelectedVolume() {
        guard env.selectedVolume != nil else {
            errorMessage = volumes.emptyHint
            return
        }
        volumes.scanSelectedVolume()
    }

    // MARK: - 主流程：拷贝

    var canStartCopy: Bool {
        guard let volume = env.selectedVolume else { return false }
        return volume.isCopyEligible
            && !sessions.selectedAssets.isEmpty
            && setup.destinationURL != nil
            && setup.namingRule.isUsable
            && !isFormatting && !isDeletingSession
    }

    var copyBlockReason: String? {
        if env.selectedVolume == nil { return "请先选择一张存储卡" }
        if let volume = env.selectedVolume, !volume.isCopyEligible { return "「\(volume.name)」不可用于拷卡" }
        if sessions.selectedAssets.isEmpty { return "请先勾选要拷贝的素材" }
        if setup.destinationURL == nil { return "请先选择目标目录" }
        if !setup.namingRule.isUsable { return setup.namingRule.invalidReason }
        if isFormatting || isDeletingSession { return "请等待存储卡操作完成" }
        return nil
    }

    var copyButtonTitle: String {
        let count = sessions.selectedAssets.count
        guard count > 0 else { return "开始拷贝" }
        return "开始拷贝（\(count) 个文件）"
    }

    /// 打开拷贝设置面板（可指定需要高亮的区块）
    func openCopySetup(focus: CopySetupFocus = .none) {
        copySetupFocus = focus
        isShowingCopySetup = true
    }

    /// 点击「开始拷贝」：无条件先弹出拷贝设置面板（预填上次保存的规则），
    /// 用户在面板内点「保存并开始拷贝」才真正执行，点「取消」直接放弃。
    /// 新流程已彻底移除「上次规则可用就跳过设置」的分支。
    func startCopy() {
        errorMessage = nil
        guard let volume = env.selectedVolume else {
            errorMessage = "请先选择一张存储卡"
            return
        }
        guard !sessions.selectedAssets.isEmpty else {
            errorMessage = "请先勾选要拷贝的素材"
            return
        }

        // 面板内需要补全的项只做高亮提示，不改变「每次都必经设置面板」的规则
        let focus: CopySetupFocus = setup.destinationURL == nil
            ? .destination
            : (setup.namingRule.isUsable ? .none : .naming)
        openCopySetup(focus: focus)
        infoMessage = nil
        smokeLog("click startCopy 卷=\(volume.name) 素材数=\(sessions.selectedAssets.count) → 弹出拷贝设置（预填 target=\(setup.destinationDisplayPath) 大类=\(setup.categoryName.isEmpty ? "未选" : setup.categoryName) 规则=\(setup.namingRule.summaryText) 格式策略=\(setup.formatPolicy.rawValue) 去重=\(setup.enableHashDedup) 断点续拷=on）")
    }

    /// 拷贝设置面板底部「保存并开始拷贝」：先保存为下次默认，再立即按新规则执行
    func startCopyFromSetup() {
        setup.persistNow()
        smokeLog("click 保存并开始拷贝 保存后默认 target=\(setup.destinationDisplayPath) 大类=\(setup.categoryName.isEmpty ? "未选" : setup.categoryName) 规则=\(setup.namingRule.summaryText) 格式策略=\(setup.formatPolicy.rawValue)")
        isShowingCopySetup = false
        startCopyAfterSetup = false
        executeCopy()
    }

    /// 真正执行拷贝（仅可经由设置面板确认后进入）
    private func executeCopy() {
        errorMessage = nil
        guard let volume = env.selectedVolume else {
            errorMessage = "请先选择一张存储卡"
            return
        }
        let assets = sessions.selectedAssets
        guard !assets.isEmpty else {
            errorMessage = "请先勾选要拷贝的素材"
            return
        }
        guard setup.destinationURL != nil, setup.namingRule.isUsable else {
            let focus: CopySetupFocus = setup.destinationURL == nil ? .destination : .naming
            openCopySetup(focus: focus)
            infoMessage = "请先补全拷贝设置中高亮显示的项"
            return
        }

        let kinds = assets.groupedByKind().keys.sorted { $0.rawValue < $1.rawValue }
        let decision = setup.formatDecision(for: kinds)
        formatDecision = decision
        smokeLog("executeCopy 素材数=\(assets.count) target=\(setup.destinationDisplayPath) 命名=\(setup.namingRule.summaryText) 格式分层=\(decision.create)")
        performCopy(volume: volume, createFormatSubfolders: decision.create)
    }

    /// 关闭设置面板（选项已即时生效）
    func closeCopySetup() {
        setup.persistNow()
        copySetupFocus = .none
        isShowingCopySetup = false
        startCopyAfterSetup = false
    }

    /// 面板内「取消」：放弃本次拷贝，不产生任何任务、不落任何文件
    func cancelCopySetup() {
        smokeLog("click 取消面板 → 放弃本次拷贝，任务队列=\(queue.totalCount) 目标目录未写入")
        copySetupFocus = .none
        isShowingCopySetup = false
        startCopyAfterSetup = false
        infoMessage = "已取消本次拷贝，未产生任何任务"
    }

    /// 格式弹窗确认
    func confirmFormatDecision() {
        isShowingFormatAskSheet = false
        guard let volume = env.selectedVolume else { return }
        performCopy(volume: volume, createFormatSubfolders: setup.singleFormatSubfolder)
    }

    func cancelFormatDecision() {
        isShowingFormatAskSheet = false
        formatDecision = nil
    }

    private func performCopy(volume: StorageVolume, createFormatSubfolders: Bool) {
        guard !isFormatting && !isDeletingSession else { errorMessage = "存储卡操作尚未完成"; return }
        guard let task = setup.makeTask(volume: volume,
                                        assets: sessions.selectedAssets,
                                        sessions: sessions.sessions,
                                        createFormatSubfolders: createFormatSubfolders) else {
            errorMessage = setup.errorMessage ?? "任务创建失败"
            return
        }
        env.taskQueue.enqueue(task)
        log("已加入拷贝任务：\(task.name)", level: .info)
        infoMessage = "任务已加入队列，正在执行"
        env.selectedSection = .tasks
        setup.errorMessage = nil
    }

    // MARK: - 命名编辑器

    func openNamingEditor(rule: NamingRule? = nil) {
        let editor = NamingEditorViewModel(env: env, rule: rule ?? setup.namingRule)
        editor.sampleSession = sessions.selectedSession ?? sessions.sessions.first
        // 与拷贝设置面板共用同一个项目名，保证预览与真实落盘一致
        editor.usernameForProject = setup.projectName
        namingEditor = editor
        isShowingNamingEditor = true
    }

    func openNamingEditorForPresets() {
        openNamingEditor(rule: env.settings.defaultNamingRule)
    }

    func applyEditedRule() {
        guard let editor = namingEditor else { return }
        guard editor.isUsable else {
            errorMessage = editor.invalidReason ?? "命名规则不可用"
            return
        }
        setup.namingRule = editor.rule
        setup.saveRuleToSettings()
        // 编辑器里改过的项目名回写到面板，避免两边不一致
        setup.projectName = editor.usernameForProject
        isShowingNamingEditor = false
        infoMessage = "命名规则已更新"
    }

    func cancelNamingEditor() {
        isShowingNamingEditor = false
        namingEditor = nil
    }

    // MARK: - 目标目录

    func pickDestination() {
        setup.pickDestinationBase()
    }

    func selectRecentTarget(_ url: URL) {
        setup.setDestinationBase(url)
    }

    func beginCreateFolder() {
        newFolderName = ""
        isShowingCreateFolderSheet = true
    }

    /// 新建大类：在目标根目录下创建文件夹，并直接选中为当前大类
    func confirmCreateFolder() {
        if setup.createCategory(named: newFolderName) {
            isShowingCreateFolderSheet = false
            infoMessage = setup.infoMessage
        } else {
            errorMessage = setup.errorMessage
        }
    }

    func revealDestination() {
        guard let url = setup.destinationURL else { return }
        // 目录直接用 open 打开目标文件夹；activateFileViewerSelecting 会停在上一级，
        // 用户看到的不是目标目录本身，仍要多点一层找文件。
        revealInFinder(path: url.path)
    }

    // MARK: - 格式化（双重确认）

    func beginFormat(volume: StorageVolume) {
        guard !env.taskQueue.isBusy && !isDeletingSession else { errorMessage = "拷贝或删除尚未完成，不能格式化"; return }
        guard env.formatService.canFormat(volume: volume) else {
            errorMessage = "该卷不可格式化：\(volume.name)"
            return
        }
        formatTargetVolume = volume
        formatConfirmText = ""
        formatAcknowledgedBackup = false
        formatFileSystem = .exFAT
        formatVolumeName = String(volume.name.prefix(11))
        formatErrorMessage = nil
        isShowingFormatSheet = true
    }

    func cancelFormat() {
        isShowingFormatSheet = false
        formatTargetVolume = nil
        formatConfirmText = ""
        formatAcknowledgedBackup = false
    }

    var formatRisks: [FormatRisk] {
        guard let volume = formatTargetVolume else { return [] }
        return env.formatService.risks(for: volume)
    }

    var canConfirmFormat: Bool {
        env.formatService.validateConfirmation(formatConfirmText) && formatAcknowledgedBackup && !isFormatting
    }

    func performFormat() {
        guard let volume = formatTargetVolume else { return }
        guard !env.taskQueue.isBusy && !isDeletingSession && !isFormatting else { formatErrorMessage = "仍有任务进行中，请等待结束"; return }
        guard env.formatService.validateConfirmation(formatConfirmText) else {
            formatErrorMessage = "请完整输入「\(FormatService.confirmationPhrase)」"
            return
        }
        guard formatAcknowledgedBackup else {
            formatErrorMessage = "请先确认已完成备份"
            return
        }
        isFormatting = true
        formatErrorMessage = nil
        let fileSystem = formatFileSystem
        let name = formatVolumeName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { [weak self] in
            guard let self else { return }
            let error = await self.volumes.format(volume: volume,
                                                  fileSystem: fileSystem,
                                                  confirmation: self.formatConfirmText,
                                                  volumeName: name.isEmpty ? nil : name)
            self.isFormatting = false
            if let error {
                self.formatErrorMessage = error
            } else {
                self.isShowingFormatSheet = false
                self.formatTargetVolume = nil
                self.formatConfirmText = ""
                self.formatAcknowledgedBackup = false
                self.sessions.clear()
                self.browser.clearThumbnails()
                self.infoMessage = "格式化完成，请重新扫描该卡"
            }
        }
    }

    // MARK: - 删除场次（不可逆，素材从存储卡物理删除）

    /// 待删除的场次（弹窗据此展示名称与统计）
    var deleteTargetSession: ShootingSession? {
        guard let preflight = deletePreflight else { return nil }
        return sessions.sessions.first(where: { $0.id == preflight.sessionID })
    }

    /// 安全预检未通过（此时确认按钮始终禁用）
    var isDeleteBlocked: Bool {
        guard let preflight = deletePreflight else { return true }
        return !preflight.isAllowed
    }

    /// 确认按钮可用条件：预检通过 + 手输「删除」+ 未在执行
    var canConfirmDelete: Bool {
        guard let preflight = deletePreflight, preflight.isAllowed else { return false }
        return SessionDeletionService.validateConfirmation(deleteConfirmText) && !isDeletingSession
    }

    var deleteProgressText: String {
        "\(min(deleteProgressCompleted, deleteProgressTotal))/\(deleteProgressTotal)"
    }

    /// Delete 键在没有选中场次时给出的提示（不进入弹窗）
    func deleteKeyHint() {
        infoMessage = "请先选中一个场次，再按 Delete 或右键选择「删除场次…」"
    }

    /// 右键菜单与 Delete 键的统一入口
    func beginDeleteSession(_ sessionID: UUID) {
        guard !isDeletingSession else { return }
        guard let session = sessions.sessions.first(where: { $0.id == sessionID }) else { return }
        let volume = resolveVolume(for: session)
        let preflight = env.deletionService.preflight(session: session,
                                                      volume: volume,
                                                      activeTasks: env.taskQueue.tasks)
        deletePreflight = preflight
        deleteConfirmText = ""
        deleteErrorMessage = nil
        deleteOutcome = nil
        deleteProgressCompleted = 0
        deleteProgressTotal = preflight.files.count
        isDeletingSession = false
        isShowingDeleteSessionSheet = true
        if preflight.isAllowed {
            log("请求删除场次「\(session.name)」：\(preflight.assetCount) 个素材，共 \(preflight.totalBytesText)",
                level: .warning)
        } else {
            log("删除场次「\(session.name)」已被拦截：\(preflight.blockedSummary)", level: .error)
        }
    }

    /// 关闭弹窗（删除进行中不允许关闭，需先取消）
    func cancelDeleteSheet() {
        guard !isDeletingSession else { return }
        isShowingDeleteSessionSheet = false
        deletePreflight = nil
        deleteConfirmText = ""
        deleteOutcome = nil
        deleteErrorMessage = nil
        deleteProgressCompleted = 0
        deleteProgressTotal = 0
    }

    /// 删除进行中取消：已删除的照实统计，未执行的标记为已取消
    func stopDeleteSession() {
        guard isDeletingSession else { return }
        deleteCancelToken?.requestCancel()
        log("已请求取消删除场次「\(deletePreflight?.sessionName ?? "")」，等待当前文件处理结束", level: .warning)
    }

    func performDeleteSession() {
        guard let preflight = deletePreflight else { return }
        guard preflight.isAllowed else {
            deleteErrorMessage = "安全预检未通过，已阻止删除：\(preflight.blockedSummary)"
            return
        }
        guard SessionDeletionService.validateConfirmation(deleteConfirmText) else {
            deleteErrorMessage = "请完整输入「\(SessionDeletionService.confirmationPhrase)」以确认"
            return
        }

        guard !isFormatting, !isDeletingSession, let session = sessions.sessions.first(where: { $0.id == preflight.sessionID }),
              let volume = resolveVolume(for: session), volume.mountURL.path == preflight.volumeMountPath,
              !env.taskQueue.uses(volume) else {
            deleteErrorMessage = "设备或任务状态已变化，请结束相关任务并重新扫描"
            return
        }
        let latest = env.deletionService.preflight(session: session, volume: volume, activeTasks: env.taskQueue.tasks)
        guard latest.isAllowed, latest.files == preflight.files else {
            deleteErrorMessage = "待删清单已发生变化，请关闭后重新确认"
            return
        }
        isDeletingSession = true
        deleteErrorMessage = nil
        deleteOutcome = nil
        deleteProgressCompleted = 0
        deleteProgressTotal = preflight.files.count

        let token = SessionDeletionCancelToken()
        deleteCancelToken = token
        let files = preflight.files
        let startedAt = Date()
        let auditTaskID = UUID()

        log("开始从存储卡「\(preflight.volumeName)」删除场次「\(preflight.sessionName)」的 \(files.count) 个素材",
            level: .warning)

        Task { [weak self] in
            guard let self else { return }
            let results = await SessionDeletionService.delete(files: files, token: token) { completed in
                Task { @MainActor [weak self] in
                    self?.deleteProgressCompleted = completed
                }
            }
            let base = SessionDeleteOutcome(sessionID: preflight.sessionID,
                                            sessionName: preflight.sessionName,
                                            volumeName: preflight.volumeName,
                                            volumeMountPath: preflight.volumeMountPath,
                                            startedAt: startedAt,
                                            finishedAt: Date(),
                                            cancelled: token.isCancelled,
                                            results: results,
                                            skippable: preflight.skippable,
                                            auditFileURL: nil)
            let auditURL = await Task.detached(priority: .utility) {
                SessionDeletionService.writeAuditLog(outcome: base)
            }.value

            var outcome = base
            outcome.auditFileURL = auditURL

            self.deleteProgressCompleted = outcome.results.count
            self.registerDeleteLog(outcome: outcome, taskID: auditTaskID)
            self.applyDeleteOutcome(outcome: outcome)
            self.deleteOutcome = outcome
            self.isDeletingSession = false
            self.deleteCancelToken = nil
        }
    }

    /// 删除结果落地：清理缩略图、同步场次与素材、给出摘要
    private func applyDeleteOutcome(outcome: SessionDeleteOutcome) {
        let deletedIDs = Set(outcome.results.filter { $0.status == .deleted }.map(\.id))
        for result in outcome.results where result.status == .deleted {
            env.thumbnailService.invalidate(url: URL(fileURLWithPath: result.path))
        }

        let removedAssets = sessions.applyDeletion(sessionID: outcome.sessionID,
                                                   deletedAssetIDs: deletedIDs)
        // 卷上的素材已被物理删除，同步回写卷统计（左侧列表的「N 个素材 · X」）
        if outcome.successCount > 0, let volumeID = sessions.volumeID {
            env.deviceMonitor.updateScanState(volumeID: volumeID,
                                              state: .ready,
                                              assetCount: sessions.allAssets.count,
                                              assetBytes: sessions.totalBytes)
        }
        browser.clearThumbnails()
        if let current = preview?.current, deletedIDs.contains(current.id) {
            closePreview()
        }

        let freed = ByteCountFormatter.string(fromByteCount: outcome.freedBytes, countStyle: .file)
        if outcome.successCount > 0 {
            log("场次「\(outcome.sessionName)」删除完成：成功 \(outcome.successCount)，失败 \(outcome.failureCount)"
                + (outcome.cancelled ? "，已取消 \(outcome.cancelledCount)" : "")
                + "，释放 \(freed)",
                level: outcome.failureCount > 0 ? .warning : .success)
        } else if outcome.failureCount > 0 {
            log("场次「\(outcome.sessionName)」删除失败：\(outcome.failureCount) 个素材未能删除", level: .error)
        }

        let sessionStillExists = sessions.sessions.contains { $0.id == outcome.sessionID }
        if !sessionStillExists {
            infoMessage = "场次「\(outcome.sessionName)」已从存储卡删除，移除素材 \(removedAssets) 个，释放 \(freed)"
        } else if outcome.failureCount > 0 {
            errorMessage = "\(outcome.failureCount) 个素材删除失败，请在结果列表查看原因"
        }
    }

    /// 写入任务日志体系（可在历史记录的日志页导出）
    private func registerDeleteLog(outcome: SessionDeleteOutcome, taskID: UUID) {
        env.logService.append("删除场次「\(outcome.sessionName)」· 存储卡「\(outcome.volumeName)」（\(outcome.volumeMountPath)）",
                              level: .warning,
                              taskID: taskID)
        for result in outcome.results {
            let level: LogLevel
            switch result.status {
            case .deleted: level = .success
            case .failed: level = .error
            case .cancelled: level = .warning
            }
            var message = result.status.displayName
            if let error = result.errorMessage { message += "：\(error)" }
            env.logService.append(message,
                                  level: level,
                                  relativePath: relativePath(result.path, root: outcome.volumeMountPath),
                                  taskID: taskID)
        }
        if let auditURL = outcome.auditFileURL {
            env.logService.append("审计日志已归档：\(auditURL.path)", level: .info, taskID: taskID)
        }

        let items: [CopyItemRecord] = outcome.results.map { result in
            CopyItemRecord(sourceURL: URL(fileURLWithPath: result.path),
                           relativePath: relativePath(result.path, root: outcome.volumeMountPath) ?? "",
                           fileName: result.fileName,
                           kind: result.kind,
                           fileSize: result.fileSize,
                           status: deleteItemStatus(for: result.status),
                           lastError: result.errorMessage,
                           sessionID: outcome.sessionID)
        }
        let abnormal = outcome.failures.map { failure in
            AbnormalFileRecord(filePath: failure.path,
                               fileName: failure.fileName,
                               fileSize: failure.fileSize,
                               errorMessage: failure.errorMessage ?? "删除失败",
                               attemptCount: 1)
        }
        let log = CopyLog(taskID: taskID,
                          taskName: "删除场次 · \(outcome.sessionName)",
                          volumeName: outcome.volumeName,
                          destinationPath: "（仅删除源存储卡素材，无目标目录）",
                          startedAt: outcome.startedAt,
                          finishedAt: outcome.finishedAt,
                          entries: env.logService.entries.filter { $0.taskID == taskID },
                          items: items,
                          abnormalFiles: abnormal)
        env.logService.register(log: log)
    }

    private func deleteItemStatus(for status: SessionDeleteFileStatus) -> CopyItemStatus {
        switch status {
        case .deleted: return .completed
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    private func relativePath(_ path: String, root: String) -> String? {
        guard !root.isEmpty, path.hasPrefix(root) else { return nil }
        var value = String(path.dropFirst(root.count))
        while value.hasPrefix("/") { value.removeFirst() }
        return value.isEmpty ? nil : value
    }

    /// 场次素材所在卷：优先场次记录的卷，其次当前扫描卷
    private func resolveVolume(for session: ShootingSession) -> StorageVolume? {
        if let id = session.volumeID, let volume = env.volumes.first(where: { $0.id == id }) {
            return volume
        }
        if let id = sessions.volumeID, let volume = env.volumes.first(where: { $0.id == id }) {
            return volume
        }
        return env.selectedVolume
    }

    // MARK: - 素材预览

    /// 快速预览是否已打开：空格路由据此让位给预览浮层
    var isPreviewOpen: Bool { preview != nil }

    /// 空白格触发：打开当前聚焦素材（无聚焦时用第一个可见素材）的快速预览
    func openQuickLook() {
        guard preview == nil else { return }
        guard let target = browser.quickLookTarget else {
            QuickLookLog.append("空格 → 当前没有可预览素材")
            return
        }
        QuickLookLog.append("空格 → 打开快速预览「\(target.fileName)」序号 \(previewIndexText(for: target))")
        openPreview(asset: target)
    }

    /// 主界面方向键：在可见素材里移动聚焦格（预览打开时交给预览浮层切换素材）
    /// - Returns: 是否消费该按键
    func moveFocus(horizontal: Int, vertical: Int) -> Bool {
        guard preview == nil else { return false }
        guard env.selectedSection == .devices, !sessions.sessions.isEmpty else { return false }
        let offset = horizontal != 0 ? horizontal : vertical
        guard offset != 0 else { return false }
        let consumed = browser.focusStep(offset)
        if consumed, let focused = browser.focusedAsset {
            QuickLookLog.append("方向键 → 聚焦「\(focused.fileName)」")
        }
        return consumed
    }

    private func previewIndexText(for asset: MediaAsset) -> String {
        let assets = browser.filteredAssets
        guard let index = assets.firstIndex(where: { $0.id == asset.id }) else { return "—" }
        return "\(index + 1) / \(assets.count)"
    }

    /// 打开放大预览：以当前视图顺序为切换序列
    func openPreview(asset: MediaAsset) {
        let sequence = browser.filteredAssets
        let list = sequence.isEmpty ? [asset] : sequence
        let model = PreviewViewModel(env: env, assets: list, startAt: asset.id)
        browser.focus(asset)
        preview = model
    }

    func closePreview() {
        // 关闭后回到「当前预览到的那一格」：继续按空格可再预览，方向键可继续移动焦点
        if let current = preview?.current {
            browser.focus(current)
            // 除更新焦点外，还要让右侧素材列表主动滚到这一格并保持可见
            browser.requestScrollTo(assetID: current.id)
            QuickLookLog.append("预览关闭 → 聚焦回到「\(current.fileName)」并滚动到该素材")
        }
        preview?.tearDown()
        preview = nil
    }

    func previewStep(offset: Int) {
        preview?.step(offset)
    }

    // MARK: - 队列与收尾

    func ejectSelectedVolume() {
        guard let volume = env.selectedVolume else { return }
        guard sessions.sessions.isEmpty else {
            errorMessage = "该卡仍有素材在界面中，弹出后请勿继续操作"
            volumes.eject(volume: volume)
            return
        }
        volumes.eject(volume: volume)
    }

    func ejectAllFinishedVolumes() {
        let finishedVolumeIDs = Set(env.taskQueue.tasks
            .filter { $0.status == .completed && $0.autoEjectWhenDone }
            .map { $0.sourceVolumeID })
        let targets = env.volumes.filter { finishedVolumeIDs.contains($0.id) && $0.isEjectSupported }
        guard !targets.isEmpty else {
            infoMessage = "没有需要弹出的存储卡"
            return
        }
        for volume in targets {
            volumes.eject(volume: volume)
        }
    }

    func revealTaskDestination(_ row: TaskRowModel) {
        // 定位到真实落盘目录（根 / 大类 / 场次），而不是只有目标根目录
        let path = row.revealPath.isEmpty ? row.destinationPath : row.revealPath
        revealInFinder(path: path)
    }

    /// 在访达中定位任意路径（目录则打开目录，文件则选中文件）
    func revealInFinder(path: String) {
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if url.hasDirectoryPath || !FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(url.hasDirectoryPath ? url : url.deletingLastPathComponent())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        log("在访达中显示：\(path)", level: .info)
    }

    // MARK: - 日志

    func log(_ message: String, level: LogLevel = .info) {
        env.logService.append(message, level: level)
    }

    // MARK: - 提示

    var bannerMessage: String? {
        get { env.bannerMessage }
        set { env.bannerMessage = newValue }
    }

    func dismissErrors() {
        errorMessage = nil
        volumes.errorMessage = nil
        setup.errorMessage = nil
        queue.errorMessage = nil
        history.errorMessage = nil
        presets.errorMessage = nil
        settingsModel.errorMessage = nil
    }
}
