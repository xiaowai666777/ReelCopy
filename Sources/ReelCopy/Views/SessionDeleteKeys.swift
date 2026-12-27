//
//  SessionDeleteKeys.swift
//  ReelCopy（拓卡）
//
//  Delete 键进入「删除场次」确认入口：仅在本窗口为 key window、无弹窗、
//  未在文本编辑、且已有选中场次时接管，其余情况原样放行。
//

import AppKit
import SwiftUI

/// 本地键盘监视器（仅本进程），用来把 Delete / 前向删除键映射到「删除场次」入口。
final class SessionDeleteKeyMonitor: ObservableObject {
    /// 是否允许接管（由视图每帧同步最新状态）
    var isEnabled = true
    /// 触发动作（无选中场次时由调用方在闭包内判断并直接返回）
    var onDelete: (() -> Void)?

    private var monitor: Any?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isEnabled else { return event }
            // 51 = Delete（退格键位），117 = 前向删除
            guard event.keyCode == 51 || event.keyCode == 117 else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.isEmpty else { return event }
            guard let window = event.window, window.isKeyWindow else { return event }
            guard window.attachedSheet == nil else { return event }
            guard !(window.firstResponder is NSTextView) else { return event }
            guard let action = self.onDelete else { return event }
            action()
            return nil
        }
    }

    func remove() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}

struct SessionDeleteKeysModifier: ViewModifier {
    var isEnabled: Bool
    var onDelete: () -> Void

    @State private var monitor = SessionDeleteKeyMonitor()

    func body(content: Content) -> some View {
        // 每次渲染同步最新状态（monitor 为非 @Published 引用类型，不会触发额外刷新）
        monitor.isEnabled = isEnabled
        monitor.onDelete = onDelete
        return content
            .onAppear { monitor.install() }
            .onDisappear { monitor.remove() }
    }
}

extension View {
    /// 选中场次后按 Delete 键触发「删除场次」入口（不可逆确认由弹窗兜底）
    func sessionDeleteKeys(isEnabled: Bool, onDelete: @escaping () -> Void) -> some View {
        modifier(SessionDeleteKeysModifier(isEnabled: isEnabled, onDelete: onDelete))
    }
}
