//
//  NamingEngine.swift
//  ReelCopy（拓卡）
//
//  命名引擎：元素组合渲染 → 非法字符清洗 → 序号生成 → 批次内冲突消解。
//  命名规则只作用于「场次文件夹」名称，绝不改写文件名：
//  落盘结构为 目标根目录 / 大类（手动选择，可空） / 场次文件夹（命名规则生成） / 格式子文件夹（按策略，可空） / 相机原始文件名。
//

import Foundation

// MARK: - 渲染上下文

struct NamingContext {
    var session: ShootingSession?
    var asset: MediaAsset?
    /// 场次内序号（1 起），与 token.sequenceStart 叠加
    var sequence: Int
    var projectName: String
    var volumeName: String
    var formatExtension: String
    /// 日期 / 时间元素的取时基准
    var referenceDate: Date

    init(session: ShootingSession? = nil,
         asset: MediaAsset? = nil,
         sequence: Int = 1,
         projectName: String = "",
         volumeName: String = "",
         formatExtension: String = "",
         referenceDate: Date? = nil) {
        self.session = session
        self.asset = asset
        self.sequence = max(1, sequence)
        self.projectName = projectName
        self.volumeName = volumeName
        self.formatExtension = formatExtension
        self.referenceDate = referenceDate ?? asset?.captureDate ?? session?.startTime ?? Date()
    }
}

// MARK: - 命名计划

/// 单个素材的落盘计划（相对目标根目录的路径）
struct NamingPlanItem: Identifiable, Hashable {
    let asset: MediaAsset
    let sessionID: UUID?
    let relativePath: String

    var id: String { asset.id }

    var fileName: String {
        URL(fileURLWithPath: relativePath).lastPathComponent
    }

    var folderPath: String {
        let directory = URL(fileURLWithPath: relativePath).deletingLastPathComponent().path
        return directory == "/" ? "" : directory
    }
}

// MARK: - 目录层级（预览用）

/// 预览用目录层级：只表达「根 / 大类 / 场次 / 格式」四层目录，不表达文件名
struct NamingFolderLevel: Identifiable, Hashable {

    enum Source {
        /// 目标根目录
        case root
        /// 用户在根目录下选择（或新建）的大类
        case category
        /// 命名规则生成的场次文件夹
        case session
        /// 按格式策略生成的子文件夹
        case format
    }

    let id: Int
    let depth: Int
    let name: String
    let source: Source
    let note: String

    /// 是否由命名规则生成（唯一受规则影响的一层）
    var isRuleGenerated: Bool { source == .session }

    var symbolName: String {
        switch source {
        case .root: return "externaldrive"
        case .category: return "folder.fill"
        case .session: return "square.stack.3d.up.fill"
        case .format: return "doc.on.doc.fill"
        }
    }
}

// MARK: - 引擎

final class NamingEngine: @unchecked Sendable {

    /// 单段（文件名 / 目录名）最大字符数，避免超出文件系统限制
    static let maxComponentLength = 180

    private static let illegalCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|")
    private static let trimmedCharacters = CharacterSet(charactersIn: " .-_")

    private let calendar: Calendar
    private let formatterLock = NSLock()
    private var formatterCache: [String: DateFormatter] = [:]

    init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    // MARK: - 渲染

    /// 按规则渲染完整文本（不含扩展名）
    func render(rule: NamingRule, context: NamingContext) -> String {
        let tokens = rule.enabledTokens
        guard !tokens.isEmpty else { return "" }

        let separator = rule.separator
        var parts: [String] = []

        for token in tokens {
            let value = render(token: token, context: context)
            guard !value.isEmpty else { continue }
            parts.append(value)
        }

        var text = parts.joined(separator: separator)
        text = sanitize(text)

        if !separator.isEmpty {
            while text.contains(separator + separator) {
                text = text.replacingOccurrences(of: separator + separator, with: separator)
            }
            while text.hasPrefix(separator) {
                text.removeFirst(separator.count)
            }
            while text.hasSuffix(separator) {
                text.removeLast(separator.count)
            }
        }
        return text
    }

