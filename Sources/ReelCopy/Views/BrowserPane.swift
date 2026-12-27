//
//  BrowserPane.swift
//  ReelCopy（拓卡）
//
//  主内容区右侧：素材浏览。网格 / 列表双视图、格式筛选、排序、缩略图与勾选。
//  双击或回车打开放大预览（图片可缩放、视频可播放）。
//

import AppKit
import SwiftUI

struct BrowserPane: View {
    @ObservedObject var browser: BrowserViewModel
    @ObservedObject var sessions: SessionViewModel
    /// 打开放大预览
    var onOpenPreview: (MediaAsset) -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
        }
        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            browser.reloadThumbnails()
        }
        .onChange(of: browser.filterKind) { _ in browser.reloadThumbnails() }
        .onChange(of: browser.sortOrder) { _ in browser.reloadThumbnails() }
        .onChange(of: browser.showsOnlySelected) { _ in browser.reloadThumbnails() }
        .background(enterShortcut)
    }

    /// 回车打开预览：优先当前聚焦素材，否则第一个可见素材
    private var enterShortcut: some View {
        Button("") { openFocusedOrFirst() }
            .keyboardShortcut(.return, modifiers: [])
            .buttonStyle(PlainButtonStyle())
            .opacity(0)
            .frame(width: 0, height: 0)
    }

    private func openFocusedOrFirst() {
        let assets = browser.filteredAssets
        guard !assets.isEmpty else { return }
        if let focused = browser.focusedAsset {
            onOpenPreview(focused)
        } else if let first = assets.first {
            browser.focus(first)
            onOpenPreview(first)
        }
    }

    // MARK: - 工具栏

    private var toolbar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                TriStateCheckbox(state: visibleSelectionState) {
                    browser.selectAllVisible()
                }
                Text(browser.selectedSummaryText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer(minLength: 8)

                // 操作提示：放在上排（下排留给筛选、排序、「仅看已选」与右侧计数），
                // 单行不换行，窗口变窄时整体省略中间尾部，不挤压其它控件
                Text("单击聚焦 · 空格预览 · ⌘单击勾选 · 双击放大")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // 提示文案优先占满自身理想宽度（不压缩），左侧 Spacer 先让位；
                    // 窗口过窄时才按 tail 截断，下排「仅看已选」与右侧计数不受影响
                    .layoutPriority(1)
                    .help("打开快速预览（也可选中素材后按空格）· 单击素材只聚焦不勾选 · ⌘单击勾选 · 双击放大")

                Picker("", selection: Binding(get: { browser.layout },
                                              set: { browser.layout = $0 })) {
                    ForEach(AssetLayout.allCases) { layout in
                        Image(systemName: layout.symbolName).tag(layout)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
                .frame(width: 92)
                .help("切换网格 / 列表视图")
            }

            HStack(spacing: 8) {
                Picker("", selection: Binding<MediaKind?>(get: { browser.filterKind },
                                                          set: { browser.filterKind = $0 })) {
                    Text("全部格式").tag(MediaKind?.none)
                    ForEach(MediaKind.allCases) { kind in
                        Text("\(kind.displayName)（\(browser.kindCounts[kind] ?? 0)）").tag(MediaKind?.some(kind))
                    }
                }
                .labelsHidden()
                .frame(width: 132)
                .help("按格式筛选")

                Picker("", selection: Binding(get: { browser.sortOrder },
                                              set: { browser.sortOrder = $0 })) {
                    ForEach(AssetSortOrder.allCases, id: \.self) { order in
                        Text(order.title).tag(order)
                    }
                }
                .labelsHidden()
                .frame(width: 122)
                .help("排序方式")

                Toggle("仅看已选", isOn: Binding(get: { browser.showsOnlySelected },
                                                set: { browser.showsOnlySelected = $0 }))
                    .toggleStyle(CheckboxToggleStyle())
                    .font(.system(size: 11))

                Spacer(minLength: 0)

                Text(browser.filterSummaryText)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var content: some View {
        Group {
            if browser.isEmpty {
                EmptyStateView(symbolName: "photo.on.rectangle",
                               title: "没有素材",
                               message: browser.emptyHint,
                               actionTitle: nil,
                               action: nil)
            } else if browser.isGridLayout {
                gridView
            } else {
                listView
            }
        }
    }

    private var visibleSelectionState: ShootingSession.SelectionState {
        if browser.isAllVisibleSelected { return .all }
        if browser.isPartiallyVisibleSelected { return .partial }
        return .none
    }

    // MARK: - 网格

    private var gridView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // 11x：卡片高度随素材横竖比例自适应，列对齐改为 .top，避免同一行卡片上下错位
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 210), spacing: 10, alignment: .top)],
                          alignment: .leading,
                          spacing: 10) {
                    ForEach(browser.filteredAssets) { asset in
                        AssetCell(asset: asset,
                              thumbnail: browser.thumbnail(for: asset),
                              failureText: browser.thumbnailError(for: asset),
                              isLoading: browser.isLoadingThumbnail(for: asset),
                              isSelected: browser.isSelected(asset),
                              isFocused: browser.focusedAssetID == asset.id,
                              onClick: { command in
                                  handleClick(asset, command: command)
                              },
                              onToggle: { toggleSelection(asset) },
                              onOpen: { open(asset) },
                                  onEnsureThumbnail: {
                                      browser.ensureThumbnail(for: asset,
                                                              maxPixelSize: BrowserViewModel.gridThumbnailSize)
                                  })
                        .id(asset.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: browser.scrollTargetID) { target in
                scrollList(to: target, proxy: proxy)
            }
        }
    }

    // MARK: - 列表

    private var listView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(browser.filteredAssets) { asset in
                        AssetListRow(asset: asset,
                                 thumbnail: browser.thumbnail(for: asset),
                                 failureText: browser.thumbnailError(for: asset),
                                 isSelected: browser.isSelected(asset),
                                 isFocused: browser.focusedAssetID == asset.id,
                                 onClick: { command in
                                     handleClick(asset, command: command)
                                 },
                                 onToggle: { toggleSelection(asset) },
                                 onOpen: { open(asset) },
                                     onEnsureThumbnail: {
                                         browser.ensureThumbnail(for: asset,
                                                                 maxPixelSize: BrowserViewModel.listThumbnailSize)
                                     })
                            .id(asset.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: browser.scrollTargetID) { target in
                scrollList(to: target, proxy: proxy)
            }
        }
    }

    /// 退出预览后把右侧列表滚到刚才预览的素材，并保持可见（消费一次即清空请求）
    private func scrollList(to target: String?, proxy: ScrollViewProxy) {
        guard let target else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            proxy.scrollTo(target, anchor: .center)
        }
        QuickLookLog.append("右侧列表已滚动到「\(target)」")
        DispatchQueue.main.async {
            browser.consumeScrollTarget()
        }
    }

    // MARK: - 点击语义

    /// 单击：只设「聚焦」（空格预览的锚点），不改变勾选；⌘ 单击：切换勾选（与访达一致）
    private func handleClick(_ asset: MediaAsset, command: Bool) {
        if command {
            toggleSelection(asset)
            return
        }
        // 点击时刻打点：focus 内会测量「点击→焦点态写入/主线程空闲」耗时（10x_07）
        browser.markClickForLatency()
        browser.focus(asset)
        QuickLookLog.append("单击 → 聚焦「\(asset.fileName)」（不改变勾选，已选 \(sessions.selectedCount) 个）")
    }

    /// 独立勾选入口：网格复选框、⌘ 单击、右键菜单都走这里
    private func toggleSelection(_ asset: MediaAsset) {
        let before = browser.isSelected(asset)
        browser.toggle(asset)
        QuickLookLog.append("勾选切换 → \(before ? "取消勾选" : "勾选")「\(asset.fileName)」，已选 \(sessions.selectedCount) 个")
    }

    private func open(_ asset: MediaAsset) {
        browser.focus(asset)
        onOpenPreview(asset)
    }
}

