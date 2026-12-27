//
//  BrowserViewModel.swift
//  ReelCopy（拓卡）
//
//  素材浏览：网格 / 列表双视图、格式筛选、排序、缩略图异步加载与三态勾选。
//

import AppKit
import Combine
import Foundation

/// 素材排序方式
enum AssetSortOrder: String, CaseIterable, Identifiable, Hashable {
    case captureTime
    case fileName
    case fileSize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .captureTime: return "按拍摄时间"
        case .fileName: return "按文件名"
        case .fileSize: return "按文件大小"
        }
    }
}

@MainActor
final class BrowserViewModel: ObservableObject {

    /// 网格单元格缩略图的显示尺寸（点），与 BrowserPane 的 AssetThumbnailView(size: 150) 对应
    static let gridThumbnailPointSize: CGFloat = 150
    /// 列表行缩略图的显示尺寸（点），与 AssetThumbnailView(size: 46) 对应
    static let listThumbnailPointSize: CGFloat = 46

    /// 网格缩略图解码像素长边：按 Retina backingScale 换算并留 2 倍余量，
    /// 保证 150pt 单元格在 2x 屏上拿到约 600px 的源图，不再用 320px 小图放大。
    static var gridThumbnailSize: CGFloat {
        ThumbnailService.retinaPixelSize(forPointSize: gridThumbnailPointSize)
    }

    /// 列表行缩略图解码像素长边
    static var listThumbnailSize: CGFloat {
        ThumbnailService.retinaPixelSize(forPointSize: listThumbnailPointSize)
    }

    private let env: AppEnvironment
    private let sessions: SessionViewModel

    @Published var filterKind: MediaKind? {
        didSet { filteredCache = nil }
    }
    @Published var sortOrder: AssetSortOrder = .captureTime {
        didSet { filteredCache = nil }
    }
    @Published var showsOnlySelected: Bool = false {
        didSet { filteredCache = nil }
    }
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    /// 生成失败的素材 → 可读原因（界面上以图标 + 提示说明，不再静默占位）
    @Published private(set) var thumbnailErrors: [String: String] = [:]
    @Published private(set) var loadingThumbnailIDs: Set<String> = []
    @Published private(set) var isLoadingThumbnails = false

    /// 每个素材独立任务，滚动进出不会互相干扰
    private var assetTasks: [String: Task<Void, Never>] = [:]
    /// 当前正在并发生成的素材数
    private var runningCount = 0
    private let maxConcurrent = 4

    init(env: AppEnvironment, sessions: SessionViewModel) {
        self.env = env
        self.sessions = sessions
    }

    // MARK: - 布局

    var layout: AssetLayout {
        get { env.assetLayout }
        set { env.assetLayout = newValue }
    }

    var isGridLayout: Bool { env.assetLayout == .grid }

    // MARK: - 数据

    var allDisplayedAssets: [MediaAsset] { sessions.displayedAssets }

    /// 列表缓存键：筛选条件 + 场次数据版本。点击/聚焦不改变键，因此不会被重算。
    private struct FilterCacheKey: Equatable {
        var kind: MediaKind?
        var sort: AssetSortOrder
        var onlySelected: Bool
        var dataVersion: Int
    }

    private var filteredCache: (key: FilterCacheKey, assets: [MediaAsset])?

    /// 可见素材列表。命中缓存直接返回，避免每次点击（focusedAssetID 变化导致 body 重算）
    /// 都重新过滤 + 排序整份列表，把选中态与焦点跳转的开销压到 O(1)。
    var filteredAssets: [MediaAsset] {
        let key = FilterCacheKey(kind: filterKind,
                                 sort: sortOrder,
                                 onlySelected: showsOnlySelected,
                                 dataVersion: sessions.dataVersion)
        if let cached = filteredCache, cached.key == key { return cached.assets }
        let computed = computeFilteredAssets()
        filteredCache = (key, computed)
        return computed
    }

