//
//  MediaPreviewView.swift
//  ReelCopy（拓卡）
//
//  素材放大预览浮层：图片可缩放 / 平移，视频可实际播放并拖拽进度，
//  支持左右切换上一个 / 下一个素材，底部展示文件名与元数据。
//

import AppKit
import AVFoundation
import AVKit
import SwiftUI

// MARK: - AVPlayerLayer 承载视图

struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: PlayerHostView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }

    final class PlayerHostView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer = CALayer()
            layer?.backgroundColor = NSColor.black.cgColor
            playerLayer.frame = bounds
            playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }
    }
}

// MARK: - 预览浮层

/// Quick Look 风格快速预览浮层：
/// 居中卡片 + 12pt 圆角 + 黑色半透明遮罩，毛玻璃工具栏显示文件名与序号，
/// 底部保留元数据信息条与视频进度条；图片可缩放平移。
struct MediaPreviewView: View {
    @ObservedObject var model: PreviewViewModel
    /// 勾选状态来源：预览里的勾选框直接读写当前素材的 isSelected，网格与底部计数同步刷新
    @ObservedObject var sessions: SessionViewModel
    var onClose: () -> Void

    @State private var magnificationBase: CGFloat = 1
    @State private var panBase: CGSize = .zero
    @State private var isScrubbing = false
    @State private var resumeAfterScrub = false
    @State private var keyMonitor: Any?

    private let cardCornerRadius: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 遮罩：点击空白处关闭（对齐 Quick Look）
                Color.black.opacity(0.75)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { closePreview(reason: "点击遮罩空白处") }

