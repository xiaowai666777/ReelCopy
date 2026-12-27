//
//  ReelCopyApp.swift
//  ReelCopy（拓卡）
//
//  应用启动骨架：SwiftUI 无 Xcode 工程，采用 NSApplication 手动引导 + NSHostingController 承载 SwiftUI 视图。
//

import AppKit
import SwiftUI

@main
struct ReelCopyApp {

    /// NSApplication.delegate 为 weak 引用，需在此强持有，避免 delegate 被提前释放。
    @MainActor private static var appDelegate: ReelCopyAppDelegate?

    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = ReelCopyAppDelegate()
        appDelegate = delegate
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
    }
}

// MARK: - App 生命周期

@MainActor
final class ReelCopyAppDelegate: NSObject, NSApplicationDelegate {

    private var window: NSWindow?
    private let environment = AppEnvironment.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenuBuilder.makeMainMenu()

        // QA/验收钩子：REELCOPY_APPEARANCE=dark|light 可强制外观，便于深浅色渲染核对
        if let forced = ProcessInfo.processInfo.environment["REELCOPY_APPEARANCE"]?.lowercased() {
            switch forced {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            default: break
            }
        }

        let rootContent = RootView().environmentObject(environment)
        let hostingView = NSHostingView(rootView: rootContent)
        hostingView.translatesAutoresizingMaskIntoConstraints = true

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ReelCopy（拓卡）"
        window.contentMinSize = NSSize(width: 1024, height: 660)
        window.minSize = NSSize(width: 1060, height: 700)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1180, height: 760))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        hostingView.wantsLayer = true
        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)
        window.contentView = container

        window.center()
        window.titlebarAppearsTransparent = false
        window.makeKeyAndOrderFront(nil)

        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        if let raw = ProcessInfo.processInfo.environment["REELCOPY_UI_SMOKE"] {
            environment.selectedSection = SidebarSection(rawValue: raw) ?? .devices
        }
        environment.start()

    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        environment.shutdown()
    }
}

// MARK: - 菜单

@MainActor
enum MainMenuBuilder {

    static func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        mainMenu.addItem(makeAppMenuItem())
        mainMenu.addItem(makeEditMenuItem())
        mainMenu.addItem(makeWindowMenuItem())

        return mainMenu
    }

    private static func makeAppMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let submenu = NSMenu(title: "ReelCopy")

        submenu.addItem(
            withTitle: "关于 ReelCopy",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        submenu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "设置…",
            action: #selector(AppMenuActions.openSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = AppMenuActions.shared
        submenu.addItem(settingsItem)

        submenu.addItem(.separator())
        submenu.addItem(
            withTitle: "隐藏 ReelCopy",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        submenu.addItem(.separator())
        submenu.addItem(
            withTitle: "退出 ReelCopy",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )

        item.submenu = submenu
        return item
    }

    private static func makeEditMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let submenu = NSMenu(title: "编辑")

        submenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        submenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        submenu.addItem(.separator())
        submenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        submenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        submenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        submenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        item.submenu = submenu
        return item
    }

    private static func makeWindowMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let submenu = NSMenu(title: "窗口")

        submenu.addItem(
            withTitle: "最小化",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        submenu.addItem(
            withTitle: "缩放",
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        submenu.addItem(.separator())
        submenu.addItem(
            withTitle: "前置全部窗口",
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        )

        item.submenu = submenu
        NSApp.windowsMenu = submenu
        return item
    }
}

// MARK: - 菜单动作

@MainActor
final class AppMenuActions: NSObject {
    static let shared = AppMenuActions()

    @objc func openSettings(_ sender: Any?) {
        AppEnvironment.shared.isShowingSettings = true
    }
}