// MARK: - 缩略图视图

struct AssetThumbnailView: View {
    var asset: MediaAsset
    var image: NSImage?
    var failureText: String?
    var isLoading: Bool = false
    var size: CGFloat = 96
    /// 列表行：固定成方形框，保证每行高度一致（图片依旧等比完整显示）
    var uniformBox: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .underPageBackgroundColor))

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    // 11x：等比缩放并完整显示，绝不裁切主体（原为 .fill + 固定横屏框，竖图被裁）
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                placeholder
            }
        }
        .frame(width: boxSize.width, height: boxSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .bottomTrailing) { durationBadge }
        .overlay(alignment: .topTrailing) { failureBadge }
    }

    /// 缩略图框尺寸：按素材自身的横竖比例决定高度（竖图撑高、横图压扁），
    /// 比例夹在 0.62…1.78 之间，避免极端细条；未知比例回退 4:3。
    private var boxSize: CGSize {
        if uniformBox {
            return CGSize(width: size, height: size)
        }
        let aspect = min(max(asset.displayAspectRatio, 0.62), 1.78)
        return CGSize(width: size, height: (size / aspect).rounded())
    }

    private var placeholder: some View {
        VStack(spacing: 3) {
            Image(systemName: asset.kind.symbolName)
                .font(.system(size: size > 60 ? 20 : 13, weight: .light))
                .foregroundColor(.secondary)
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
            }
        }
    }

    @ViewBuilder
    private var durationBadge: some View {
        if asset.kind == .video, let durationText = asset.durationText {
            Text(durationText)
                .font(.system(size: size > 60 ? 10 : 8, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.black.opacity(0.62))
                )
                .padding(3)
        }
    }

    @ViewBuilder
    private var failureBadge: some View {
        if let failureText, size > 60 {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9))
                .foregroundColor(.orange)
                .shadow(radius: 1)
                .padding(3)
                .help("缩略图生成失败：\(failureText)")
        }
    }
}

