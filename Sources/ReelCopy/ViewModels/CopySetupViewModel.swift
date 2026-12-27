//
//  CopySetupViewModel.swift
//  ReelCopy（拓卡）
//
//  拷贝前配置：目标根目录 + 大类（选择或新建）、命名规则（仅生成场次文件夹名）、格式子文件夹策略、校验与收尾选项。
//
//  落盘结构：目标根目录 / 大类（可空）/ 场次文件夹（命名规则生成）/ 格式子文件夹（按策略，可空）/ 相机原始文件名
//  文件名始终保持相机原始名称，命名规则绝不作用于文件本身。
//

import AppKit
import Combine
import Foundation

/// 格式子文件夹策略的最终判定结果
struct FormatSubfolderDecision {
    var create: Bool
    /// true 表示由「多格式」强制开启，用户不可关闭
    var isForced: Bool
    var note: String
    var formatNames: [String]
}

/// 项目名称输入框的即时状态
enum ProjectNameStatus {
    /// 当前命名规则没有启用「项目名」元素，填写不会影响文件夹名
    case ruleMissingElement
    /// 规则已启用「项目名」，但项目名为空，该段不生成
    case emptyValue
    /// 规则已启用且已填写，项目名会写入场次文件夹名
    case active
}

@MainActor
final class CopySetupViewModel: ObservableObject {

    private let env: AppEnvironment
    /// 场次 / 选中素材来源：底部栏「拷贝到」需要据此算出真实落盘的场次文件夹
    private weak var sessionModel: SessionViewModel?

    @Published var destinationBase: URL
    /// 大类：从目标根目录下已有子文件夹中挑选，可留空（直接落根目录）
    @Published var categoryName: String
    /// 项目名称：唯一取值来源，「项目名」命名元素从这里取值；即时持久化，重开面板自动回填
    @Published var projectName: String {
        didSet {
            guard projectName != oldValue else { return }
            let value = projectName
            env.updateSettings { $0.projectName = value }
        }
    }
    /// 命名 / 导出使用的日期文本（yyyy-MM-dd）：默认当天，可直接手填修改。
    /// 合法输入即时持久化并用于生成文件夹名；非法输入给出提示并回退到当天。
    @Published var namingDateText: String {
        didSet {
            guard namingDateText != oldValue else { return }
            validateNamingDate()
        }
    }
    /// 日期输入框的提示语（nil 表示当前输入合法）
    @Published private(set) var namingDateHint: String?
    @Published var namingRule: NamingRule
    @Published var formatPolicy: FormatSubfolderPolicy
    @Published var verificationMode: VerificationMode
    @Published var autoEject: Bool
    @Published var maxRetryCount: Int
    /// `.ask` 策略下的回答：单格式是否创建子文件夹（即时持久化，下次直接沿用）
    @Published var singleFormatSubfolder: Bool = true {
        didSet {
            guard singleFormatSubfolder != oldValue else { return }
            let value = singleFormatSubfolder
            env.updateSettings { $0.formatSubfolderSingleAsk = value }
        }
    }
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    init(env: AppEnvironment, sessions: SessionViewModel? = nil) {
        self.env = env
        self.sessionModel = sessions
        let settings = env.settings
        let base = settings.defaultTargetRootURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        self.destinationBase = base
        self.categoryName = ""
        // 打开面板即回填上次填写的项目名
        self.projectName = settings.projectName
        // 打开面板即回填上次手填的日期；从未填过时展示当天
        self.namingDateText = settings.namingDateDisplayText
        self.namingDateHint = nil
        self.namingRule = settings.defaultNamingRule
        self.formatPolicy = settings.formatSubfolderPolicy
        self.verificationMode = settings.verificationMode
        self.autoEject = settings.autoEjectWhenDone
        self.maxRetryCount = settings.maxRetryCount
        self.singleFormatSubfolder = settings.formatSubfolderSingleAsk
    }

    // MARK: - 目标根目录 / 大类

