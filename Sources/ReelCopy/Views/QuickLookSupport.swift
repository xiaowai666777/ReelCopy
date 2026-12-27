//
//  QuickLookSupport.swift
//  ReelCopy（拓卡）
//
//  快速预览基础设施：全局空格键路由（对齐 macOS 访达 Quick Look）、
//  自适应深浅色的毛玻璃背景、以及键位触发日志。
//

import AppKit
import SwiftUI

// MARK: - 键位触发日志

/// 快速预览键位轨迹：写入 REELCOPY_SMOKE_LOG（未设置时仅打印到 stderr），便于实机取证
enum QuickLookLog {

    static func append(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(formatter.string(from: Date()))] [key] \(text)\n"

        FileHandle.standardError.write(Data(line.utf8))

        guard let path = ProcessInfo.processInfo.environment["REELCOPY_SMOKE_LOG"], !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.data(using: .utf8)?.write(to: url)
        }
    }
}

// MARK: - 同一次按键的共享判重

/// 主界面空格路由与预览浮层各自安装了 NSEvent 本地监听，而同一次物理按键会被
/// 所有本地监听到达（后注册的先调用）。若不共享判重，按一次空格会先被预览浮层关闭，
/// 紧接着又被主界面路由当成「预览未打开」重新打开，表现为闪一下或来回翻转。
enum QuickLookKeyGuard {

    private static var lastClaimedTimestamp: TimeInterval = -1
    private static var lastClaimedUptime: TimeInterval = -1

    /// 认领本次按键事件；返回 false 表示同一次按键已被另一个处理器消费，
    /// 或与上一次同类按键的间隔小于 minInterval（用于过滤系统按键自动重复造成的连续触发）
    static func claim(_ event: NSEvent, minInterval: TimeInterval = 0) -> Bool {
        if abs(event.timestamp - lastClaimedTimestamp) < 0.0005 {
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        if minInterval > 0, lastClaimedUptime >= 0, now - lastClaimedUptime < minInterval {
            return false
        }
        lastClaimedTimestamp = event.timestamp
        lastClaimedUptime = now
        return true
    }
}

// MARK: - 毛玻璃背景（自适应深浅色）

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .headerView
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
    var isEmphasized: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = isEmphasized
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.isEmphasized = isEmphasized
        nsView.state = .active
    }
}

// MARK: - 窗口读取

/// 取出承载 SwiftUI 视图的 NSWindow，供键位路由判定「是否为本窗口按键」
struct WindowReader: NSViewRepresentable {
    var onWindowChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        let report = onWindowChange
        DispatchQueue.main.async { report(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let report = onWindowChange
        DispatchQueue.main.async { report(nsView.window) }
    }
}

// MARK: - 全局空格键路由

/// 主界面空格键拦截：NSEvent 本地监听，网格 / 列表 / 侧栏等任意焦点状态均可触发。
/// 只在「无修饰键空格 + 本窗口为 key window + 无弹窗 + 不在文本编辑中 + 预览未打开」时接管，
/// 其余情况原样放行，因此不会影响访达与系统 Quick Look。
struct QuickLookKeyRouterModifier: ViewModifier {

    /// 预览是否已打开（打开后空格与方向键均由预览浮层自身处理）
    var isPreviewOpen: () -> Bool
    /// 触发快速预览
    var onSpace: () -> Void
    /// 方向键：仅在主界面接管（返回 true 表示已消费），用于移动素材聚焦格
    var onArrow: ((Int, Int) -> Bool)?

    @State private var monitor: Any?
    @State private var window: NSWindow?

    func body(content: Content) -> some View {
        content
            .background(WindowReader { window = $0 })
            .onAppear { installMonitor() }
            .onDisappear { removeMonitor() }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

        switch event.keyCode {
        case 49:
            // 只接管无修饰键的空格（⇧⌘⌥⌃ + 空格留给系统与输入法）
            guard modifiers.isEmpty else { return event }
            // 长按自动重复不算新的按下，避免预览被反复开关
            guard !event.isARepeat else { return nil }
            // 预览已打开时由预览浮层处理空格
            guard !isPreviewOpen() else { return event }
            guard canTakeKeyEvent() else { return event }
            // 同一次按键若已被预览浮层消费，不再重复处理
            guard QuickLookKeyGuard.claim(event, minInterval: 0.3) else { return nil }

            QuickLookLog.append("主界面空格（keyCode=49）→ 打开快速预览")
            onSpace()
            return nil

        case 123, 124, 125, 126:
            // 主界面方向键：移动素材聚焦格（预览打开后交给预览浮层切换素材）
            guard modifiers.isEmpty else { return event }
            guard !isPreviewOpen() else { return event }
            guard let onArrow else { return event }
            guard canTakeKeyEvent() else { return event }
            let vector: (Int, Int)
            switch event.keyCode {
            case 123: vector = (-1, 0)
            case 124: vector = (1, 0)
            case 125: vector = (0, 1)
            default: vector = (0, -1)
            }
            guard onArrow(vector.0, vector.1) else { return event }
            QuickLookLog.append("主界面方向键（keyCode=\(event.keyCode)）→ 移动聚焦格")
            return nil

        default:
            return event
        }
    }

    /// 仅在本窗口为 key window、无弹窗、且不在文本编辑中时接管键位
    private func canTakeKeyEvent() -> Bool {
        guard let target = window ?? NSApp.keyWindow, target.isKeyWindow else { return false }
        // 弹窗（设置、拷贝设置等）打开时不抢按键
        guard target.attachedSheet == nil else { return false }
        // 文本输入状态下空格 / 方向键属于输入内容
        return !Self.isEditingText(in: target)
    }

    private static func isEditingText(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if responder is NSTextView { return true }
        if responder is NSTextField { return true }
        if responder is NSText { return true }
        return false
    }
}

extension View {
    /// 安装主界面空格键 / 方向键快速预览拦截
    func quickLookKeys(isPreviewOpen: @escaping () -> Bool,
                       onSpace: @escaping () -> Void,
                       onArrow: ((Int, Int) -> Bool)? = nil) -> some View {
        modifier(QuickLookKeyRouterModifier(isPreviewOpen: isPreviewOpen,
                                            onSpace: onSpace,
                                            onArrow: onArrow))
    }
}
