//
//  PresetViewModel.swift
//  ReelCopy（拓卡）
//
//  命名预设：内置模板 + 自定义预设的浏览、应用、重命名、删除。
//

import Combine
import Foundation

@MainActor
final class PresetViewModel: ObservableObject {

    private let env: AppEnvironment

    @Published var selectedPresetID: UUID?
    @Published var searchText: String = ""
    @Published var editingName: String = ""
    @Published var isEditingName: Bool = false
    @Published var errorMessage: String?
    @Published var infoMessage: String?

    /// 内置预设（会话内缓存，保证 id 稳定）
    let builtInPresets: [NamingRule]

    init(env: AppEnvironment) {
        self.env = env
        self.builtInPresets = NamingRule.builtInPresets
    }

    // MARK: - 数据

    var customPresets: [NamingRule] { env.settings.namingPresets }

    var allPresets: [NamingRule] { builtInPresets + customPresets }

    var filteredPresets: [NamingRule] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return allPresets }
        return allPresets.filter {
            $0.name.lowercased().contains(keyword) || $0.previewText.lowercased().contains(keyword)
        }
    }

    var selectedPreset: NamingRule? {
        guard let id = selectedPresetID else { return nil }
        return allPresets.first { $0.id == id }
    }

    var defaultRuleID: UUID { env.settings.defaultNamingRule.id }

    func isDefault(_ rule: NamingRule) -> Bool {
        env.settings.defaultNamingRule.id == rule.id
    }

    var isEmpty: Bool { filteredPresets.isEmpty }

    // MARK: - 操作

    func apply(_ rule: NamingRule) {
        env.updateSettings { settings in
            settings.defaultNamingRule = rule
        }
        selectedPresetID = rule.id
        infoMessage = "已将「\(rule.name)」设为默认命名规则"
    }

    func duplicate(_ rule: NamingRule) {
        let name = "\(rule.name) 副本"
        let copy = rule.copied(asNewName: name)
        env.updateSettings { settings in
            settings.namingPresets.append(copy)
        }
        selectedPresetID = copy.id
        infoMessage = "已新增预设「\(name)」"
    }

    func addPreset(_ rule: NamingRule) {
        var rule = rule
        rule.isBuiltIn = false
        env.updateSettings { settings in
            settings.namingPresets.append(rule)
        }
        selectedPresetID = rule.id
        infoMessage = "已保存预设「\(rule.name)」"
    }

    func beginRename(_ rule: NamingRule) {
        guard !rule.isBuiltIn else {
            errorMessage = "内置预设不可重命名，请先复制一份"
            return
        }
        selectedPresetID = rule.id
        editingName = rule.name
        isEditingName = true
    }

    func commitRename() {
        guard let rule = selectedPreset, !rule.isBuiltIn else {
            isEditingName = false
            return
        }
        let name = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            errorMessage = "名称不能为空"
            return
        }
        let id = rule.id
        env.updateSettings { settings in
            if let index = settings.namingPresets.firstIndex(where: { $0.id == id }) {
                settings.namingPresets[index].name = name
            }
            if settings.defaultNamingRule.id == id {
                settings.defaultNamingRule.name = name
            }
        }
        isEditingName = false
        infoMessage = "已重命名为「\(name)」"
    }

    func cancelRename() {
        isEditingName = false
        editingName = ""
    }

    func delete(_ rule: NamingRule) {
        guard !rule.isBuiltIn else {
            errorMessage = "内置预设不可删除"
            return
        }
        let id = rule.id
        env.updateSettings { settings in
            settings.namingPresets.removeAll { $0.id == id }
        }
        if selectedPresetID == id { selectedPresetID = nil }
        infoMessage = "已删除预设「\(rule.name)」"
    }

    func deleteSelected() {
        guard let rule = selectedPreset else { return }
        delete(rule)
    }

    /// 供命名编辑器载入的规则
    func ruleForEditing(_ rule: NamingRule) -> NamingRule {
        rule
    }
}
