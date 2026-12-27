//
//  PresetsView.swift
//  ReelCopy（拓卡）
//
//  命名预设：内置模板与自定义预设，支持应用为默认、复制、重命名、删除、进入编辑器。
//

import SwiftUI

struct PresetsView: View {
    @ObservedObject var model: PresetViewModel
    @ObservedObject var workspace: WorkspaceViewModel
    @EnvironmentObject private var env: AppEnvironment
    /// 待确认删除的预设（自绘按钮 + 确认弹窗，不再使用 popover / NSMenu）
    @State private var pendingDelete: NamingRule?
    @FocusState private var nameFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.isEmpty {
                EmptyStateView(symbolName: "slider.horizontal.3",
                               title: "没有匹配的预设",
                               message: "点击「新建预设」打开命名规则编辑器，自由拖拽组合日期、场次、项目、相机、序号等元素。",
                               actionTitle: "新建预设",
                               action: { workspace.openNamingEditorForPresets() })
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        sectionHeader("内置预设", count: model.builtInPresets.count)
                        builtInNote
                        ForEach(model.builtInPresets) { rule in
                            presetRow(rule)
                        }
                        if !model.customPresets.isEmpty {
                            sectionHeader("自定义预设", count: model.customPresets.count)
                            ForEach(model.customPresets) { rule in
                                presetRow(rule)
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("删除预设", isPresented: Binding(get: { pendingDelete != nil },
                                              set: { if !$0 { pendingDelete = nil } })) {
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("删除", role: .destructive) {
                if let rule = pendingDelete { model.delete(rule) }
                pendingDelete = nil
            }
        } message: {
            Text("将删除自定义预设「\(pendingDelete?.name ?? "")」，删除后无法撤销。内置预设不受影响。")
        }
    }

    /// 内置预设不可改名/删除的原因说明（避免用户以为按钮故障）
    private var builtInNote: some View {
        HStack(spacing: 4) {
            Image(systemName: "info.circle")
                .font(.system(size: 9))
            Text("内置预设为模板，不可重命名或删除；点「复制」生成副本后即可改名或删除。")
                .font(.system(size: 9))
            Spacer()
        }
        .foregroundColor(.secondary)
    }

    private var header: some View {
        PaneHeader(title: "命名预设", subtitle: "当前默认：\(env.settings.defaultNamingRule.name)") {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    TextField("搜索预设", text: Binding(get: { model.searchText },
                                                    set: { model.searchText = $0 }))
                        .textFieldStyle(PlainTextFieldStyle())
                        .font(.system(size: 11))
                        .frame(width: 130)
                }
                Button("新建预设") { workspace.openNamingEditorForPresets() }
                    .controlSize(.small)
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            Text("\(count)")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
            Spacer()
        }
    }

    private func presetRow(_ rule: NamingRule) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: model.isDefault(rule) ? "star.fill" : "textformat.abc")
                .font(.system(size: 12))
                .foregroundColor(model.isDefault(rule) ? .yellow : .secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if model.isEditingName && model.selectedPresetID == rule.id {
                        TextField("预设名称", text: Binding(get: { model.editingName },
                                                          set: { model.editingName = $0 }))
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 180)
                            .focused($nameFieldFocused)
                            .onAppear { nameFieldFocused = true }
                            .onSubmit { model.commitRename() }
                        Button("保存") { model.commitRename() }.controlSize(.mini)
                        Button("取消") { model.cancelRename() }.controlSize(.mini)
                    } else {
                        Text(rule.name)
                            .font(.system(size: 12, weight: .semibold))
                        if rule.isBuiltIn {
                            Text("内置")
                                .font(.system(size: 9))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.15)))
                                .foregroundColor(.secondary)
                        }
                        if model.isDefault(rule) {
                            Text("默认")
                                .font(.system(size: 9))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                                .foregroundColor(.accentColor)
                        }
                    }
                }

                Text(rule.previewText.isEmpty ? "（未配置）" : rule.previewText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(rule.summaryText)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 4) {
                Button(model.isDefault(rule) ? "已设为默认" : "设为默认") {
                    model.apply(rule)
                }
                .controlSize(.mini)
                .disabled(model.isDefault(rule))

                HStack(spacing: 6) {
                    Button("编辑") {
                        workspace.openNamingEditor(rule: model.ruleForEditing(rule))
                    }
                    .controlSize(.mini)
                    Button("复制") { model.duplicate(rule) }
                        .controlSize(.mini)
                }

                // 重命名 / 删除：行内真实按钮，去掉 popover + 三点触发器（原 9×9 命中区过小导致点不开）
                HStack(spacing: 6) {
                    Button("重命名") { model.beginRename(rule) }
                        .controlSize(.mini)
                        .disabled(rule.isBuiltIn)
                        .help(rule.isBuiltIn ? "内置预设不可重命名，点「复制」生成可编辑副本后再改名" : "重命名该预设")
                    Button("删除") { pendingDelete = rule }
                        .controlSize(.mini)
                        .disabled(rule.isBuiltIn)
                        .help(rule.isBuiltIn ? "内置预设不可删除，点「复制」生成可编辑副本后再删除" : "删除该预设（需二次确认）")
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(model.selectedPresetID == rule.id ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.12),
                              lineWidth: 1)
        )
        .contentShape(Rectangle())
        // 用 simultaneousGesture 选中行：onTapGesture 会抢走行内按钮/文本框的点击（重命名输入框因此拿不到焦点）
        .simultaneousGesture(TapGesture().onEnded { model.selectedPresetID = rule.id })
    }
}
