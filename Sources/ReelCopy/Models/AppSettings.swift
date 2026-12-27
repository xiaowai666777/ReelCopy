//
//  AppSettings.swift
//  ReelCopy（拓卡）
//
//  用户设置：目标根目录、场次间隔阈值、格式子文件夹策略、校验模式、命名预设等。
//  采用 UserDefaults(JSON) 持久化，解码时对缺省字段做容错。
//

import Foundation

struct AppSettings: Codable, Hashable {

    // MARK: - 目标目录

    /// 默认目标根目录
    var defaultTargetRootPath: String?
    /// 最近使用的目标目录（最多保留 8 个）
    var recentTargetPaths: [String]

    // MARK: - 场次分类

    /// 单日内拆分场次的时间间隔阈值（秒），默认 2 小时
    var sessionGapSeconds: TimeInterval

    // MARK: - 目录与命名

    var formatSubfolderPolicy: FormatSubfolderPolicy
    /// 格式子文件夹策略为「每次询问」时，上一次的回答（是否按格式再分子文件夹）
    var formatSubfolderSingleAsk: Bool
    var defaultNamingRule: NamingRule
    var namingPresets: [NamingRule]
    /// 上次填写的项目名称（「项目名」元素的取值来源），空字符串表示未填写
    var projectName: String

    // MARK: - 拷贝与校验

    var verificationMode: VerificationMode
    var maxRetryCount: Int
    var chunkSizeBytes: Int
    /// 拷贝后保留源文件的修改时间
    var preserveTimestamps: Bool

    // MARK: - 扫描

    var showHiddenFiles: Bool
    var enableThumbnails: Bool
    /// 目标库哈希去重（文件名 + SHA-256）
    var enableHashDedup: Bool
    /// 命名 / 导出使用的日期文本（yyyy-MM-dd）。空串表示「跟随当天」，
    /// 用户可手填任意合法日期，改动会持久化并真实用于生成文件夹名。
    var namingDateText: String

    // MARK: - 收尾

    /// 拷贝校验全部完成后安全弹出存储卡
    var autoEjectWhenDone: Bool

    // MARK: - 会话状态

    var lastSelectedVolumeID: String?

    // MARK: - 常量

    static let storageKey = "ReelCopy.AppSettings.v1"

    /// 间隔阈值可调范围：1 分钟 – 24 小时
    static let sessionGapRange: ClosedRange<TimeInterval> = 60...86_400

    static let defaultChunkSize = 4 * 1024 * 1024

    static var `default`: AppSettings {
        AppSettings(
            defaultTargetRootPath: nil,
            recentTargetPaths: [],
            sessionGapSeconds: 2 * 3600,
            formatSubfolderPolicy: .ask,
            formatSubfolderSingleAsk: true,
            defaultNamingRule: NamingRule.defaultRule(),
            namingPresets: [],
            projectName: "",
            verificationMode: .sha256,
            maxRetryCount: 3,
            chunkSizeBytes: AppSettings.defaultChunkSize,
            preserveTimestamps: true,
            showHiddenFiles: false,
            enableThumbnails: true,
            enableHashDedup: true,
            namingDateText: "",
            autoEjectWhenDone: false,
            lastSelectedVolumeID: nil
        )
    }

    // MARK: - 派生

    var sessionGapMinutes: Int {
        Int((sessionGapSeconds / 60).rounded())
    }

    var sessionGapText: String {
        let seconds = Int(sessionGapSeconds.rounded())
        if seconds % 3600 == 0 { return "\(seconds / 3600) 小时" }
        if seconds % 60 == 0 { return "\(seconds / 60) 分钟" }
        return "\(seconds) 秒"
    }

    var defaultTargetRootURL: URL? {
        guard let defaultTargetRootPath, !defaultTargetRootPath.isEmpty else { return nil }
        return URL(fileURLWithPath: defaultTargetRootPath, isDirectory: true)
    }

    // MARK: - 命名日期

    /// 命名 / 导出「日期」元素的最终取值：优先用户手填且合法的日期，
    /// 空串或非法文本一律回退到当天。
    var namingDate: Date {
        AppSettings.date(from: namingDateText) ?? Date()
    }

    /// 供界面展示的日期文本：手填值非法时展示当天（与真实生成文件夹名的取值一致）
    var namingDateDisplayText: String {
        if let parsed = AppSettings.date(from: namingDateText) {
            return AppSettings.dateText(for: parsed)
        }
        return AppSettings.dateText(for: Date())
    }

    static func dateText(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 严格解析 yyyy-MM-dd：既要求格式匹配，也要求真实存在该日期（拒绝 2026-02-30）
    static func date(from text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: trimmed) else { return nil }
        // 回读校验，确保不与输入发生偏移（例如 2026-13-01）
        guard formatter.string(from: date) == trimmed else { return nil }
        return date
    }

