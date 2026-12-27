import SwiftUI
import AppKit

/// 场次行的右键菜单。
///
/// 之所以用 AppKit 的 NSMenu 承载而不是 SwiftUI 的 `.contextMenu`：
/// SwiftUI 会把菜单项的 `foregroundColor(.red)` 丢弃，`Button(role: .destructive)`
/// 在 macOS 菜单中同样不着色（实测两者都以常规黑色渲染）。而「删除场次…」属于不可逆的
/// 危险动作，必须在菜单里以红色与其他项区分，因此改用 NSMenu + 富文本标题精确控制颜色。
struct SessionRowContextMenu: NSViewRepresentable {
    /// 场次素材是否足够拆分（少于 2 个时置灰）
    var canSplit: Bool

    var onRename: () -> Void
    var onDelete: () -> Void
    var onSplit: () -> Void
    var onToggle: () -> Void
    var onSelectAll: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MenuProxyView {
        let view = MenuProxyView()
        view.coordinator = context.coordinator
        sync(context.coordinator)
        return view
    }

    func updateNSView(_ nsView: MenuProxyView, context: Context) {
        sync(context.coordinator)
        nsView.coordinator = context.coordinator
    }

    private func sync(_ coordinator: Coordinator) {
        coordinator.canSplit = canSplit
        coordinator.onRename = onRename
        coordinator.onDelete = onDelete
        coordinator.onSplit = onSplit
        coordinator.onToggle = onToggle
        coordinator.onSelectAll = onSelectAll
    }

    @MainActor
    final class Coordinator: NSObject {
        var canSplit = true
        var onRename: (() -> Void)?
        var onDelete: (() -> Void)?
        var onSplit: (() -> Void)?
        var onToggle: (() -> Void)?
        var onSelectAll: (() -> Void)?

        func makeMenu() -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false

            menu.addItem(makeItem(title: "重命名", action: #selector(handleRename)))
            menu.addItem(makeDestructiveItem(title: "删除场次…", action: #selector(handleDelete)))

            let split = makeItem(title: "按勾选素材拆分", action: #selector(handleSplit))
            split.isEnabled = canSplit
            menu.addItem(split)

            menu.addItem(.separator())

            menu.addItem(makeItem(title: "全部选中", action: #selector(handleToggle)))
            menu.addItem(makeItem(title: "全选此场次素材", action: #selector(handleSelectAll)))
            return menu
        }

        private func makeItem(title: String, action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = true
            return item
        }

        /// 危险动作：用富文本标题把文字固定为系统红（跟随深浅色自适应）
        private func makeDestructiveItem(title: String, action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = true
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .foregroundColor: NSColor.systemRed,
                    .font: NSFont.menuFont(ofSize: 0)
                ]
            )
            return item
        }

        @objc private func handleRename() { onRename?() }
        @objc private func handleDelete() { onDelete?() }
        @objc private func handleSplit() { onSplit?() }
        @objc private func handleToggle() { onToggle?() }
        @objc private func handleSelectAll() { onSelectAll?() }
    }

    /// 覆盖在行内容之上的透明代理视图：只接管右键，左键与滚轮一律穿透给 SwiftUI。
    final class MenuProxyView: NSView {
        weak var coordinator: Coordinator?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            switch event.type {
            case .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                 .otherMouseDown, .otherMouseUp:
                return self
            default:
                return nil
            }
        }

        override var menu: NSMenu? {
            get { coordinator?.makeMenu() }
            set { _ = newValue }
        }
    }
}