    private func computeFilteredAssets() -> [MediaAsset] {
        var result = sessions.displayedAssets
        if let kind = filterKind {
            result = result.filter { $0.kind == kind }
        }
        if showsOnlySelected {
            result = result.filter { $0.isSelected }
        }
        switch sortOrder {
        case .captureTime:
            result.sort { $0.captureDate < $1.captureDate }
        case .fileName:
            result.sort { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        case .fileSize:
            result.sort { $0.fileSize > $1.fileSize }
        }
        return result
    }

    var kindCounts: [MediaKind: Int] {
        var result: [MediaKind: Int] = [:]
        for asset in sessions.displayedAssets {
            result[asset.kind, default: 0] += 1
        }
        return result
    }

    var filterSummaryText: String {
        guard let kind = filterKind else { return "全部格式 · \(filteredAssets.count) 个" }
        return "\(kind.displayName) · \(filteredAssets.count) 个"
    }

    var isEmpty: Bool { filteredAssets.isEmpty }

    var emptyHint: String {
        if sessions.displayedAssets.isEmpty { return "该场次下没有素材" }
        if showsOnlySelected { return "该场次没有勾选的素材" }
        if let kind = filterKind { return "该场次没有 \(kind.displayName) 素材" }
        return "没有匹配的素材"
    }

    var selectedSummaryText: String {
        let assets = sessions.selectedAssets
        guard !assets.isEmpty else { return "尚未勾选素材" }
        let size = ByteCountFormatter.string(fromByteCount: assets.totalBytes, countStyle: .file)
        return "已选 \(assets.count) 个 · \(size)"
    }

    // MARK: - 聚焦格（空格快速预览的锚点）

    /// 当前键盘聚焦的素材：与勾选区分，勾选用于拷贝，聚焦只作为预览锚点
    @Published var focusedAssetID: String?

    /// 当前聚焦素材（不在可见范围内时视为无聚焦）
    var focusedAsset: MediaAsset? {
        guard let focusedAssetID else { return nil }
        return filteredAssets.first { $0.id == focusedAssetID }
    }

    /// 空格快速预览的目标素材：优先聚焦素材，其次第一个可见素材
    var quickLookTarget: MediaAsset? {
        focusedAsset ?? filteredAssets.first
    }

    /// 预览关闭后需要滚动到的素材（右侧列表据此滚到该格并保持可见），消费后清空
    @Published private(set) var scrollTargetID: String?

    /// 点击 → 焦点态落地耗时（毫秒），供 10x_07 证据采集
    private(set) var lastFocusLatencyMS: Double = 0
    private var clickStamp: CFAbsoluteTime?

    /// 记下点击时刻，用于测量焦点框出现耗时
    func markClickForLatency() {
        clickStamp = CFAbsoluteTimeGetCurrent()
    }

    /// 设置聚焦素材（点击、双击打开预览、关闭预览回位都走这里）
    func focus(_ asset: MediaAsset) {
        focusedAssetID = asset.id
        recordFocusLatency()
    }

    func focus(assetID: String) {
        focusedAssetID = assetID
        recordFocusLatency()
    }

    private func recordFocusLatency() {
        guard let stamp = clickStamp else { return }
        clickStamp = nil
        let ms = (CFAbsoluteTimeGetCurrent() - stamp) * 1000
        lastFocusLatencyMS = ms
        let count = filteredAssets.count
        QuickLookLog.append(String(format: "点击→焦点态写入 %.2f ms（列表 %d 项，命中缓存）", ms, count))
        // 下一个主线程轮次若已到达，说明点击未阻塞主线程
        DispatchQueue.main.async {
            let idle = (CFAbsoluteTimeGetCurrent() - stamp) * 1000
            QuickLookLog.append(String(format: "点击→主线程空闲 %.2f ms", idle))
        }
        // 诊断模式：量一次「未缓存重算整份列表」的成本，作为修复前每次点击都要付的代价
        if ProcessInfo.processInfo.environment["REELCOPY_DIAG"] == "1" {
            let begin = CFAbsoluteTimeGetCurrent()
            let recomputed = computeFilteredAssets()
            let cost = (CFAbsoluteTimeGetCurrent() - begin) * 1000
            QuickLookLog.append(String(format: "对照：未缓存重算列表 %.2f ms（%d 项）", cost, recomputed.count))
        }
    }

    /// 请求把某个素材滚动到列表可见位置（退出预览后调用）
    func requestScrollTo(assetID: String) {
        scrollTargetID = assetID
    }

    /// 消费滚动请求（滚动完成后清空，避免重复触发）
    func consumeScrollTarget() {
        scrollTargetID = nil
    }

    /// 方向键移动聚焦：按当前可见顺序移动一格；尚无聚焦时落到第一个可见素材
    /// - Returns: 是否消费了这次按键（没有可见素材时不消费，交还给列表滚动）
    @discardableResult
    func focusStep(_ offset: Int) -> Bool {
        let assets = filteredAssets
        guard !assets.isEmpty else { return false }
        guard let currentID = focusedAssetID,
              let index = assets.firstIndex(where: { $0.id == currentID }) else {
            focusedAssetID = assets.first?.id
            return true
        }
        let target = min(max(index + offset, 0), assets.count - 1)
        focusedAssetID = assets[target].id
        return true
    }

    // MARK: - 勾选

    func thumbnail(for asset: MediaAsset) -> NSImage? {
        thumbnails[asset.id]
    }

    func thumbnailError(for asset: MediaAsset) -> String? {
        thumbnailErrors[asset.id]
    }

    func isLoadingThumbnail(for asset: MediaAsset) -> Bool {
        loadingThumbnailIDs.contains(asset.id)
    }

    func isSelected(_ asset: MediaAsset) -> Bool {
        asset.isSelected
    }

    func toggle(_ asset: MediaAsset) {
        sessions.toggleAsset(asset.id)
    }

    func selectAllVisible() {
        let ids = Set(filteredAssets.map { $0.id })
        let allSelected = filteredAssets.allSatisfy { $0.isSelected }
        sessions.setSelected(assetIDs: ids, selected: !allSelected)
    }

    var isAllVisibleSelected: Bool {
        let assets = filteredAssets
        return !assets.isEmpty && assets.allSatisfy { $0.isSelected }
    }

    var isPartiallyVisibleSelected: Bool {
        let assets = filteredAssets
        let count = assets.filter { $0.isSelected }.count
        return count > 0 && count < assets.count
    }

    // MARK: - 缩略图

    /// 单元格出现时按需加载（滚动进入即请求，已在内存则直接命中）
    func ensureThumbnail(for asset: MediaAsset, maxPixelSize: CGFloat = 0) {
        guard env.settings.enableThumbnails else { return }
        // 0 表示按当前布局自动选择解码级别（网格 / 列表）
        let pixelSize = maxPixelSize > 0 ? maxPixelSize : Self.gridThumbnailSize
        if thumbnails[asset.id] != nil { return }
        if thumbnailErrors[asset.id] != nil { return }
        if assetTasks[asset.id] != nil { return }
        guard runningCount < maxConcurrent else {
            // 超出并发上限时排到下一轮
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                self?.ensureThumbnail(for: asset, maxPixelSize: pixelSize)
            }
            return
        }

        runningCount += 1
        loadingThumbnailIDs.insert(asset.id)
        let assetID = asset.id
        let url = asset.url
        let kind = asset.kind

        assetTasks[assetID] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.finishTask(for: assetID)
            }
            let started = Date()
            do {
                let image = try await env.thumbnailService.thumbnail(for: url,
                                                                     kind: kind,
                                                                     maxPixelSize: pixelSize)
                guard !Task.isCancelled else { return }
                self.thumbnails[assetID] = image
                self.thumbnailErrors[assetID] = nil
                Self.diag(String(format: "thumb ok %@ %dx%d %.0fms",
                                 url.lastPathComponent,
                                 Int(image.size.width),
                                 Int(image.size.height),
                                 Date().timeIntervalSince(started) * 1000))
            } catch let failure as ThumbnailFailure {
                guard !Task.isCancelled else { return }
                self.thumbnailErrors[assetID] = failure.reasonText
                Self.diag("thumb FAILED \(url.lastPathComponent): \(failure.reasonText)")
            } catch {
                guard !Task.isCancelled else { return }
                self.thumbnailErrors[assetID] = error.localizedDescription
                Self.diag("thumb FAILED \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    private func finishTask(for assetID: String) {
        assetTasks[assetID] = nil
        loadingThumbnailIDs.remove(assetID)
        runningCount = max(0, runningCount - 1)
    }

    /// 批量触发当前可见素材的缩略图生成（受限并发，逐张回填，已在内存的不重复生成）
    func reloadThumbnails(force: Bool = false) {
        guard env.settings.enableThumbnails else {
            clearThumbnails()
            return
        }
        if force {
            clearThumbnails()
        }
        let assets = filteredAssets
        guard !assets.isEmpty else {
            isLoadingThumbnails = false
            return
        }

        // 丢弃已不在当前视图内的任务
        let visibleIDs = Set(assets.map { $0.id })
        for (id, task) in assetTasks where !visibleIDs.contains(id) {
            task.cancel()
            assetTasks[id] = nil
            loadingThumbnailIDs.remove(id)
            runningCount = max(0, runningCount - 1)
        }

        isLoadingThumbnails = true
        for asset in assets {
            ensureThumbnail(for: asset)
        }
        // 全部命中缓存时会立即结束加载态
        isLoadingThumbnails = !assetTasks.isEmpty
    }

    func clearThumbnails() {
        for (_, task) in assetTasks { task.cancel() }
        assetTasks = [:]
        loadingThumbnailIDs = []
        runningCount = 0
        thumbnails = [:]
        thumbnailErrors = [:]
        isLoadingThumbnails = false
    }

    /// 弹出前的自占用释放：取消正在读盘的缩略图任务，但保留已渲染好的缩略图。
    /// 卸载时自身不留文件句柄；万一弹出失败，右侧也不会变成空白。
    func releaseFileHandlesForEject() {
        for (_, task) in assetTasks { task.cancel() }
        assetTasks = [:]
        loadingThumbnailIDs = []
        runningCount = 0
        isLoadingThumbnails = false
    }

    /// 卷被移除（安全弹出成功 / 物理拔出）后清空与该卷相关的全部浏览态：
    /// 缩略图、失败原因、加载中集合、焦点、滚动请求与筛选条件一并归零，
    /// 保证右侧不再残留任何指向已消失路径的引用（不会因文件不存在而报错）。
    func resetForVolumeRemoval() {
        for (_, task) in assetTasks { task.cancel() }
        assetTasks = [:]
        loadingThumbnailIDs = []
        runningCount = 0
        thumbnails = [:]
        thumbnailErrors = [:]
        isLoadingThumbnails = false
        focusedAssetID = nil
        scrollTargetID = nil
        showsOnlySelected = false
        filterKind = nil
        filteredCache = nil
    }

    /// 诊断输出（仅在 REELCOPY_DIAG=1 时打印），用于实测时核对缩略图真实生成情况
    nonisolated static func diag(_ message: String) {
        guard ProcessInfo.processInfo.environment["REELCOPY_DIAG"] == "1" else { return }
        FileHandle.standardError.write(Data("[RC-THUMB] \(message)\n".utf8))
    }

    // MARK: - 场次切换

    func handleSessionChange() {
        clearThumbnails()
        reloadThumbnails()
    }
}
