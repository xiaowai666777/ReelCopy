//
//  NamingEditorViewModel.swift
//  ReelCopy（拓卡）
//
//  命名规则编辑器：元素增删启停、拖拽排序、分隔符、序号参数、实时预览与预设保存。
//

import Combine
import SwiftUI
import Foundation

/// 命名元素在编辑器中的行模型
struct NamingTokenRow: Identifiable, Hashable {
    var id: UUID
    var kind: NamingTokenKind
    var isEnabled: Bool
    var customText: String
    var dateFormat: NamingDateFormat
    var sequenceStart: Int
    var sequencePadding: Int

    var displayName: String { kind.displayName }
    var symbolName: String { kind.symbolName }
    var needsText: Bool { kind.requiresText }
    var needsDateFormat: Bool { kind.usesDateFormat }
    var needsSequence: Bool { kind.usesSequence }
}

@MainActor
final class NamingEditorViewModel: ObservableObject {

    private let env: AppEnvironment

    @Published var ruleName: String
    /// 项目名称（「项目名」元素的取值来源），与拷贝设置面板共用同一份持久化设置
    @Published var usernameForProject: String = "" {
        didSet {
            guard usernameForProject != oldValue else { return }
            let value = usernameForProject
            env.updateSettings { $0.projectName = value }
        }
    }
    @Published var tokens: [NamingTokenRow]
    @Published var separator: String
    @Published var previewCount: Int = 3
    @Published var savePresetName: String = ""
    @Published var isShowingSaveSheet: Bool = false
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    /// 当前样本场次（用于预览真实场次名）
    var sampleSession: ShootingSession?

    init(env: AppEnvironment, rule: NamingRule? = nil) {
        self.env = env
        let base = rule ?? env.settings.defaultNamingRule
        self.ruleName = base.name
        self.tokens = base.tokens.map { token in
            NamingTokenRow(id: token.id,
                           kind: token.kind,
                           isEnabled: token.isEnabled,
                           customText: token.customText,
                           dateFormat: token.dateFormat,
                           sequenceStart: token.sequenceStart,
                           sequencePadding: token.sequencePadding)
        }
        self.separator = base.separator
        // 复用拷贝设置面板里已填写的项目名，保证预览与真实落盘一致
        self.usernameForProject = env.settings.projectName
    }

    // MARK: - 组装回规则

    var rule: NamingRule {
        NamingRule(id: env.settings.defaultNamingRule.id,
                   name: ruleName,
                   tokens: tokens.map { row in
                       NamingToken(id: row.id,
                                   kind: row.kind,
                                   isEnabled: row.isEnabled,
                                   customText: row.customText,
                                   dateFormat: row.dateFormat,
                                   sequenceStart: row.sequenceStart,
                                   sequencePadding: row.sequencePadding)
                   },
                   separator: separator,
                   isBuiltIn: false)
    }

    var issues: [String] { env.namingEngine.issues(for: rule) }

    var isUsable: Bool { rule.isUsable }

    var invalidReason: String? { rule.invalidReason }

    // MARK: - 预览（仅目录层级，不预览文件名）

    /// 目录层级预览：只展示「根 / 大类 / 场次 / 格式」四层目录
    var folderLevels: [NamingFolderLevel] {
        env.namingEngine.folderLevels(rootName: "目标根目录",
                                      categoryName: "婚礼摄影",
                                      rule: rule,
                                      session: sampleSession,
                                      volumeName: env.selectedVolume?.name ?? "CARD_A",
                                      projectName: usernameForProject,
                                      formatFolder: "MOV",
                                      dateOverride: env.settings.namingDate)
    }

    /// 场次文件夹名样本（序号递增），只用于确认场次层命名
    var previewFolderNames: [String] {
        env.namingEngine.sessionFolderSamples(rule: rule,
                                              count: max(1, previewCount),
                                              volumeName: env.selectedVolume?.name ?? "CARD_A",
                                              projectName: usernameForProject,
                                              dateOverride: env.settings.namingDate)
    }

    /// 规则里「日期」元素当前使用的日期（来自拷贝面板手填的日期，默认当天）
    var namingDateSummary: String {
        AppSettings.dateText(for: env.settings.namingDate)
    }

    var tokenSummary: String {
        let names = tokens.filter { $0.isEnabled }.map { $0.displayName }
        return names.isEmpty ? "未启用任何元素" : names.joined(separator: " \(separator) ")
    }

    // MARK: - 项目名称