                card(in: geo.size)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear {
            installKeyMonitor()
            // 打开即播放视频（对齐 Quick Look）
            model.autoplayIfNeeded()
            QuickLookLog.append("预览打开：序号 \(model.counterText)「\(model.current?.fileName ?? "—")」"
                               + (model.current?.isVideo == true ? "（视频自动播放）" : ""))
        }
        .onDisappear { removeKeyMonitor() }
        .onExitCommand { closePreview(reason: "Esc") }
    }

    // MARK: 卡片

    private func card(in available: CGSize) -> some View {
        let width = max(min(available.width - 96, 1100), 520)
        let height = max(min(available.height - 96, 780), 400)
        return VStack(spacing: 0) {
            toolbar
            stage
            footer
        }
        .frame(width: width, height: height)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 28, y: 12)
    }

    // MARK: 毛玻璃工具栏

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: model.current?.kind.symbolName ?? "photo")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))

            selectionCheckbox

            Text(model.current?.fileName ?? "—")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.middle)

            if let kind = model.current?.kind {
                KindBadge(kind: kind, compact: true)
            }

            Spacer(minLength: 8)

            // 当前序号：如「3 / 88」
            Text(model.counterText)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.65))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.10)))

            if model.current?.isVideo != true {
                zoomControls
            }

            Button(action: { closePreview(reason: "点击关闭按钮") }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("关闭预览（空格或 Esc）")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(VisualEffectBackground(material: .headerView))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 1)
        }
    }

    /// 当前素材是否已勾选：每次渲染都从勾选集合实时取，切换素材后自动随当前素材刷新
    private var isCurrentSelected: Bool {
        guard let current = model.current else { return false }
        return sessions.selectedAssets.contains { $0.id == current.id }
    }

    /// 工具栏左侧勾选框（系统 checkbox 风格）：点击即切换当前素材的 isSelected
    private var selectionCheckbox: some View {
        Toggle(isOn: Binding(get: { isCurrentSelected },
                             set: { _ in toggleCurrentSelection() })) {
            Text(isCurrentSelected ? "已勾选" : "未勾选")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.78))
        }
        .toggleStyle(CheckboxToggleStyle())
        .fixedSize()
        .help(isCurrentSelected ? "取消勾选当前素材（也可 ⌘ 单击网格）" : "勾选当前素材（也可 ⌘ 单击网格）")
        .accessibilityLabel("勾选当前素材")
        .accessibilityIdentifier("previewSelectionCheckbox")
    }

    private func toggleCurrentSelection() {
        guard let current = model.current else { return }
        let before = isCurrentSelected
        sessions.toggleAsset(current.id)
        QuickLookLog.append("预览勾选框 → \(before ? "取消勾选" : "勾选")「\(current.fileName)」，已选 \(sessions.selectedAssets.count) 个")
    }

    private var zoomControls: some View {
        HStack(spacing: 6) {
            Button(action: { model.zoomOut(); syncBases() }) {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundColor(.white.opacity(0.85))
            .help("缩小（-）")

            Text(model.zoomPercentText)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 40)

            Button(action: { model.zoomIn(); syncBases() }) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundColor(.white.opacity(0.85))
            .help("放大（+）")

            Button(action: { resetToFit() }) {
                Text("适合窗口")
                    .font(.system(size: 10))
            }
            .buttonStyle(.plain)
            .foregroundColor(.white.opacity(0.6))
            .help("适应窗口（⌘0 或双击）")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    // MARK: 主展示区

    private var stage: some View {
        ZStack {
            Color.black

            if model.current?.isVideo == true {
                videoStage
            } else {
                imageStage
            }

            HStack(spacing: 0) {
                navButton(symbol: "chevron.left", enabled: model.canStepBackward, help: "上一个素材（← / ↑）") {
                    step(-1, keyName: "点击左侧按钮")
                }
                Spacer(minLength: 0)
                navButton(symbol: "chevron.right", enabled: model.canStepForward, help: "下一个素材（→ / ↓）") {
                    step(1, keyName: "点击右侧按钮")
                }
            }
            .padding(.horizontal, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var imageStage: some View {
        ZStack {
            if let image = model.image {
                GeometryReader { geo in
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .antialiased(true)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(model.zoom)
                        .offset(model.panOffset)
                        .gesture(magnificationGesture)
                        .gesture(panGesture)
                        .onTapGesture(count: 2) {
                            // 双击回到适应窗口（对齐 Quick Look）
                            resetToFit(reason: "双击")
                        }
                }
            } else if let error = model.imageError {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 22))
                        .foregroundColor(.orange)
                    Text("无法生成预览")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    private var videoStage: some View {
        ZStack {
            if let player = model.player {
                PlayerLayerView(player: player)
            } else {
                Text("播放器未就绪")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.6))
            }

            if let error = model.videoError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .padding(8)
                    .background(Color.black.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    private func navButton(symbol: String, enabled: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(enabled ? .white.opacity(0.9) : .white.opacity(0.18))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.black.opacity(enabled ? 0.45 : 0.2)))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }

    // MARK: 底栏（元数据信息条）

    private var footer: some View {
        VStack(spacing: 8) {
            if model.current?.isVideo == true {
                videoTransport
            }

            HStack(spacing: 14) {
                ForEach(Array(model.metadataItems.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 4) {
                        Text(item.0)
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.4))
                        Text(item.1)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.white.opacity(0.78))
                    }
                }
                Spacer(minLength: 8)
                Text("空格 / Esc 关闭 · ← → 切换素材 · + / - 缩放 · ⌘0 适应窗口")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.32))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(VisualEffectBackground(material: .headerView))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 1)
        }
    }

    private var videoTransport: some View {
        HStack(spacing: 10) {
            Button(action: { model.togglePlay() }) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.black)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.9)))
            }
            .buttonStyle(.plain)
            .help(model.isPlaying ? "暂停播放" : "继续播放")

            Text(PreviewViewModel.format(model.currentTime))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 42, alignment: .trailing)

            scrubBar

            Text(PreviewViewModel.format(model.duration))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 42, alignment: .leading)
        }
    }

    /// 可拖拽进度条：DragGesture 直接映射到播放时间，拖动期间暂停跟随，松手后按原状态恢复
    private var scrubBar: some View {
        GeometryReader { geo in
            let trackWidth = max(geo.size.width, 1)
            let progress = scrubProgress
            let knobSize: CGFloat = 11
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 4)
                Capsule()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: max(0, min(trackWidth, trackWidth * progress)), height: 4)
                Circle()
                    .fill(Color.white)
                    .frame(width: knobSize, height: knobSize)
                    .offset(x: max(0, min(trackWidth - knobSize, trackWidth * progress - knobSize / 2)))
                    .shadow(color: Color.black.opacity(0.4), radius: 1.5, y: 0.5)
            }
            .frame(width: trackWidth, height: 14)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isScrubbing {
                            resumeAfterScrub = model.isPlaying
                            isScrubbing = true
                        }
                        model.scrub(to: timeFor(x: value.location.x, width: trackWidth), resumeAfter: false)
                    }
                    .onEnded { value in
                        isScrubbing = false
                        model.scrub(to: timeFor(x: value.location.x, width: trackWidth),
                                    resumeAfter: resumeAfterScrub)
                    }
            )
            .help("拖拽调整播放进度")
        }
        .frame(height: 14)
    }

    private var scrubProgress: CGFloat {
        guard model.duration > 0.01 else { return 0 }
        return CGFloat(min(max(model.currentTime / model.duration, 0), 1))
    }

    private func timeFor(x: CGFloat, width: CGFloat) -> Double {
        guard model.duration > 0.01, width > 1 else { return 0 }
        let ratio = min(max(Double(x / width), 0), 1)
        return ratio * model.duration
    }

    // MARK: 手势

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let target = magnificationBase * value
                model.zoom = min(8, max(1, target))
                if model.zoom <= 1.001 { model.panOffset = .zero }
            }
            .onEnded { _ in
                magnificationBase = model.zoom
                if model.zoom <= 1.001 { model.panOffset = .zero }
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                guard model.canPan else { return }
                model.panOffset = CGSize(width: panBase.width + value.translation.width,
                                         height: panBase.height + value.translation.height)
            }
            .onEnded { _ in
                panBase = model.panOffset
            }
    }

    private func syncBases() {
        magnificationBase = model.zoom
        panBase = model.panOffset
    }

    // MARK: 动作

    private func closePreview(reason: String) {
        QuickLookLog.append("预览关闭（\(reason)）：停在 \(model.counterText)「\(model.current?.fileName ?? "—")」")
        onClose()
    }

    private func step(_ offset: Int, keyName: String) {
        let before = model.counterText
        model.step(offset)
        syncBases()
        guard model.counterText != before else { return }
        QuickLookLog.append("\(keyName) → 切换素材：\(model.counterText)「\(model.current?.fileName ?? "—")」")
        if model.current?.isVideo == true {
            model.autoplayIfNeeded()
            QuickLookLog.append("视频素材自动播放：\(model.current?.fileName ?? "—")")
        }
    }

    private func resetToFit(reason: String = "⌘0") {
        model.resetZoom()
        syncBases()
        QuickLookLog.append("\(reason) → 缩放回到适应窗口（\(model.zoomPercentText)）")
    }

    // MARK: 键盘

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            QuickLookLog.append("[diag] 预览收到按键 keyCode=\(event.keyCode) repeat=\(event.isARepeat) ts=\(String(format: "%.3f", event.timestamp))")

            // 同一次按键只处理一次：主界面也装了空格路由监听，重复处理会让预览开了又关
            guard QuickLookKeyGuard.claim(event, minInterval: 0.3) else { return nil }

            // ⌘0：回到适应窗口
            if event.keyCode == 29, modifiers.contains(.command) {
                resetToFit()
                return nil
            }

            switch event.keyCode {
            case 53: // Esc
                closePreview(reason: "Esc")
                return nil
            case 49: // 空格：关闭预览（对齐 Quick Look）
                guard modifiers.isEmpty else { return event }
                // 长按自动重复不算新的按下
                guard !event.isARepeat else { return nil }
                closePreview(reason: "空格")
                return nil
            case 123, 124, 125, 126:
                guard modifiers.isEmpty else { return event }
                // 一次按下只切换一项（长按自动重复不连续翻页）
                guard !event.isARepeat else { return nil }
                let (offset, keyName): (Int, String)
                switch event.keyCode {
                case 123: (offset, keyName) = (-1, "←")
                case 124: (offset, keyName) = (1, "→")
                case 126: (offset, keyName) = (-1, "↑")
                default: (offset, keyName) = (1, "↓")
                }
                step(offset, keyName: keyName)
                return nil
            case 24, 69: // + / 小键盘 +
                guard !modifiers.contains(.command) else { return event }
                guard model.current?.isVideo != true else { return nil }
                model.zoomIn()
                syncBases()
                QuickLookLog.append("+ → 放大到 \(model.zoomPercentText)")
                return nil
            case 27, 78: // - / 小键盘 -
                guard !modifiers.contains(.command) else { return event }
                guard model.current?.isVideo != true else { return nil }
                model.zoomOut()
                syncBases()
                QuickLookLog.append("- → 缩小到 \(model.zoomPercentText)")
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }
}
