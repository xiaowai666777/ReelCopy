//
//  NamingRule.swift
//  ReelCopy（拓卡）
//
//  命名规则：Token 有序组合 + 分隔符，支持内置预设与用户预设。
//  真正的文件名渲染由 Services/NamingEngine 完成，本文件仅提供数据结构与示例预览。
//

import Foundation

struct NamingRule: Identifiable, Hashable, Codable {

    let id: UUID
    var name: String
    var tokens: [NamingToken]
    /// 元素之间的连接符，可为空字符串
    var separator: String
    /// 内置预设不可删除
    var isBuiltIn: Bool

    init(id: UUID = UUID(),
         name: String,
         tokens: [NamingToken] = NamingToken.defaultTokens(),
         separator: String = "_",
         isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.tokens = tokens
        self.separator = separator
        self.isBuiltIn = isBuiltIn
    }

    // MARK: - 派生

    var enabledTokens: [NamingToken] {
        tokens.filter { $0.isEnabled }
    }

    /// 规则是否可用（至少一个元素，且可配置元素均已填写）
    var isUsable: Bool {
        !enabledTokens.isEmpty && !enabledTokens.contains { $0.needsConfiguration }
    }

    /// 不可用原因
    var invalidReason: String? {
        if enabledTokens.isEmpty { return "至少启用一个命名元素" }
        if let pending = enabledTokens.first(where: { $0.needsConfiguration }) {
            return "「\(pending.displayName)」需要填写内容"
        }
        return nil
    }

    /// 示例文本（以当前时间与示例值渲染场次文件夹名，用于规则编辑器预览）
    /// 注意：该文本只用于「场次文件夹」命名，不会作用于文件名
    var previewText: String {
        let now = Date()
        let parts = enabledTokens.map { token -> String in
            if token.kind == .date {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = token.dateFormat.pattern
                return formatter.string(from: now)
            }
            return token.sampleValue
        }
        return parts.joined(separator: separator)
    }

    var summaryText: String {
        let names = enabledTokens.map { $0.displayName }
        return names.isEmpty ? "未配置" : names.joined(separator: " \(separator) ")
    }

    // MARK: - 预设

    static func defaultRule() -> NamingRule {
        NamingRule(
            name: "日期_场次名",
            tokens: [
                NamingToken(kind: .date, dateFormat: .yearMonthDay),
                NamingToken(kind: .sessionName)
            ],
            separator: "_",
            isBuiltIn: true
        )
    }

    static var builtInPresets: [NamingRule] {
        [
            defaultRule(),
            NamingRule(
                name: "日期_场次_序号",
                tokens: [
                    NamingToken(kind: .date, dateFormat: .compactDate),
                    NamingToken(kind: .sessionName),
                    NamingToken(kind: .sequence)
                ],
                separator: "_",
                isBuiltIn: true
            ),
            NamingRule(
                name: "项目_相机_序号",
                tokens: [
                    NamingToken(kind: .projectName),
                    NamingToken(kind: .cameraModel),
                    NamingToken(kind: .sequence)
                ],
                separator: "-",
                isBuiltIn: true
            ),
            NamingRule(
                name: "日期时间_卡名",
                tokens: [
                    NamingToken(kind: .date, dateFormat: .yearMonthDayTime),
                    NamingToken(kind: .volumeName)
                ],
                separator: "_",
                isBuiltIn: true
            )
        ]
    }

    // MARK: - 编辑操作

    /// 复制为新预设（用于「另存为」）
    func copied(asNewName newName: String) -> NamingRule {
        NamingRule(
            name: newName,
            tokens: tokens.map { token in
                NamingToken(
                    kind: token.kind,
                    isEnabled: token.isEnabled,
                    customText: token.customText,
                    dateFormat: token.dateFormat,
                    sequenceStart: token.sequenceStart,
                    sequencePadding: token.sequencePadding
                )
            },
            separator: separator,
            isBuiltIn: false
        )
    }

    /// Token 顺序调整
    mutating func moveToken(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.compactMap { tokens.indices.contains($0) ? tokens[$0] : nil }
        let adjusted = destination - source.filter { $0 < destination }.count
        for index in source.reversed() where tokens.indices.contains(index) { tokens.remove(at: index) }
        tokens.insert(contentsOf: moving, at: min(max(0, adjusted), tokens.count))
    }
}