    var trimmedProjectName: String {
        usernameForProject.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 当前规则是否启用「项目名」元素
    var ruleUsesProjectName: Bool {
        tokens.contains { $0.isEnabled && $0.kind == .projectName }
    }

    /// 把「项目名」元素加入规则（插在序号元素之前，否则追加到末尾）
    func addProjectNameToken() {
        guard !ruleUsesProjectName else { return }
        if let index = tokens.firstIndex(where: { $0.kind == .projectName }) {
            // 已存在但被停用：直接启用，避免重复添加
            tokens[index].isEnabled = true
            infoMessage = "已启用「项目名」元素"
            errorMessage = nil
            return
        }
        let token = NamingToken(kind: .projectName)
        let row = NamingTokenRow(id: token.id,
                                 kind: token.kind,
                                 isEnabled: token.isEnabled,
                                 customText: token.customText,
                                 dateFormat: token.dateFormat,
                                 sequenceStart: token.sequenceStart,
                                 sequencePadding: token.sequencePadding)
        if let sequenceIndex = tokens.firstIndex(where: { $0.kind == .sequence }) {
            tokens.insert(row, at: sequenceIndex)
        } else {
            tokens.append(row)
        }
        infoMessage = "已加入「项目名」元素"
        errorMessage = nil
    }

    // MARK: - 元素编辑

    /// 可添加但尚未加入的元素
    var availableKinds: [NamingTokenKind] {
        let used = Set(tokens.map { $0.kind })
        return NamingTokenKind.allCases.filter { !used.contains($0) }
    }

    func addToken(kind: NamingTokenKind) {
        guard !tokens.contains(where: { $0.kind == kind }) else {
            errorMessage = "「\(kind.displayName)」已存在"
            return
        }
        let token = NamingToken(kind: kind)
        tokens.append(NamingTokenRow(id: token.id,
                                     kind: token.kind,
                                     isEnabled: token.isEnabled,
                                     customText: token.customText,
                                     dateFormat: token.dateFormat,
                                     sequenceStart: token.sequenceStart,
                                     sequencePadding: token.sequencePadding))
        errorMessage = nil
    }

    func removeToken(id: UUID) {
        tokens.removeAll { $0.id == id }
    }

    func removeTokens(at offsets: IndexSet) {
        tokens.remove(atOffsets: offsets)
    }

    func toggleToken(id: UUID) {
        guard let index = tokens.firstIndex(where: { $0.id == id }) else { return }
        tokens[index].isEnabled.toggle()
    }

    func updateCustomText(id: UUID, text: String) {
        guard let index = tokens.firstIndex(where: { $0.id == id }) else { return }
        tokens[index].customText = text
    }

    func updateDateFormat(id: UUID, format: NamingDateFormat) {
        guard let index = tokens.firstIndex(where: { $0.id == id }) else { return }
        tokens[index].dateFormat = format
    }

    func updateSequence(id: UUID, start: Int?, padding: Int?) {
        guard let index = tokens.firstIndex(where: { $0.id == id }) else { return }
        if let start { tokens[index].sequenceStart = max(0, start) }
        if let padding { tokens[index].sequencePadding = max(1, min(8, padding)) }
    }

    /// 拖拽排序
    func move(fromOffsets: IndexSet, toOffset: Int) {
        tokens.move(fromOffsets: fromOffsets, toOffset: toOffset)
    }

    func moveToken(from index: Int, to destination: Int) {
        guard tokens.indices.contains(index) else { return }
        let target = max(0, min(tokens.count, destination))
        let item = tokens.remove(at: index)
        tokens.insert(item, at: target > index ? target - 1 : target)
    }

    func moveUp(id: UUID) {
        guard let index = tokens.firstIndex(where: { $0.id == id }), index > 0 else { return }
        tokens.swapAt(index, index - 1)
    }

    func moveDown(id: UUID) {
        guard let index = tokens.firstIndex(where: { $0.id == id }), index < tokens.count - 1 else { return }
        tokens.swapAt(index, index + 1)
    }

    // MARK: - 规则级操作

    func applyPreset(_ preset: NamingRule) {
        ruleName = preset.name
        separator = preset.separator
        tokens = preset.tokens.map { token in
            NamingTokenRow(id: token.id,
                           kind: token.kind,
                           isEnabled: token.isEnabled,
                           customText: token.customText,
                           dateFormat: token.dateFormat,
                           sequenceStart: token.sequenceStart,
                           sequencePadding: token.sequencePadding)
        }
        infoMessage = "已载入预设「\(preset.name)」"
    }

    func reset() {
        let base = NamingRule.defaultRule()
        ruleName = base.name
        separator = base.separator
        tokens = base.tokens.map { token in
            NamingTokenRow(id: token.id,
                           kind: token.kind,
                           isEnabled: token.isEnabled,
                           customText: token.customText,
                           dateFormat: token.dateFormat,
                           sequenceStart: token.sequenceStart,
                           sequencePadding: token.sequencePadding)
        }
        infoMessage = "已重置为默认规则"
    }

    func applyAsDefault() {
        guard isUsable else {
            errorMessage = invalidReason ?? "命名规则不可用"
            return
        }
        let currentRule = rule
        env.updateSettings { settings in
            settings.defaultNamingRule = currentRule
        }
        infoMessage = "已设为默认命名规则"
        errorMessage = nil
    }

    func savePreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "预设名称不能为空"
            return
        }
        guard isUsable else {
            errorMessage = invalidReason ?? "命名规则不可用"
            return
        }
        var preset = rule
        preset.name = trimmed
        preset.isBuiltIn = false
        env.updateSettings { settings in
            if let index = settings.namingPresets.firstIndex(where: { $0.name == trimmed }) {
                settings.namingPresets[index] = preset
            } else {
                settings.namingPresets.append(preset)
            }
        }
        savePresetName = ""
        isShowingSaveSheet = false
        infoMessage = "已保存预设「\(trimmed)」"
        errorMessage = nil
    }

    var presets: [NamingRule] { NamingRule.builtInPresets + env.settings.namingPresets }
}
