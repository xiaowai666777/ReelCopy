//
//  SettingsViewModel.swift
//  ReelCopy（拓卡）
//
//  设置页：分类、阈值、命名默认值、校验策略、性能与收尾选项，统一写回 AppSettings。
//

import AppKit
import Combine
import Foundation

/// 设置分组标识
enum SettingsCategory: String, CaseIterable, Identifiable, Hashable {
    case scanning
    case naming
    case copying
    case finishing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scanning: return "扫描与场次"
        case .naming: return "命名与目录"
        case .copying: return "拷贝与校验"
        case .finishing: return "收尾与日志"
        }
    }

    var symbolName: String {
        switch self {
        case .scanning: return "magnifyingglass.circle"
        case .naming: return "textformat"
        case .copying: return "arrow.right.doc.on.clipboard"
        case .finishing: return "checkmark.seal"
        }
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {

    private let env: AppEnvironment

    @Published var selectedCategory: SettingsCategory = .scanning
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    init(env: AppEnvironment) {
        self.env = env
    }

    var settings: AppSettings { env.settings }

    // MARK: - 扫描与场次

    var sessionGapSeconds: Double {
        get { env.settings.sessionGapSeconds }
        set { persist { $0.sessionGapSeconds = min(AppSettings.sessionGapRange.upperBound, max(AppSettings.sessionGapRange.lowerBound, newValue)) } }
    }

    var sessionGapMinutes: Int { env.settings.sessionGapMinutes }

    var sessionGapText: String { env.settings.sessionGapText }

    var sessionGapRange: ClosedRange<Double> { Double(AppSettings.sessionGapRange.lowerBound)...Double(AppSettings.sessionGapRange.upperBound) }

    var showHiddenFiles: Bool {
        get { env.settings.showHiddenFiles }
        set { persist { $0.showHiddenFiles = newValue } }
    }

    var enableThumbnails: Bool {
        get { env.settings.enableThumbnails }
        set { persist { $0.enableThumbnails = newValue } }
    }

    // MARK: - 命名与目录

    var formatSubfolderPolicy: FormatSubfolderPolicy {
        get { env.settings.formatSubfolderPolicy }
        set { persist { $0.formatSubfolderPolicy = newValue } }
    }

    var defaultTargetRootPath: String {
        env.settings.defaultTargetRootURL?.path ?? "未设置"
    }

    var namingRuleSummary: String { env.settings.defaultNamingRule.summaryText }

    var namingRulePreview: String { env.settings.defaultNamingRule.previewText }

    func chooseDefaultTargetRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "设为默认目标目录"
        if let current = env.settings.defaultTargetRootURL {
            panel.directoryURL = current
        }
        if panel.runModal() == .OK, let url = panel.url {
            persist { settings in
                settings.defaultTargetRootPath = url.path
                var recents = settings.recentTargetPaths.filter { $0 != url.path }
                recents.insert(url.path, at: 0)
                settings.recentTargetPaths = Array(recents.prefix(8))
            }
            infoMessage = "默认目标目录已设为 \(url.path)"
        }
    }

    func clearRecentTargets() {
        persist { $0.recentTargetPaths = [] }
        infoMessage = "已清空最近使用的目录"
    }

    var recentTargets: [URL] { env.settings.recentTargetURLs }

    // MARK: - 拷贝与校验

    var verificationMode: VerificationMode {
        get { env.settings.verificationMode }
        set { persist { $0.verificationMode = newValue } }
    }

    var maxRetryCount: Int {
        get { env.settings.maxRetryCount }
        set { persist { $0.maxRetryCount = max(0, min(10, newValue)) } }
    }

    var enableHashDedup: Bool {
        get { env.settings.enableHashDedup }
        set { persist { $0.enableHashDedup = newValue } }
    }

    var chunkSizeBytes: Int {
        get { env.settings.chunkSizeBytes }
        set { persist { $0.chunkSizeBytes = max(64 * 1024, newValue) } }
    }

    var chunkSizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(env.settings.chunkSizeBytes), countStyle: .file)
    }

    var preserveTimestamps: Bool {
        get { env.settings.preserveTimestamps }
        set { persist { $0.preserveTimestamps = newValue } }
    }

    // MARK: - 收尾与日志

    var autoEjectWhenDone: Bool {
        get { env.settings.autoEjectWhenDone }
        set { persist { $0.autoEjectWhenDone = newValue } }
    }

    var logExportPath: String { LogService.defaultExportDirectory.path }

    var logCountText: String { "已记录 \(env.logService.taskLogs.count) 份任务日志" }

    func exportAllLogs() {
        do {
            let urls = try env.logService.exportAll(to: LogService.defaultExportDirectory)
            infoMessage = "已导出 \(urls.count) 份日志到 \(LogService.defaultExportDirectory.path)"
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    func openLogDirectory() {
        let directory = LogService.defaultExportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    func clearLogs() {
        env.logService.clearTaskLogs()
        env.logService.clear()
        infoMessage = "已清空日志"
    }

    // MARK: - 全局

    func restoreDefaults() {
        let defaults = AppSettings.default
        env.updateSettings { settings in
            settings = defaults
        }
        infoMessage = "已恢复默认设置"
    }

    func saveNow() {
        env.settings.save()
        infoMessage = "设置已保存"
    }

    private func persist(_ mutation: (inout AppSettings) -> Void) {
        env.updateSettings(mutation)
    }
}