// MARK: - 12x 点击时延标定

/// 12x：记录「鼠标左键抬起」的宿主时钟时刻，供点击回调计算「抬起 → 回调」的手势裁决耗时。
/// 只做只读打点，不影响任何交互行为。
enum ClickTiming {
    static var lastMouseUp: TimeInterval = 0
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        _ = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { event in
            lastMouseUp = event.timestamp
            return event
        }
    }
}

// MARK: - 单击 / ⌘ 单击 / 双击

/// 一个单元格内统一的点击识别：
/// - 单击：`onClick(false)` → 只设聚焦，不改变勾选
/// - ⌘ 单击：`onClick(true)` → 切换勾选（与访达一致）
/// - 双击：`onOpen()` → 打开放大预览
/// 12x：单击延迟的根因是「单击 / 双击」两个 SwiftUI 点击识别器共存。
/// 挂了 `onTapGesture(count: 2)` 后，系统必须等第二个点击超时（NSEvent.doubleClickInterval
/// ≈ 500 ms）才能判定这是单击，界面再开始重绘，导致「点一下要等半秒才高亮」。
/// 修复：只保留单个 `onTapGesture`（无竞争识别器，点击立即回调），
/// 双击改为在单击回调里自己按「同一单元格 + 双击间隔内二次点击」判定，
/// 这样单击是即时的，双击预览仍可用（与访达一致：第一下先选中，第二下才打开）。
private struct AssetClickModifier: ViewModifier {
    var assetID: String
    var onClick: (Bool) -> Void
    var onOpen: () -> Void

    @State private var lastTapAssetID: String = ""
    @State private var lastTapUptime: TimeInterval = 0

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture {
                let now = ProcessInfo.processInfo.systemUptime
                let commandDown = NSEvent.modifierFlags.contains(.command)

                // 同一单元格、双击间隔内的第二次点击 → 视为双击，打开放大预览
                if lastTapAssetID == assetID, now - lastTapUptime < NSEvent.doubleClickInterval {
                    lastTapAssetID = ""
                    lastTapUptime = 0
                    onOpen()
                    return
                }

                lastTapAssetID = assetID
                lastTapUptime = now

                // 12x：把「鼠标抬起 → 单击回调」的真实延迟写进日志，用于量化手势裁决耗时
                ClickTiming.install()
                if ClickTiming.lastMouseUp > 0 {
                    let gestureMS = (now - ClickTiming.lastMouseUp) * 1000
                    QuickLookLog.append(String(format: "点击回调：鼠标抬起 → 单击回调 %.2f ms", gestureMS))
                }
                onClick(commandDown)
            }
    }
}

// MARK: - 网格单元

struct AssetCell: View {
    var asset: MediaAsset
    var thumbnail: NSImage?
    var failureText: String?
    var isLoading: Bool = false
    var isSelected: Bool
    var isFocused: Bool = false
    /// 单击（参数表示是否按住 ⌘）
    var onClick: (Bool) -> Void
    /// 左上角复选框：独立勾选入口
    var onToggle: () -> Void
    var onOpen: () -> Void
    var onEnsureThumbnail: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                AssetThumbnailView(asset: asset,
                                   image: thumbnail,
                                   failureText: failureText,
                                   isLoading: isLoading,
                                   size: 150)