    /// 单个元素渲染
    func render(token: NamingToken, context: NamingContext) -> String {
        switch token.kind {
        case .date:
            return dateText(format: token.dateFormat, date: context.referenceDate)

        case .time:
            return dateText(pattern: "HHmmss", date: context.referenceDate)

        case .sessionName:
            let raw = context.session?.name ?? ""
            return sanitize(raw)

        case .customText:
            return sanitize(token.customText)

        case .projectName:
            // 项目名唯一取值来源是拷贝设置面板的「项目名称」输入框；
            // 未填写时该段不产生任何内容（return "" 由 render(rule:) 跳过，
            // 也因此不会留下多余分隔符），绝不回退成「项目」等占位文字。
            let project = context.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            return project.isEmpty ? "" : sanitize(project)

        case .cameraModel:
            return sanitize(context.asset?.cameraModel ?? "")

        case .volumeName:
            return sanitize(context.volumeName)

        case .format:
            return sanitize(context.formatExtension.lowercased())

        case .sequence:
            let value = token.sequenceStart + max(0, context.sequence - 1)
            let padding = min(8, max(1, token.sequencePadding))
            return String(format: "%0\(padding)d", value)
        }
    }

    private func dateText(format: NamingDateFormat, date: Date) -> String {
        dateText(pattern: format.pattern, date: date)
    }

