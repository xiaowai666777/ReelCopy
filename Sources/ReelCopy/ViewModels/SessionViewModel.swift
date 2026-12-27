//
//  SessionViewModel.swift
//  ReelCopy（拓卡）
//
//  场次分类视图模型：承载扫描结果、场次列表、素材勾选（三态）、合并 / 拆分 / 改名 / 排序。
//

import Combine
import Foundation

/// 扫描识别到的来源文件夹（存储卡内的目录），用于左侧「来源文件夹」筛选
struct SourceFolder: Identifiable, Hashable {
    /// 相对卷根的目录路径（如 DCIM/100MEDIA），空串表示素材直接位于卷根
    let path: String
    var assetCount: Int
    var totalBytes: Int64

    var id: String { path }

    /// 路径为空时展示为「（根目录）」
    var displayName: String { path.isEmpty ? "（根目录）" : path }

    /// 叶子层名称，用于窄面板下的次级展示
    var leafName: String {
        guard !path.isEmpty else { return "（根目录）" }
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    var countText: String {
        "\(assetCount) 个 · " + ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}

@MainActor
final class SessionViewModel: ObservableObject {

    private let env: AppEnvironment

    /// 当前卷的全部场次（按 orderIndex 语义排序由 SessionClassifier 维护）
    @Published private(set) var sessions: [ShootingSession] = [] {
        didSet { invalidateAssetCaches() }
    }
    /// 主内容区当前聚焦的场次
    @Published var selectedSessionID: UUID? {
        didSet { invalidateAssetCaches() }
    }

    // MARK: - 来源文件夹筛选

    /// 扫描识别到的来源文件夹（按路径排序，根目录在最前）
    @Published private(set) var sourceFolders: [SourceFolder] = [] {
        didSet { invalidateAssetCaches() }
    }
    /// 当前勾选（可见）的来源文件夹；默认全部勾选
    @Published private(set) var selectedSourceFolderPaths: Set<String> = [] {
        didSet { invalidateAssetCaches() }
    }
    /// 正在行内改名的场次
    @Published var editingSessionID: UUID?
    @Published var renameDraft: String = ""

    @Published private(set) var volumeID: String?
    @Published private(set) var volumeName: String = ""
    @Published private(set) var lastScanAt: Date?
    @Published private(set) var unreadablePaths: [String] = []

    /// 用户是否手动调整过来源文件夹勾选（重新扫描时用于决定是否恢复默认全选）
    private var sourceFilterTouched = false

    init(env: AppEnvironment) {
        self.env = env
    }

    // MARK: - 素材缓存

    /// 素材数据版本号：场次内容、选中场次、来源文件夹勾选任一变化即自增。
    /// BrowserViewModel 用它判断列表缓存是否失效，避免每次点击都重算过滤+排序。
    private(set) var dataVersion: Int = 0

    private var allAssetsCache: [MediaAsset]?
    private var displayedAssetsCache: [MediaAsset]?

    private func invalidateAssetCaches() {
        dataVersion &+= 1
        allAssetsCache = nil
        displayedAssetsCache = nil
    }

    // MARK: - 来源文件夹筛选

    /// 来源文件夹的精简展示数据（包含勾选态与已选数量）
    struct SourceFolderRow: Identifiable {
        var folder: SourceFolder
        var isChecked: Bool
        var selectionState: ShootingSession.SelectionState

        var id: String { folder.id }
    }

    /// 是否处于「筛选生效」状态：只有在存在多个来源文件夹且未全选时才算生效
    var isSourceFilterActive: Bool {
        !sourceFolders.isEmpty && selectedSourceFolderPaths.count < sourceFolders.count
    }

    /// 是否全部来源文件夹都已勾选
    var isAllSourceFoldersChecked: Bool {
        !sourceFolders.isEmpty && selectedSourceFolderPaths.count == sourceFolders.count
    }

    /// 是否还有来源文件夹未勾选
    var hasUncheckedSourceFolders: Bool {
        selectedSourceFolderPaths.count < sourceFolders.count
    }

    /// 已勾选的来源文件夹数量
    var checkedSourceFolderCount: Int { selectedSourceFolderPaths.count }

    var sourceFolderSummaryText: String {
        guard !sourceFolders.isEmpty else { return "未识别到文件夹" }
        if isSourceFilterActive {
            return "已勾选 \(selectedSourceFolderPaths.count)/\(sourceFolders.count) 个文件夹"
        }
        return "\(sourceFolders.count) 个文件夹 · 全部勾选"
    }

    /// 已勾选来源文件夹内的素材数量（供「设为已选」按钮提示）
    var checkedSourceFolderAssetCount: Int {
        visibleAssets.count
    }

    func isSourceFolderChecked(_ path: String) -> Bool {
        selectedSourceFolderPaths.contains(path)
    }

    private func assets(inSourceFolder path: String) -> [MediaAsset] {
        allAssets.filter { $0.sourceFolderPath == path }
    }

    /// 左侧「来源文件夹」区块的数据：文件夹路径 + 素材数量 + 勾选态 / 素材三态
    var sourceFolderRows: [SourceFolderRow] {
        sourceFolders.map { folder in
            let items = assets(inSourceFolder: folder.path)
            let selectedCount = items.filter { $0.isSelected }.count
            let state: ShootingSession.SelectionState
            if items.isEmpty || selectedCount == 0 {
                state = .none
            } else if selectedCount == items.count {
                state = .all
            } else {
                state = .partial
            }
            return SourceFolderRow(folder: folder,
                                   isChecked: selectedSourceFolderPaths.contains(folder.path),
                                   selectionState: state)
        }
    }

    /// 单文件是否通过来源文件夹筛选
    func isVisibleBySourceFolder(_ asset: MediaAsset) -> Bool {
        guard isSourceFilterActive else { return true }
        return selectedSourceFolderPaths.contains(asset.sourceFolderPath)
    }

    /// 通过来源文件夹筛选的全部素材（不受场次筛选影响）
    var visibleAssets: [MediaAsset] {
        guard isSourceFilterActive else { return allAssets }
        return allAssets.filter { selectedSourceFolderPaths.contains($0.sourceFolderPath) }
    }

    /// 左侧场次列表展示用：按来源文件夹筛选后裁剪每个场次的素材
    var displayedSessions: [ShootingSession] {
        let ordered = orderedSessions
        guard isSourceFilterActive else { return ordered }
        return ordered.compactMap { session in
            let kept = session.assets.filter { selectedSourceFolderPaths.contains($0.sourceFolderPath) }
            guard !kept.isEmpty else { return nil }
            var copy = session
            copy.assets = kept
            copy.isSelected = !kept.isEmpty && kept.allSatisfy { $0.isSelected }
            return copy
        }
    }

    /// 勾选 / 取消某个来源文件夹
    func setSourceFolder(_ path: String, checked: Bool) {
        sourceFilterTouched = true
        if checked {
            selectedSourceFolderPaths.insert(path)
        } else {
            selectedSourceFolderPaths.remove(path)
        }
        normalizeSelectedSession()
    }

    func toggleSourceFolder(_ path: String) {
        setSourceFolder(path, checked: !selectedSourceFolderPaths.contains(path))
    }

    /// 一键全部勾选
    func checkAllSourceFolders() {
        sourceFilterTouched = true
        selectedSourceFolderPaths = Set(sourceFolders.map { $0.path })
        normalizeSelectedSession()
    }

    /// 一键全部取消勾选
    func uncheckAllSourceFolders() {
        sourceFilterTouched = true
        selectedSourceFolderPaths = []
        normalizeSelectedSession()
    }

    /// 一键设为已选：把已勾选来源文件夹内的素材全部设为勾选状态
    func selectAssetsInCheckedSourceFolders() {
        let ids = Set(visibleAssets.map { $0.id })
        setSelected(assetIDs: ids, selected: true)
    }

    /// 清空已勾选来源文件夹内素材的勾选状态
    func deselectAssetsInCheckedSourceFolders() {
        let ids = Set(visibleAssets.map { $0.id })
        setSelected(assetIDs: ids, selected: false)
    }

    /// 筛选变化后，若当前聚焦场次已被筛掉则自动聚焦第一个可见场次
    private func normalizeSelectedSession() {
        let visible = displayedSessions
        if let id = selectedSessionID, visible.contains(where: { $0.id == id }) { return }
        selectedSessionID = visible.first?.id
    }

    /// 依据当前素材重建来源文件夹列表（保留用户已勾选项，新出现的文件夹默认勾选）
    private func refreshSourceFolders() {
        var counters: [String: (count: Int, bytes: Int64)] = [:]
        for asset in allAssets {
            let key = asset.sourceFolderPath
            var entry = counters[key] ?? (0, 0)
            entry.count += 1
            entry.bytes += asset.fileSize
            counters[key] = entry
        }

        let folders = counters
            .map { SourceFolder(path: $0.key, assetCount: $0.value.count, totalBytes: $0.value.bytes) }
            .sorted { lhs, rhs in
                if lhs.path.isEmpty != rhs.path.isEmpty { return lhs.path.isEmpty }
                return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
            }

        let previous = selectedSourceFolderPaths
        let knownBefore = Set(sourceFolders.map { $0.path })
        sourceFolders = folders

        if !sourceFilterTouched || knownBefore.isEmpty {
            selectedSourceFolderPaths = Set(folders.map { $0.path })
        } else {
            let available = Set(folders.map { $0.path })
            var next = previous.intersection(available)
            for folder in folders where !knownBefore.contains(folder.path) {
                next.insert(folder.path)
            }
            selectedSourceFolderPaths = next
        }
    }

    // MARK: - 派生数据

    var isEmpty: Bool { sessions.isEmpty }

    /// 全部素材（跨场次展平）。带缓存：勾选切换只失效不发散重算，
    /// 避免一次点击触发多次 flatMap 分配造成焦点框延迟。
    var allAssets: [MediaAsset] {
        if let cached = allAssetsCache { return cached }
        let flattened = sessions.flatMap { $0.assets }
        allAssetsCache = flattened
        return flattened
    }

    var selectedSession: ShootingSession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }

    /// 主内容区素材来源：选中某场次时只显示该场次（并按来源文件夹筛选），否则显示全部
    var displayedAssets: [MediaAsset] {
        if let cached = displayedAssetsCache { return cached }
        let computed: [MediaAsset]
        if let session = selectedSession {
            let assets = session.assets.filter { isVisibleBySourceFolder($0) }
            computed = assets.sorted(by: SessionClassifier.assetOrder)
        } else {
            computed = visibleAssets.sorted(by: SessionClassifier.assetOrder)
        }
        displayedAssetsCache = computed
        return computed
    }

    var selectedAssets: [MediaAsset] { allAssets.filter { $0.isSelected } }

    var selectedCount: Int { selectedAssets.count }

    var selectedBytes: Int64 { selectedAssets.reduce(0) { $0 + $1.fileSize } }

    var totalCount: Int { allAssets.count }

    var totalBytes: Int64 { allAssets.reduce(0) { $0 + $1.fileSize } }

    var totalDuration: TimeInterval {
        allAssets.reduce(0) { $0 + ($1.isVideo ? ($1.duration ?? 0) : 0) }
    }

    var selectedKindCounts: [(kind: MediaKind, count: Int)] {
        let counts = selectedAssets.groupedByKind()
        return MediaKind.allCases.compactMap { kind in
            guard let items = counts[kind], !items.isEmpty else { return nil }
            return (kind, items.count)
        }
    }

    /// 已选素材涉及的格式种类数（用于格式子文件夹策略判定）
    var selectedKindCount: Int { selectedKindCounts.count }

    var isAllSelected: Bool {
        let total = totalCount
        return total > 0 && selectedCount == total
    }

    var isPartiallySelected: Bool {
        selectedCount > 0 && selectedCount < totalCount
    }

    var canSplitSelectedSession: Bool {
        guard let session = selectedSession else { return false }
        let insideSelected = session.assets.filter { $0.isSelected }.count
        return insideSelected > 0 && insideSelected < session.assets.count
    }

    var selectedSessionCountForMerge: Int {
        sessions.filter { $0.selectionState != .none }.count
    }

    var canMerge: Bool { selectedSessionCountForMerge >= 2 }

    var summaryText: String {
        guard !sessions.isEmpty else { return "未扫描到素材" }
        var parts: [String] = []
        parts.append("\(sessions.count) 个场次")
        parts.append("\(totalCount) 个素材")
        parts.append(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
        return parts.joined(separator: " · ")
    }

    var selectionSummaryText: String {
        guard selectedCount > 0 else { return "未选择素材" }
        var parts: [String] = ["已选 \(selectedCount) 个素材"]
        parts.append(ByteCountFormatter.string(fromByteCount: selectedBytes, countStyle: .file))
        if selectedKindCount > 1 {
            parts.append("\(selectedKindCount) 种格式")
        } else if let first = selectedKindCounts.first {
            parts.append(first.kind.displayName)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 装载

    /// 装载扫描结果并按当前间隔阈值分类
    func load(result: ScanResult, selectAllByDefault: Bool = true) {
        volumeID = result.volumeID
        volumeName = result.volumeName
        lastScanAt = result.finishedAt
        unreadablePaths = result.unreadablePaths

        var assets = result.assets
        if !selectAllByDefault {
            for index in assets.indices { assets[index].isSelected = false }
        }

        let classified = env.sessionClassifier.classify(assets: assets,
                                                        gapSeconds: env.settings.sessionGapSeconds,
                                                        volumeID: result.volumeID)
        sessions = synonymize(classified)
        sourceFilterTouched = false
        refreshSourceFolders()
        selectedSessionID = sessions.first?.id
        editingSessionID = nil
    }

    func load(assets: [MediaAsset], volumeID: String, volumeName: String) {
        self.volumeID = volumeID
        self.volumeName = volumeName
        lastScanAt = Date()
        let classified = env.sessionClassifier.classify(assets: assets,
                                                        gapSeconds: env.settings.sessionGapSeconds,
                                                        volumeID: volumeID)
        sessions = synonymize(classified)
        sourceFilterTouched = false
        refreshSourceFolders()
        selectedSessionID = sessions.first?.id
        editingSessionID = nil
    }

    func clear() {
        sessions = []
        sourceFolders = []
        selectedSourceFolderPaths = []
        sourceFilterTouched = false
        selectedSessionID = nil
        editingSessionID = nil
        renameDraft = ""
        volumeID = nil
        volumeName = ""
        lastScanAt = nil
        unreadablePaths = []
    }

    /// 按当前间隔阈值重新分类（保留用户已改名的场次）
    func reclassify(gapSeconds: TimeInterval? = nil) {
        guard !sessions.isEmpty else { return }
        let gap = gapSeconds ?? env.settings.sessionGapSeconds
        let rebuilt = env.sessionClassifier.applyGapThreshold(sessions, gapSeconds: gap)
        sessions = synonymize(rebuilt)
        if let id = selectedSessionID, !sessions.contains(where: { $0.id == id }) {
            selectedSessionID = sessions.first?.id
        }
    }

    private func synonymize(_ input: [ShootingSession]) -> [ShootingSession] {
        var result = input
        for index in result.indices {
            for assetIndex in result[index].assets.indices {
                result[index].assets[assetIndex].isSelected = result[index].assets[assetIndex].isSelected
            }
            result[index].isSelected = !result[index].assets.isEmpty
                && result[index].assets.allSatisfy { $0.isSelected }
        }
        return result
    }

    // MARK: - 勾选

    func setSelected(assetIDs ids: Set<String>, selected: Bool) {
        guard !ids.isEmpty else { return }
        for sessionIndex in sessions.indices {
            var changed = false
            for assetIndex in sessions[sessionIndex].assets.indices
            where ids.contains(sessions[sessionIndex].assets[assetIndex].id) {
                sessions[sessionIndex].assets[assetIndex].isSelected = selected
                changed = true
            }
            if changed {
                sessions[sessionIndex].isSelected = !sessions[sessionIndex].assets.isEmpty
                    && sessions[sessionIndex].assets.allSatisfy { $0.isSelected }
            }
        }
    }

    func toggleAsset(_ assetID: String) {
        for sessionIndex in sessions.indices {
            guard let assetIndex = sessions[sessionIndex].assets.firstIndex(where: { $0.id == assetID })
            else { continue }
            sessions[sessionIndex].assets[assetIndex].isSelected.toggle()
            sessions[sessionIndex].isSelected = !sessions[sessionIndex].assets.isEmpty
                && sessions[sessionIndex].assets.allSatisfy { $0.isSelected }
            return
        }
    }

    /// 场次级三态勾选：全选 / 部分选 → 全选；全选 → 全不选（仅作用于当前来源文件夹筛选下的素材）
    func toggleSession(_ sessionID: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let targets = sessions[index].assets.filter { isVisibleBySourceFolder($0) }
        guard !targets.isEmpty else { return }
        let target = !(targets.allSatisfy { $0.isSelected })
        setSelected(assetIDs: Set(targets.map { $0.id }), selected: target)
    }

    func setSession(_ sessionID: UUID, selected: Bool) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let targets = sessions[index].assets.filter { isVisibleBySourceFolder($0) }
        guard !targets.isEmpty else { return }
        setSelected(assetIDs: Set(targets.map { $0.id }), selected: selected)
    }

    func selectAll(_ selected: Bool, inSessionOnly: Bool = false) {
        if inSessionOnly, let session = selectedSession {
            let targets = session.assets.filter { isVisibleBySourceFolder($0) }
            setSelected(assetIDs: Set(targets.map { $0.id }), selected: selected)
        } else {
            setSelected(assetIDs: Set(allAssets.map { $0.id }), selected: selected)
        }
    }

    func invertSelection() {
        let ids = Set(allAssets.filter { !$0.isSelected }.map { $0.id })
        let clearing = Set(allAssets.filter { $0.isSelected }.map { $0.id })
        setSelected(assetIDs: clearing, selected: false)
        setSelected(assetIDs: ids, selected: true)
    }

    func select(_ assetID: String) {
        setSelected(assetIDs: [assetID], selected: true)
    }

    // MARK: - 场次操作

    func rename(_ sessionID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            editingSessionID = nil
            return
        }
        sessions = env.sessionClassifier.rename(sessions, sessionID: sessionID, to: trimmed)
        editingSessionID = nil
        renameDraft = ""
    }

    func beginRename(_ sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        editingSessionID = sessionID
        renameDraft = session.name
    }

    func cancelRename() {
        editingSessionID = nil
        renameDraft = ""
    }

    /// 合并所有「非全不选」的场次
    func mergeSelectedSessions() {
        let ids = Set(sessions.filter { $0.selectionState != .none }.map { $0.id })
        guard ids.count >= 2 else { return }
        sessions = synonymize(env.sessionClassifier.merge(sessions, merging: ids))
        selectedSessionID = sessions.first?.id
    }

    /// 把当前场次中已勾选的素材拆成新场次
    func splitBySelectedAssets() {
        guard let session = selectedSession else { return }
        let ids = Set(session.assets.filter { $0.isSelected }.map { $0.id })
        guard !ids.isEmpty, ids.count < session.assets.count else { return }
        let pieces = env.sessionClassifier.split(session, movingAssetIDs: ids)
        guard pieces.count == 2 else { return }

        var result: [ShootingSession] = []
        for item in sessions.sorted(by: SessionClassifier.sessionOrder) {
            if item.id == session.id {
                result.append(contentsOf: pieces)
            } else {
                result.append(item)
            }
        }
        sessions = synonymize(env.sessionClassifier.resequence(result))
        selectedSessionID = session.id
    }

    /// 以某素材为界拆成两段（index 为右侧起点的素材序号）
    func splitSession(_ sessionID: UUID, atAssetIndex index: Int) {
        sessions = synonymize(env.sessionClassifier.split(sessions, sessionID: sessionID, atIndex: index))
    }

    func moveSessions(fromOffsets: IndexSet, toOffset: Int) {
        guard let from = fromOffsets.first else { return }
        var ordered = sessions.sorted(by: SessionClassifier.sessionOrder)
        let moving = ordered.remove(at: from)
        let target = min(max(0, toOffset > from ? toOffset - 1 : toOffset), ordered.count)
        ordered.insert(moving, at: target)
        sessions = env.sessionClassifier.resequence(ordered)
    }

    func moveSessions(orderedIDs: [UUID]) {
        sessions = env.sessionClassifier.reorder(sessions, byOrderedIDs: orderedIDs)
    }

    func shiftSession(_ sessionID: UUID, by delta: Int) {
        var ordered = sessions.sorted(by: SessionClassifier.sessionOrder)
        guard let index = ordered.firstIndex(where: { $0.id == sessionID }) else { return }
        let target = index + delta
        guard target >= 0, target < ordered.count else { return }
        let moving = ordered.remove(at: index)
        ordered.insert(moving, at: target)
        sessions = env.sessionClassifier.resequence(ordered)
    }

    // MARK: - 删除场次后的数据一致性

    /// 删除成功后同步内存状态：移除素材、刷新计数、选中态修正、空场次移除
    /// - Parameters:
    ///   - sessionID: 被删除素材所属场次
    ///   - deletedAssetIDs: 真正删除成功的素材 ID（等于素材绝对路径）
    /// - Returns: 实际移除的素材数量
    @discardableResult
    func applyDeletion(sessionID: UUID, deletedAssetIDs: Set<String>) -> Int {
        guard !deletedAssetIDs.isEmpty else { return 0 }

        var removedCount = 0
        var result: [ShootingSession] = []
        for item in sessions.sorted(by: SessionClassifier.sessionOrder) {
            guard item.id == sessionID else {
                result.append(item)
                continue
            }
            let remaining = item.assets.filter { !deletedAssetIDs.contains($0.id) }
            removedCount += item.assets.count - remaining.count
            // 场次内素材被删空时，场次本身也从列表移除
            if remaining.isEmpty { continue }
            var updated = item
            updated.assets = remaining
            updated.isSelected = remaining.allSatisfy { $0.isSelected }
            result.append(updated)
        }
        guard removedCount > 0 else { return 0 }

        sessions = synonymize(env.sessionClassifier.resequence(result))
        if let current = selectedSessionID, !sessions.contains(where: { $0.id == current }) {
            selectedSessionID = sessions.first?.id
        }
        if editingSessionID == sessionID { cancelRename() }
        refreshSourceFolders()
        normalizeSelectedSession()
        return removedCount
    }

    /// 主内容区可用的场次（保持 orderIndex 顺序）
    var orderedSessions: [ShootingSession] {
        sessions.sorted(by: SessionClassifier.sessionOrder)
    }

    // MARK: - 日志

    func log(_ message: String, level: LogLevel = .info) {
        env.logService.append(message, level: level)
    }
}
