//
//  PreviewViewModel.swift
//  ReelCopy（拓卡）
//
//  素材放大预览：图片高清解码 / 缩放 / 平移，视频 AVPlayer 实际播放 / 拖拽进度，
//  以及左右切换上一个、下一个素材。
//

import AppKit
import AVFoundation
import Combine
import Foundation

@MainActor
final class PreviewViewModel: ObservableObject {

    // MARK: - 输入

    let assets: [MediaAsset]
    private let env: AppEnvironment

    // MARK: - 状态

    @Published private(set) var index: Int
    @Published private(set) var image: NSImage?
    @Published private(set) var imageError: String?
    @Published private(set) var isLoadingImage = false

    /// 缩放倍率（1 表示适合窗口）
    @Published var zoom: CGFloat = 1
    @Published var panOffset: CGSize = .zero

    /// 视频播放
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var videoError: String?

    /// 视频播放器：随当前素材动态创建 / 替换（切换到不同视频时重建，切到图片时置空）
    @Published private(set) var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var imageTask: Task<Void, Never>?

    /// 预览尺寸（长边像素），高于网格缩略图，保证放大后仍清晰
    /// 预览浮层解码尺寸：0 = 按原始分辨率解码（不再用 2048 缩略图放大后发虚）
    static let previewMaxPixelSize: CGFloat = ThumbnailService.originalResolution

    init(env: AppEnvironment, assets: [MediaAsset], startAt assetID: String) {
        self.env = env
        self.assets = assets
        let startIndex = assets.firstIndex(where: { $0.id == assetID }) ?? 0
        self.index = startIndex

        var createdPlayer: AVPlayer?
        if startIndex >= 0, startIndex < assets.count {
            let asset = assets[startIndex]
            if asset.isVideo {
                createdPlayer = AVPlayer(url: asset.url)
            }
        }
        self.player = createdPlayer

        prepareCurrent()
    }

    // MARK: - 派生

    var current: MediaAsset? { assets[safe: index] }

    var counterText: String {
        guard !assets.isEmpty else { return "" }
        return "\(index + 1) / \(assets.count)"
    }

    var canStepBackward: Bool { index > 0 }
    var canStepForward: Bool { index < assets.count - 1 }

    /// 放大后是否可平移
    var canPan: Bool { zoom > 1.001 }

    var zoomPercentText: String { "\(Int((zoom * 100).rounded()))%" }

    /// 底部元数据行
    var metadataItems: [(String, String)] {
        guard let asset = current else { return [] }
        var items: [(String, String)] = []
        items.append(("格式", asset.kind.displayName))
        if asset.isVideo {
            if let durationText = asset.durationText { items.append(("时长", durationText)) }
            if let fps = asset.frameRateText { items.append(("帧率", fps)) }
            items.append(("分辨率", asset.resolutionText))
        } else {
            items.append(("分辨率", asset.resolutionText))
        }
        items.append(("大小", asset.formattedFileSize))
        items.append(("拍摄时间", asset.formattedCaptureDate))
        if let camera = asset.cameraText { items.append(("相机", camera)) }
        return items
    }

    var filePathText: String { current?.url.path ?? "" }

    // MARK: - 当前素材准备

    private func prepareCurrent() {
        tearDownMedia()
        image = nil
        imageError = nil
        videoError = nil
        currentTime = 0
        duration = 0
        zoom = 1
        panOffset = .zero

        guard let asset = current else { return }

        if asset.isVideo {
            prepareVideo(asset)
        } else if asset.kind == .sidecar {
            player = nil
            image = NSWorkspace.shared.icon(forFile: asset.url.path)
        } else {
            player = nil
            loadImage(asset)
        }
    }