    private func dateText(pattern: String, date: Date) -> String {
        formatterLock.lock()
        let formatter: DateFormatter
        if let cached = formatterCache[pattern] {
            formatter = cached
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "en_US_POSIX")
            created.timeZone = calendar.timeZone
            created.dateFormat = pattern
            formatterCache[pattern] = created
            formatter = created
        }
        formatterLock.unlock()
        return formatter.string(from: date)
    }

    // MARK: - 文件名 / 目录名

    /// 素材落盘文件名：严格保持相机原始文件名（含原始扩展名与大小写），
    /// 仅当目标目录内已存在同名文件时追加 _1、_2 后缀，绝不套用命名模板。
    func originalFileName(for asset: MediaAsset, takenNames: inout Set<String>) -> String {
        // Folder sanitization trims leading underscores and hyphens, both common in camera filenames.
        let file = asset.fileName
        if takenNames.insert(file.lowercased()).inserted { return file }
        let ext = asset.url.pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        let stem = String(file.dropLast(suffix.count))
        var number = 1
        while true {
            let ending = "_\(number)" + suffix
            let name = Self.byteLimited(stem, limit: max(1, 255 - ending.utf8.count)) + ending
            if takenNames.insert(name.lowercased()).inserted { return name }
            number += 1
        }
    }

    private static func byteLimited(_ text: String, limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var result = ""
        var remaining = limit
        for character in text {
            remaining -= character.utf8.count
            if remaining < 0 { break }
            result.append(character)
        }
        return result
    }

    /// 场次目录名（不含扩展名语义）
    /// - Parameter dateOverride: 「日期」元素使用的日期（用户在设置里手填的日期）；
    ///   传 nil 时退回场次拍摄时间。命名规则里的日期元素一律以此为准，
    ///   保证界面上看到的日期与真实落盘的文件夹名完全一致。
    func folderName(for session: ShootingSession?,
                    rule: NamingRule,
                    volumeName: String,
                    projectName: String = "",
                    dateOverride: Date? = nil) -> String {
        let context = NamingContext(session: session,
                                    sequence: 1,
                                    projectName: projectName,
                                    volumeName: volumeName,
                                    referenceDate: dateOverride ?? session?.startTime ?? session?.date ?? Date())
        var name = render(rule: rule, context: context)
        if name.isEmpty, let session {
            name = sanitize(session.name)
        }
        if name.isEmpty {
            name = "未命名场次"
        }
        return name
    }

    // MARK: - 冲突消解

    /// 在已有集合中生成唯一名（同名追加 _1、_2…，比较不区分大小写）
    func uniqueName(base: String, extension ext: String, taken: Set<String>) -> String {
        var set = taken
        return uniqueName(base: base, extension: ext, taken: &set)
    }

    func uniqueName(base: String, extension ext: String, taken: inout Set<String>) -> String {
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var stem = base
        if !ext.isEmpty, stem.lowercased().hasSuffix(suffix.lowercased()) {
            stem = String(stem.dropLast(suffix.count))
        }
        if stem.isEmpty { stem = "未命名" }

        var candidate = stem + suffix
        var counter = 1
        while taken.contains(candidate.lowercased()) {
            candidate = "\(stem)_\(counter)\(suffix)"
            counter += 1
        }
        taken.insert(candidate.lowercased())
        return candidate
    }

    // MARK: - 批量计划

    /// 为一批素材生成目标相对路径。
    /// 结构：大类（可空）/ 场次文件夹（命名规则生成）/ 格式子文件夹（按策略，可空）/ 相机原始文件名。
    /// 目录内部重名时场次文件夹追加 _1、文件名追加 _1/_2；文件名本身永不被规则改写。
    func makePlan(assets: [MediaAsset],
                  sessions: [ShootingSession],
                  rule: NamingRule,
                  volumeName: String,
                  projectName: String = "",
                  category: String = "",
                  createFormatSubfolders: Bool = false,
                  dateOverride: Date? = nil) -> [NamingPlanItem] {
        let assetIDs = Set(assets.map(\.id))
        let orderedSessions = sessions.sorted(by: SessionClassifier.sessionOrder)
        let categoryFolder = sanitize(category)

        var takenFolders = Set<String>()
        var takenByFolder: [String: Set<String>] = [:]
        var plan: [NamingPlanItem] = []
        var handled = Set<String>()
        plan.reserveCapacity(assets.count)

        /// 拼装目录：大类（可空）/ 场次 / 格式（可空）
        func directoryPath(sessionFolder: String, asset: MediaAsset) -> String {
            var parts: [String] = []
            if !categoryFolder.isEmpty { parts.append(categoryFolder) }
            parts.append(sessionFolder)
            if createFormatSubfolders {
                let formatFolder = formatSubfolder(for: asset)
                if !formatFolder.isEmpty { parts.append(formatFolder) }
            }
            return parts.joined(separator: "/")
        }

        for session in orderedSessions {
            let sessionAssets = session.assets
                .filter { assetIDs.contains($0.id) }
                .sorted(by: SessionClassifier.assetOrder)
            guard !sessionAssets.isEmpty else { continue }

            var baseFolder = folderName(for: session,
                                        rule: rule,
                                        volumeName: volumeName,
                                        projectName: projectName,
                                        dateOverride: dateOverride)
            if baseFolder.isEmpty { baseFolder = sanitize(session.name) }
            let folder = uniqueName(base: baseFolder, extension: "", taken: &takenFolders)

            for asset in sessionAssets where handled.insert(asset.id).inserted {
                let directory = directoryPath(sessionFolder: folder, asset: asset)
                let name = originalFileName(for: asset, takenNames: &takenByFolder[directory, default: []])

                plan.append(NamingPlanItem(asset: asset,
                                           sessionID: session.id,
                                           relativePath: "\(directory)/\(name)"))
            }
        }

        // 未归属任何场次的素材：归入「未分类」目录（固定名，同样不使用命名规则）
        let orphans = assets.filter { !handled.contains($0.id) }.sorted(by: SessionClassifier.assetOrder)
        if !orphans.isEmpty {
            let folder = uniqueName(base: "未分类", extension: "", taken: &takenFolders)
            for asset in orphans where handled.insert(asset.id).inserted {
                let directory = directoryPath(sessionFolder: folder, asset: asset)
                let name = originalFileName(for: asset, takenNames: &takenByFolder[directory, default: []])
                plan.append(NamingPlanItem(asset: asset,
                                           sessionID: nil,
                                           relativePath: "\(directory)/\(name)"))
            }
        }

        return plan
    }

    /// 格式子目录名：直接用扩展名大写（MOV / JPG / ARW），与相机卡习惯一致
    func formatSubfolder(for asset: MediaAsset) -> String {
        let ext = asset.fileExtension.uppercased()
        return ext.isEmpty ? asset.kind.displayName : ext
    }

    // MARK: - 清洗

    /// 去掉文件系统非法字符与控制字符，压缩空白，裁剪首尾空白与点号
    func sanitize(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }

        var text = raw.replacingOccurrences(of: "\u{0}", with: "")
        text = text.components(separatedBy: Self.illegalCharacters).joined(separator: "-")
        text = text.components(separatedBy: .controlCharacters).joined(separator: "")
        text = text.components(separatedBy: .newlines).joined(separator: " ")
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        text = text.trimmingCharacters(in: Self.trimmedCharacters)

        if text.count > Self.maxComponentLength {
            text = String(text.prefix(Self.maxComponentLength))
            text = text.trimmingCharacters(in: Self.trimmedCharacters)
        }

        text = Self.byteLimited(text, limit: 240)
        // 保留字 / 纯点号兜底
        if text.isEmpty || text == "." || text == ".." {
            return ""
        }
        return text
    }

    /// 规则可用性问题（供 UI 即时提示）
    func issues(for rule: NamingRule) -> [String] {
        var issues: [String] = []
        if rule.enabledTokens.isEmpty {
            issues.append("至少启用一个命名元素")
        }
        if let pending = rule.enabledTokens.first(where: { $0.needsConfiguration }) {
            issues.append("「\(pending.displayName)」需要填写内容")
        }
        if rule.enabledTokens.allSatisfy({ $0.kind != .sequence }) {
            issues.append("提示：命名规则只影响场次文件夹名；未启用序号时，若多个场次生成同名文件夹将自动追加 _1")
        }
        return issues
    }

    // MARK: - 预览（仅目录层级）

    /// 目录层级预览：只展示「根 / 大类 / 场次 / 格式」四层目录。
    /// 文件名不参与预览——落盘时一律保持相机原始文件名。
    func folderLevels(rootName: String,
                      categoryName: String,
                      rule: NamingRule,
                      session: ShootingSession?,
                      volumeName: String,
                      projectName: String = "",
                      formatFolder: String = "",
                      dateOverride: Date? = nil) -> [NamingFolderLevel] {
        var levels: [NamingFolderLevel] = []
        let root = sanitize(rootName).isEmpty ? "目标根目录" : sanitize(rootName)
        levels.append(NamingFolderLevel(id: 0,
                                        depth: 0,
                                        name: root,
                                        source: .root,
                                        note: "目标根目录"))

        let category = sanitize(categoryName)
        if !category.isEmpty {
            levels.append(NamingFolderLevel(id: 1,
                                            depth: levels.count,
                                            name: category,
                                            source: .category,
                                            note: "手动选择的大类"))
        }

        var sessionFolder = folderName(for: session,
                                       rule: rule,
                                       volumeName: volumeName,
                                       projectName: projectName,
                                       dateOverride: dateOverride)
        if sessionFolder.isEmpty { sessionFolder = "未命名场次" }
        levels.append(NamingFolderLevel(id: 2,
                                        depth: levels.count,
                                        name: sessionFolder,
                                        source: .session,
                                        note: "命名规则生成（仅此层受规则影响）"))

        let format = sanitize(formatFolder)
        if !format.isEmpty {
            levels.append(NamingFolderLevel(id: 3,
                                            depth: levels.count,
                                            name: format,
                                            source: .format,
                                            note: "按格式策略创建"))
        }
        return levels
    }

    /// 仅生成「场次文件夹」名称样本（不同序号），用于编辑器预览
    func sessionFolderSamples(rule: NamingRule,
                             count: Int,
                             volumeName: String,
                             projectName: String = "",
                             dateOverride: Date? = nil) -> [String] {
        guard count > 0 else { return [] }
        return (1...count).map { index in
            let context = NamingContext(sequence: index,
                                        projectName: projectName,
                                        volumeName: volumeName,
                                        referenceDate: dateOverride ?? Date())
            let name = render(rule: rule, context: context)
            return name.isEmpty ? "未命名场次" : name
        }
    }
}