                selectionCheckbox
            }

            Text(asset.fileName)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 4) {
                KindBadge(kind: asset.kind, compact: true)
                Text(asset.formattedFileSize)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(backgroundFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(borderColor, lineWidth: borderWidth)
        )
        // 11x：命中区扩到整张卡片（含 padding 与右侧信息区的空白），
        // 原来只有缩略图 / 文件名 / 底部信息行三处挂了手势，卡片右侧空白点击无反应。
        // 复选框是独立 Button，命中优先级高于外层手势，仍只切换勾选、不触发聚焦。
        .contentShape(Rectangle())
        .modifier(AssetClickModifier(assetID: asset.id, onClick: onClick, onOpen: onOpen))
        .onAppear(perform: onEnsureThumbnail)
        .contextMenu {
            Button("放大预览") { onOpen() }
            Button(isSelected ? "取消勾选" : "勾选") { onToggle() }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([asset.url])
            }
        }
        .help("\(asset.displayName)\n\(asset.detailSummary)\n单击聚焦（聚焦后按空格预览）· ⌘ 单击勾选 · 双击放大预览")
    }

    /// 左上角复选框：点击直接切换勾选，不影响聚焦
    private var selectionCheckbox: some View {
        Button(action: onToggle) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(isSelected ? .accentColor : .white)
                .shadow(color: Color.black.opacity(0.55), radius: 1.5)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .padding(3)
        .help(isSelected ? "取消勾选" : "勾选（也可 ⌘ 单击素材）")
        .accessibilityLabel(isSelected ? "取消勾选" : "勾选")
        .accessibilityIdentifier("assetCheckbox_\(asset.fileName)")
    }

    private var backgroundFill: Color {
        if isSelected { return Color.accentColor.opacity(0.12) }
        return Color(nsColor: .controlBackgroundColor)
    }

    /// 聚焦 = 描边高亮（更醒目）；勾选 = 复选框 + 淡色底，两者可同时出现且不冲突
    private var borderColor: Color {
        if isFocused { return Color.accentColor }
        if isSelected { return Color.accentColor.opacity(0.5) }
        return Color.secondary.opacity(0.14)
    }

    private var borderWidth: CGFloat {
        if isFocused { return 2 }
        return 1
    }
}

// MARK: - 列表行

struct AssetListRow: View {
    var asset: MediaAsset
    var thumbnail: NSImage?
    var failureText: String?
    var isSelected: Bool
    var isFocused: Bool = false
    /// 单击（参数表示是否按住 ⌘）
    var onClick: (Bool) -> Void
    /// 左侧复选框：独立勾选入口
    var onToggle: () -> Void
    var onOpen: () -> Void
    var onEnsureThumbnail: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TriStateCheckbox(state: isSelected ? .all : .none, action: onToggle)
                .accessibilityIdentifier("assetCheckbox_\(asset.fileName)")

            AssetThumbnailView(asset: asset,
                               image: thumbnail,
                               failureText: failureText,
                               size: 46,
                               uniformBox: true)

            VStack(alignment: .leading, spacing: 2) {
                Text(asset.fileName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    KindBadge(kind: asset.kind, compact: true)
                    Text(asset.formattedFileSize)
                    if !asset.resolutionText.isEmpty { Text(asset.resolutionText) }
                    if let durationText = asset.durationText, !durationText.isEmpty { Text(durationText) }
                }
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text(asset.formattedCaptureDate)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(isFocused ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        // 11x：整行都是命中区（含右侧空白与时间列），单击只聚焦不勾选
        .contentShape(Rectangle())
        .modifier(AssetClickModifier(assetID: asset.id, onClick: onClick, onOpen: onOpen))
        .onAppear(perform: onEnsureThumbnail)
        .contextMenu {
            Button("放大预览") { onOpen() }
            Button(isSelected ? "取消勾选" : "勾选") { onToggle() }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([asset.url])
            }
        }
        .help("\(asset.displayName)\n单击聚焦（聚焦后按空格预览）· ⌘ 单击勾选 · 双击放大预览")
    }
}