    private func loadImage(_ asset: MediaAsset) {
        // 先用网格已有的小图立即上屏，再异步换高清图，避免预览闪烁空白
        // 先用网格已有的解码结果立即上屏（网格 600 / 列表 320 任取其一），再异步换高清图
        if let cached = env.thumbnailService.cachedImage(for: asset.url, maxPixelSize: 600)
            ?? env.thumbnailService.cachedImage(for: asset.url, maxPixelSize: 320) {
            image = cached
        }

        isLoadingImage = true
        imageTask?.cancel()
        let url = asset.url
        let kind = asset.kind
        let cache = env.thumbnailService

        imageTask = Task { [weak self] in
            do {
                let hiRes = try await cache.thumbnail(for: url,
                                                      kind: kind,
                                                      maxPixelSize: Self.previewMaxPixelSize)
                guard let self, !Task.isCancelled else { return }
                self.image = hiRes
                self.imageError = nil
                self.isLoadingImage = false
                BrowserViewModel.diag(String(format: "preview ok %@ %dx%d 请求=原始分辨率",
                                             url.lastPathComponent,
                                             Int(hiRes.size.width),
                                             Int(hiRes.size.height)))
            } catch let failure as ThumbnailFailure {
                guard let self, !Task.isCancelled else { return }
                self.isLoadingImage = false
                if self.image == nil {
                    self.imageError = failure.reasonText
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isLoadingImage = false
                if self.image == nil {
                    self.imageError = error.localizedDescription
                }
            }
        }
    }

    private func prepareVideo(_ asset: MediaAsset) {
        // 切换到不同视频时重建播放器；同一视频复用，避免切换闪烁
        let currentURL = (player?.currentItem?.asset as? AVURLAsset)?.url.standardizedFileURL
        if player == nil || currentURL != asset.url.standardizedFileURL {
            player = AVPlayer(url: asset.url)
        }
        guard let player else { return }
        let url = asset.url

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.08, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor in
                guard let self else { return }
                if seconds.isFinite { self.currentTime = max(0, seconds) }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = false
                player.pause()
            }
        }

        let assetDuration = asset.duration
        if let assetDuration, assetDuration.isFinite, assetDuration > 0 {
            self.duration = assetDuration
        }

        Task { [weak self] in
            let urlAsset = AVURLAsset(url: url)
            do {
                let loaded = try await urlAsset.load(.duration)
                let seconds = loaded.seconds
                guard let self, !Task.isCancelled else { return }
                if seconds.isFinite, seconds > 0 {
                    self.duration = seconds
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                if self.duration <= 0 {
                    self.videoError = "无法读取视频时长：\(error.localizedDescription)"
                }
            }
        }

        // 进入预览后立即播放（对齐 Quick Look）
        autoplayIfNeeded()
    }

    // MARK: - 视频控制

    /// 打开预览即自动播放视频（对齐 macOS Quick Look）；已暂停的继续播放不强拉
    func autoplayIfNeeded() {
        guard current?.isVideo == true, let player else { return }
        guard !isPlaying else { return }
        if duration > 0, currentTime >= duration - 0.05 {
            player.seek(to: .zero)
            currentTime = 0
        }
        player.play()
        isPlaying = true
    }

    func togglePlay() {
        guard let player, current?.isVideo == true else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            // 播放到结尾后再次播放时从头开始
            if duration > 0, currentTime >= duration - 0.05 {
                player.seek(to: .zero)
                currentTime = 0
            }
            player.play()
            isPlaying = true
        }
    }

    func seek(to seconds: Double) {
        guard let player, current?.isVideo == true else { return }
        let clamped = min(max(0, seconds), max(duration, 0))
        currentTime = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero)
    }

    /// 拖拽进度条（拖动期间暂停自动跟随）
    func scrub(to seconds: Double, resumeAfter: Bool) {
        seek(to: seconds)
        guard let player, current?.isVideo == true else { return }
        if !resumeAfter {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    var timeText: String {
        Self.format(currentTime) + " / " + Self.format(duration)
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    // MARK: - 缩放

    func zoomIn() {
        zoom = min(8, zoom * 1.5)
        if zoom <= 1.001 { panOffset = .zero }
    }

    func zoomOut() {
        zoom = max(1, zoom / 1.5)
        if zoom <= 1.001 { panOffset = .zero }
    }

    func toggleZoom() {
        if zoom > 1.001 {
            zoom = 1
            panOffset = .zero
        } else {
            zoom = 2
        }
    }

    func resetZoom() {
        zoom = 1
        panOffset = .zero
    }

    // MARK: - 切换

    func step(_ offset: Int) {
        let target = index + offset
        guard target >= 0, target < assets.count else { return }
        index = target
        prepareCurrent()
    }

    func stepTo(id: String) {
        guard let target = assets.firstIndex(where: { $0.id == id }) else { return }
        index = target
        prepareCurrent()
    }

    // MARK: - 收尾

    private func tearDownMedia() {
        imageTask?.cancel()
        imageTask = nil
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        isPlaying = false
    }

    func tearDown() {
        tearDownMedia()
    }

    deinit {
        // player 为 main actor 隔离属性，deinit 不直接引用；tearDown() 已负责解除观察者与播放器
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }
}

// MARK: - 安全下标

extension Array {
    subscript(safe index: Int) -> Element? {
        guard index >= 0, index < count else { return nil }
        return self[index]
    }
}