    var trimmedCategory: String {
        categoryName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 去重开关：与设置页共用同一持久化项（enableHashDedup），面板内改动立即生效
    var enableHashDedup: Bool {
        get { env.settings.enableHashDedup }
        set {
            env.updateSettings { $0.enableHashDedup = newValue }
            env.taskQueue.deduplicationEnabled = newValue
        }
    }

    /// 断点续拷：由引擎基于 journal 常开，面板内为只读展示
    var resumeEnabled: Bool { true }

    /// 大类目录（未选择大类时为 nil，素材直接落在根目录）
    var categoryURL: URL? {
        let name = trimmedCategory
        guard !name.isEmpty else { return nil }
        return destinationBase.appendingPathComponent(name, isDirectory: true)
    }

    /// 拷贝落盘根目录：大类之上的一层，命名规则不作用于这一层
    var destinationURL: URL? {
        isDestinationValid ? destinationBase : nil
    }

    /// 最终落盘目录（根 / 大类），用于界面展示
    var destinationDisplayURL: URL {
        categoryURL ?? destinationBase
    }

    var destinationDisplayPath: String {
        destinationDisplayURL.path
    }

    /// 底部栏「拷贝到」应展示的真实落盘前缀：目标根目录（含大类）+ 真实场次文件夹。
    /// 只显示根目录会让用户以为文件直接落在根下，拷完在根目录里翻不到文件。
    var landingPreviewPath: String {
        let folders = landingSessionFolders
        guard let first = folders.first else { return destinationDisplayPath }
        if folders.count == 1 { return destinationDisplayPath + "/" + first }
        return destinationDisplayPath + "/" + first + " 等 \(folders.count) 个场次"
    }

    /// 当前勾选素材会落到的场次目录（不含根 / 大类，按落盘顺序）。
    /// 直接复用命名引擎的场次文件夹渲染（与 makePlan 同一套规则与冲突消解），
    /// 不遍历全部素材，避免底部栏每次重绘都做全量命名计划。
    var landingSessionFolders: [String] {
        guard namingRule.isUsable, isDestinationValid, let model = sessionModel else { return [] }
        let selectedCount = model.selectedCount
        guard selectedCount > 0 else { return [] }
        let selectedSessions = model.sessions
            .filter { session in session.assets.contains { $0.isSelected } }
            .sorted(by: SessionClassifier.sessionOrder)

        let volumeName = env.selectedVolume?.name ?? "CARD_A"
        var taken = Set<String>()
        var folders: [String] = []
        var covered = 0
        for session in selectedSessions {
            covered += session.assets.filter { $0.isSelected }.count
            let rendered = env.namingEngine.folderName(for: session,
                                                       rule: namingRule,
                                                       volumeName: volumeName,
                                                       projectName: projectName,
                                                       dateOverride: namingDate)
            let base = rendered.isEmpty ? session.name : rendered
            folders.append(env.namingEngine.uniqueName(base: base, extension: "", taken: &taken))
        }
        // 不属于任何场次的素材统一落到「未分类」（与 makePlan 一致）
        if selectedCount > covered {
            folders.append(env.namingEngine.uniqueName(base: "未分类", extension: "", taken: &taken))
        }
        return folders
    }

    /// 「拷贝到」悬停提示：逐行列出每个场次目录的完整落盘路径
    var landingPreviewHelp: String {
        let folders = landingSessionFolders
        guard !folders.isEmpty else {
            return "目标根目录（含大类，含场次文件夹）\n\(destinationDisplayPath)"
        }
        var lines = ["真实落盘位置（根 / 大类 / 场次）："]
        for folder in folders.prefix(8) {
            lines.append(destinationDisplayPath + "/" + folder)
        }
        if folders.count > 8 {
            lines.append("… 另有 \(folders.count - 8) 个场次文件夹")
        }
        return lines.joined(separator: "\n")
    }

    /// 大类名合法性：空表示不选，允许
    var categoryInvalidReason: String? {
        let name = trimmedCategory
        if name.isEmpty { return nil }
        if name.contains("/") || name.contains(":") { return "大类名称不能包含 / 或 :" }
        if name == "." || name == ".." { return "大类名称不合法" }
        return nil
    }

    var isDestinationValid: Bool {
        guard categoryInvalidReason == nil else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: destinationBase.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        return FileManager.default.isWritableFile(atPath: destinationBase.path)
    }

    /// 目标根目录下已有的子文件夹（即可选的大类）
    var existingCategories: [String] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: destinationBase,
                                                                     includingPropertiesForKeys: [.isDirectoryKey],
                                                                     options: [.skipsHiddenFiles]) else {
            return []
        }
        return urls.compactMap { url -> String? in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { return nil }
            return url.lastPathComponent
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var recentTargetURLs: [URL] { env.settings.recentTargetURLs }

    func setDestinationBase(_ url: URL) {
        destinationBase = url
        categoryName = ""
        rememberTarget(url)
    }

    func rememberTarget(_ url: URL) {
        env.updateSettings { settings in
            settings.defaultTargetRootPath = url.path
            var recents = settings.recentTargetPaths.filter { $0 != url.path }
            recents.insert(url.path, at: 0)
            settings.recentTargetPaths = Array(recents.prefix(8))
        }
    }

    func pickDestinationBase() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "选择目标根目录"
        panel.message = "选择素材拷贝后的存放根目录（根目录下已有的子文件夹会被列为「大类」）"
        panel.directoryURL = destinationBase
        if panel.runModal() == .OK, let url = panel.url {
            setDestinationBase(url)
        }
    }