    var recentTargetURLs: [URL] {
        recentTargetPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // MARK: - 持久化

    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return .default
        }
        return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: AppSettings.storageKey)
    }

    // MARK: - 容错解码

    private enum CodingKeys: String, CodingKey {
        case defaultTargetRootPath
        case recentTargetPaths
        case sessionGapSeconds
        case formatSubfolderPolicy
        case formatSubfolderSingleAsk
        case defaultNamingRule
        case namingPresets
        case projectName
        case verificationMode
        case maxRetryCount
        case chunkSizeBytes
        case preserveTimestamps
        case showHiddenFiles
        case enableThumbnails
        case enableHashDedup
        case namingDateText
        case autoEjectWhenDone
        case lastSelectedVolumeID
    }

    init(defaultTargetRootPath: String?,
         recentTargetPaths: [String],
         sessionGapSeconds: TimeInterval,
         formatSubfolderPolicy: FormatSubfolderPolicy,
         formatSubfolderSingleAsk: Bool,
         defaultNamingRule: NamingRule,
         namingPresets: [NamingRule],
         projectName: String,
         verificationMode: VerificationMode,
         maxRetryCount: Int,
         chunkSizeBytes: Int,
         preserveTimestamps: Bool,
         showHiddenFiles: Bool,
         enableThumbnails: Bool,
         enableHashDedup: Bool,
         namingDateText: String,
         autoEjectWhenDone: Bool,
         lastSelectedVolumeID: String?) {
        self.defaultTargetRootPath = defaultTargetRootPath
        self.recentTargetPaths = recentTargetPaths
        self.sessionGapSeconds = sessionGapSeconds
        self.formatSubfolderPolicy = formatSubfolderPolicy
        self.formatSubfolderSingleAsk = formatSubfolderSingleAsk
        self.defaultNamingRule = defaultNamingRule
        self.namingPresets = namingPresets
        self.projectName = projectName
        self.verificationMode = verificationMode
        self.maxRetryCount = maxRetryCount
        self.chunkSizeBytes = chunkSizeBytes
        self.preserveTimestamps = preserveTimestamps
        self.showHiddenFiles = showHiddenFiles
        self.enableThumbnails = enableThumbnails
        self.enableHashDedup = enableHashDedup
        self.namingDateText = namingDateText
        self.autoEjectWhenDone = autoEjectWhenDone
        self.lastSelectedVolumeID = lastSelectedVolumeID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings.default

        defaultTargetRootPath = try container.decodeIfPresent(String.self, forKey: .defaultTargetRootPath)
        recentTargetPaths = try container.decodeIfPresent([String].self, forKey: .recentTargetPaths) ?? []
        sessionGapSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .sessionGapSeconds) ?? fallback.sessionGapSeconds
        formatSubfolderPolicy = try container.decodeIfPresent(FormatSubfolderPolicy.self, forKey: .formatSubfolderPolicy) ?? fallback.formatSubfolderPolicy
        formatSubfolderSingleAsk = try container.decodeIfPresent(Bool.self, forKey: .formatSubfolderSingleAsk) ?? fallback.formatSubfolderSingleAsk
        defaultNamingRule = try container.decodeIfPresent(NamingRule.self, forKey: .defaultNamingRule) ?? fallback.defaultNamingRule
        // 迁移：内置预设由 NamingRule.builtInPresets 单独提供，持久化层只保留用户自定义项，
        // 过滤历史版本写入的内置副本，避免预设列表出现重复项。
        let storedPresets = try container.decodeIfPresent([NamingRule].self, forKey: .namingPresets) ?? []
        namingPresets = storedPresets.filter { !$0.isBuiltIn }
        projectName = try container.decodeIfPresent(String.self, forKey: .projectName) ?? ""
        verificationMode = try container.decodeIfPresent(VerificationMode.self, forKey: .verificationMode) ?? fallback.verificationMode
        maxRetryCount = try container.decodeIfPresent(Int.self, forKey: .maxRetryCount) ?? fallback.maxRetryCount
        chunkSizeBytes = try container.decodeIfPresent(Int.self, forKey: .chunkSizeBytes) ?? fallback.chunkSizeBytes
        preserveTimestamps = try container.decodeIfPresent(Bool.self, forKey: .preserveTimestamps) ?? fallback.preserveTimestamps
        showHiddenFiles = try container.decodeIfPresent(Bool.self, forKey: .showHiddenFiles) ?? fallback.showHiddenFiles
        enableThumbnails = try container.decodeIfPresent(Bool.self, forKey: .enableThumbnails) ?? fallback.enableThumbnails
        enableHashDedup = try container.decodeIfPresent(Bool.self, forKey: .enableHashDedup) ?? fallback.enableHashDedup
        namingDateText = try container.decodeIfPresent(String.self, forKey: .namingDateText) ?? fallback.namingDateText
        autoEjectWhenDone = try container.decodeIfPresent(Bool.self, forKey: .autoEjectWhenDone) ?? fallback.autoEjectWhenDone
        lastSelectedVolumeID = try container.decodeIfPresent(String.self, forKey: .lastSelectedVolumeID)

        // 阈值越界修正
        sessionGapSeconds = min(max(sessionGapSeconds, AppSettings.sessionGapRange.lowerBound),
                                AppSettings.sessionGapRange.upperBound)
        maxRetryCount = min(max(maxRetryCount, 1), 10)
    }
}