    /// 选中已有子文件夹作为大类；传空串表示不选大类
    func selectCategory(_ name: String) {
        categoryName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil
    }

    /// 在目标根目录下新建大类并选中
    @discardableResult
    func createCategory(named rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            errorMessage = "大类名称不能为空"
            return false
        }
        guard !name.contains("/") && !name.contains(":") else {
            errorMessage = "大类名称不能包含 / 或 :"
            return false
        }
        let target = destinationBase.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            categoryName = name
            infoMessage = "已创建大类「\(name)」"
            errorMessage = nil
            return true
        } catch {
            errorMessage = "创建失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - 格式子文件夹策略

    /// 依据已选格式数量与策略计算最终行为
    func formatDecision(for kinds: [MediaKind]) -> FormatSubfolderDecision {
        let names = kinds.map { $0.displayName }
        if kinds.count >= 2 {
            return FormatSubfolderDecision(create: true,
                                           isForced: true,
                                           note: "已选择 \(kinds.count) 种格式（\(names.joined(separator: " / "))），将自动按格式创建子文件夹，无法关闭。",
                                           formatNames: names)
        }
        if kinds.isEmpty {
            return FormatSubfolderDecision(create: false,
                                           isForced: false,
                                           note: "尚未选择素材。",
                                           formatNames: names)
        }
        switch formatPolicy {
        case .always:
            return FormatSubfolderDecision(create: true,
                                           isForced: false,
                                           note: "按设置「\(FormatSubfolderPolicy.always.displayName)」，将为 \(names[0]) 创建子文件夹。",
                                           formatNames: names)
        case .never:
            return FormatSubfolderDecision(create: false,
                                           isForced: false,
                                           note: "按设置「\(FormatSubfolderPolicy.never.displayName)」，所有素材直接存放在目标目录。",
                                           formatNames: names)
        case .ask:
            return FormatSubfolderDecision(create: singleFormatSubfolder,
                                           isForced: false,
                                           note: "仅选择 1 种格式（\(names[0])），请确认是否为其单独创建子文件夹。",
                                           formatNames: names)
        }
    }

    // MARK: - 命名

    func plan(assets: [MediaAsset],
              sessions: [ShootingSession],
              volumeName: String,
              createFormatSubfolders: Bool) -> [NamingPlanItem] {
        env.namingEngine.makePlan(assets: assets,
                                  sessions: sessions,
                                  rule: namingRule,
                                  volumeName: volumeName,
                                  projectName: projectName,
                                  category: trimmedCategory,
                                  createFormatSubfolders: createFormatSubfolders,
                                  dateOverride: namingDate)
    }

    var namingIssues: [String] {
        env.namingEngine.issues(for: namingRule)
    }

    // MARK: - 项目名称

    /// 去掉首尾空白后的项目名（写入文件夹名时使用的形态）
    var trimmedProjectName: String {
        projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 当前命名规则是否启用了「项目名」元素
    var ruleUsesProjectName: Bool {
        namingRule.enabledTokens.contains { $0.kind == .projectName }
    }

    /// 项目名称输入框的即时状态，用于给出可见反馈（而不是默默无效）
    var projectNameStatus: ProjectNameStatus {
        guard ruleUsesProjectName else { return .ruleMissingElement }
        return trimmedProjectName.isEmpty ? .emptyValue : .active
    }

    /// 一键把「项目名」元素加入当前命名规则并持久化（插在序号元素之前，否则追加到末尾）
    func addProjectNameToRule() {
        guard !ruleUsesProjectName else { return }
        var rule = namingRule
        let token = NamingToken(kind: .projectName)
        if let sequenceIndex = rule.tokens.firstIndex(where: { $0.kind == .sequence }) {
            rule.tokens.insert(token, at: sequenceIndex)
        } else {
            rule.tokens.append(token)
        }
        namingRule = rule
        persistNow()
        infoMessage = "已把「项目名」加入场次文件夹命名，规则保存为「\(rule.name)」"
        errorMessage = nil
    }

    /// 目录层级预览：只展示「根 / 大类 / 场次 / 格式」四层目录，不展示文件名
    func folderLevels(sampleKinds: [MediaKind], createFormatSubfolders: Bool) -> [NamingFolderLevel] {
        var formatFolder = ""
        if createFormatSubfolders {
            if sampleKinds.count == 1 {
                formatFolder = sampleKinds[0].preferredFileExtensions.first?.uppercased() ?? ""
            } else if sampleKinds.count > 1 {
                formatFolder = "（按格式分建）"
            } else {
                formatFolder = "MOV"
            }
        }
        return env.namingEngine.folderLevels(rootName: destinationBase.lastPathComponent,
                                             categoryName: trimmedCategory,
                                             rule: namingRule,
                                             session: nil,
                                             volumeName: env.selectedVolume?.name ?? "CARD_A",
                                             projectName: projectName,
                                             formatFolder: formatFolder,
                                             dateOverride: namingDate)
    }

    // MARK: - 命名日期

    /// 当前生效的命名日期：合法手填值优先，否则回退当天（与真实生成文件夹名的取值一致）
    var namingDate: Date {
        AppSettings.date(from: namingDateText) ?? Date()
    }

    /// 当前生效日期的规范化文本，用于持久化与界面展示
    var namingDateDisplay: String {
        AppSettings.dateText(for: namingDate)
    }

    /// 手填日期是否合法（空串视为非法，会被回退到当天）
    var isNamingDateValid: Bool {
        AppSettings.date(from: namingDateText) != nil
    }

    /// 正在执行非法输入回退：回退写入会再次触发 didSet，需要保住提示语不被立刻清空
    private var isApplyingDateFallback = false

    /// 日期输入变化后的校验：非法则提示并回退当天，合法则即时持久化
    private func validateNamingDate() {
        let trimmed = namingDateText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AppSettings.date(from: trimmed) != nil else {
            let today = AppSettings.dateText(for: Date())
            namingDateHint = "日期格式无效，已回退到当天（\(today)），请按 yyyy-MM-dd 填写"
            // 回退写入会再次触发 didSet：那次只负责持久化，不清理提示语，保证提示对用户可见
            isApplyingDateFallback = true
            namingDateText = today
            isApplyingDateFallback = false
            return
        }
        if !isApplyingDateFallback {
            namingDateHint = nil
        }
        env.updateSettings { $0.namingDateText = trimmed }
    }

    /// 一键回到当天
    func resetNamingDateToToday() {
        namingDateText = AppSettings.dateText(for: Date())
        namingDateHint = nil
    }

    // MARK: - 即时持久化

    /// 把面板内全部选项立即写回持久化设置（面板不再依赖「保存」按钮）
    func persistNow() {
        let rule = namingRule
        let policy = formatPolicy
        let single = singleFormatSubfolder
        let mode = verificationMode
        let eject = autoEject
        let retry = maxRetryCount
        let base = destinationBase
        let project = projectName
        let dateText = namingDateDisplay
        env.updateSettings { settings in
            settings.defaultNamingRule = rule
            settings.formatSubfolderPolicy = policy
            settings.formatSubfolderSingleAsk = single
            settings.verificationMode = mode
            settings.autoEjectWhenDone = eject
            settings.maxRetryCount = retry
            settings.defaultTargetRootPath = base.path
            settings.projectName = project
            settings.namingDateText = dateText
        }
    }

    /// 实时路径预览：场次文件夹 / 格式子文件夹 / 示例文件名（不含目标根目录）
    func pathPreviewText(decision: FormatSubfolderDecision, sampleKinds: [MediaKind]) -> String {
        let levels = folderLevels(sampleKinds: sampleKinds, createFormatSubfolders: decision.create)
        var parts = levels.filter { $0.source != .root }.map { $0.name }
        let ext = sampleKinds.first?.preferredFileExtensions.first?.uppercased() ?? "MP4"
        parts.append("xxx.\(ext)")
        return parts.joined(separator: "/")
    }

    /// 完整路径预览：目标根目录（含大类）/ 场次 / 格式 / 示例文件名，与真实落盘结构逐层一致。
    /// 界面只给「根目录」会让用户以为文件直接落在根下，拷完在根目录翻不到文件。
    func absolutePathPreviewText(decision: FormatSubfolderDecision, sampleKinds: [MediaKind]) -> String {
        destinationDisplayPath + "/" + pathPreviewText(decision: decision, sampleKinds: sampleKinds)
    }

    /// 面板内待处理项（用于高亮与原因文案）
    var missingItems: [String] {
        var items: [String] = []
        if destinationURL == nil { items.append("目标根目录不可用，请重新选择") }
        if let reason = categoryInvalidReason { items.append(reason) }
        if !namingRule.isUsable { items.append(namingRule.invalidReason ?? "命名规则不可用") }
        return items
    }

    func saveRuleToSettings() {
        let rule = namingRule
        env.updateSettings { settings in
            settings.defaultNamingRule = rule
        }
    }

    func saveAsPreset(name rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? "自定义规则 \(env.settings.namingPresets.count + 1)" : name
        let preset = namingRule.copied(asNewName: finalName)
        env.updateSettings { settings in
            settings.namingPresets.append(preset)
        }
        infoMessage = "已保存预设「\(finalName)」"
    }

    // MARK: - 组装任务

    func makeTask(volume: StorageVolume,
                  assets: [MediaAsset],
                  sessions: [ShootingSession],
                  createFormatSubfolders: Bool) -> CopyTask? {
        guard let root = destinationURL else {
            errorMessage = categoryInvalidReason ?? "目标根目录无效"
            return nil
        }
        guard !assets.isEmpty else {
            errorMessage = "请先勾选要拷贝的素材"
            return nil
        }
        guard namingRule.isUsable else {
            errorMessage = namingRule.invalidReason ?? "命名规则不可用"
            return nil
        }
        guard isDestinationValid else {
            errorMessage = "目标根目录不可写：\(root.path)"
            return nil
        }

        let plan = plan(assets: assets,
                        sessions: sessions,
                        volumeName: volume.name,
                        createFormatSubfolders: createFormatSubfolders)
        guard plan.count == assets.count else {
            errorMessage = "命名计划生成不完整（\(plan.count)/\(assets.count)）"
            return nil
        }

        let selectedIDs = Set(assets.map(\.id))
        let selectedSessionIDs = sessions.filter { session in
            session.assets.contains { asset in selectedIDs.contains(asset.id) }
        }.map { $0.id }

        let items = plan.map { item in
            CopyItemRecord(sourceURL: item.asset.url,
                           destinationURL: root.appendingPathComponent(item.relativePath),
                           relativePath: item.relativePath,
                           fileName: item.fileName,
                           kind: item.asset.kind,
                           fileSize: item.asset.fileSize,
                           sourceModifiedAt: item.asset.sourceModifiedAt,
                           sessionID: item.sessionID)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        let taskName = "\(volume.name) · \(formatter.string(from: Date())) · \(items.count) 个文件"

        saveRuleToSettings()
        rememberTarget(root)
        let policy = formatPolicy
        let mode = verificationMode
        let shouldEject = autoEject
        let retry = maxRetryCount
        env.updateSettings { settings in
            settings.formatSubfolderPolicy = policy
            settings.verificationMode = mode
            settings.autoEjectWhenDone = shouldEject
            settings.maxRetryCount = retry
        }

        return CopyTask(name: taskName,
                        sourceVolumeID: volume.id,
                        sourceVolumeName: volume.name,
                        sourceRootURL: volume.mountURL,
                        destinationRootURL: root,
                        sourceVolumeUUID: volume.volumeUUID,
                        destinationVolumeUUID: SafeDestination.volumeID(at: root),
                        sessionIDs: selectedSessionIDs,
                        namingRule: namingRule,
                        createFormatSubfolders: createFormatSubfolders,
                        verificationMode: verificationMode,
                        autoEjectWhenDone: autoEject && volume.isEjectSupported,
                        maxRetryCount: maxRetryCount,
                        chunkSizeBytes: env.settings.chunkSizeBytes,
                        preserveTimestamps: env.settings.preserveTimestamps,
                        enableHashDedup: enableHashDedup,
                        items: items)
    }
}
