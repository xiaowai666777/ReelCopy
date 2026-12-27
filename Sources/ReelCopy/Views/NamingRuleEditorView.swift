//
//  NamingRuleEditorView.swift
//  ReelCopy（拓卡）
//
//  命名规则编辑器：元素拖拽排序、启停、参数配置、实时预览、预设保存。
//

import SwiftUI
import UniformTypeIdentifiers

struct NamingRuleEditorView: View {
    @ObservedObject var editor: NamingEditorViewModel
    var onApply: () -> Void
    var onCancel: () -> Void

    @State private var draggingTokenID: UUID?

    @EnvironmentObject private var env: AppEnvironment
    @State private var isShowingPresetSave = false
    @State private var isShowingPresetMenu = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                tokenPane
                    .frame(minWidth: 400, idealWidth: 460, maxWidth: 620)
                previewPane
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 520)
        .sheet(isPresented: $isShowingPresetSave) {
            VStack(alignment: .leading, spacing: 12) {
                Text("保存为预设")
                    .font(.system(size: 13, weight: .semibold))
                TextField("预设名称", text: Binding(get: { editor.savePresetName },
                                                 set: { editor.savePresetName = $0 }))
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .frame(width: 260)
                HStack {
                    Spacer()
                    Button("取消") { isShowingPresetSave = false }
                    Button("保存") {
                        editor.savePreset(name: editor.savePresetName)
                        if editor.errorMessage == nil { isShowingPresetSave = false }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!editor.isUsable)
                }
            }
            .padding(18)
            .frame(width: 320)
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("命名规则编辑器")
                    .font(.system(size: 13, weight: .semibold))
                Text("拖拽调整元素顺序，右侧实时预览文件名")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 8)

            Button {
                isShowingPresetMenu.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.down.right")
                    Text("载入预设")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                .font(.system(size: 11))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isShowingPresetMenu, arrowEdge: .bottom) {
                presetMenuList
            }

            Button {
                isShowingPresetSave = true
            } label: {
                Label("保存为预设", systemImage: "square.and.arrow.down")
                    .font(.system(size: 11))
            }
            .controlSize(.small)
            .disabled(!editor.isUsable)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - 预设菜单（自绘，避免 sheet 内 NSMenu 首次点击被吞）

    private var presetMenuList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("载入预设")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(editor.presets) { preset in
                        Button {
                            editor.applyPreset(preset)
                            isShowingPresetMenu = false
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 10))
                                Text(preset.name)
                                    .font(.system(size: 11))
                                Spacer(minLength: 8)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(Color.clear)
                    }
                }
            }
            .frame(maxHeight: 260)

            Divider()

            Button {
                editor.reset()
                isShowingPresetMenu = false
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10))
                    Text("重置为默认规则")
                        .font(.system(size: 11))
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 220)
        .padding(.bottom, 6)
    }

    // MARK: - 元素编辑区

    private var tokenPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("规则名称")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("规则名称", text: Binding(get: { editor.ruleName },
                                                 set: { editor.ruleName = $0 }))
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.system(size: 11))
                    .frame(width: 150)
                Text("分隔符")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("_", text: Binding(get: { editor.separator },
                                             set: { editor.separator = $0 }))
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 44)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(editor.tokens) { token in
                        TokenEditorRow(row: token,
                                       onToggle: { editor.toggleToken(id: token.id) },
                                       onRemove: { editor.removeToken(id: token.id) },
                                       onCustomText: { editor.updateCustomText(id: token.id, text: $0) },
                                       onDateFormat: { editor.updateDateFormat(id: token.id, format: $0) },
                                       onSequence: { start, padding in
                                           editor.updateSequence(id: token.id, start: start, padding: padding)
                                       },
                                       onMoveUp: { editor.moveUp(id: token.id) },
                                       onMoveDown: { editor.moveDown(id: token.id) })
                        .padding(.horizontal, 8)
                        .opacity(draggingTokenID == token.id ? 0.45 : 1)
                        .onDrag {
                            draggingTokenID = token.id
                            return NSItemProvider(object: token.id.uuidString as NSString)
                        }
                        .onDrop(of: [.text],
                                delegate: TokenDropDelegate(targetID: token.id,
                                                           draggingID: $draggingTokenID,
                                                           onHover: { from, to in
                                                               guard let fromIndex = editor.tokens.firstIndex(where: { $0.id == from }),
                                                                     let toIndex = editor.tokens.firstIndex(where: { $0.id == to }),
                                                                     fromIndex != toIndex else { return }
                                                               editor.moveToken(from: fromIndex, to: toIndex)
                                                           }))
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(minHeight: 200)

            Divider()

            HStack(spacing: 8) {
                Menu {
                    ForEach(editor.availableKinds) { kind in
                        Button {
                            editor.addToken(kind: kind)
                        } label: {
                            Label(kind.displayName, systemImage: kind.symbolName)
                        }
                    }
                } label: {
                    Label("添加元素", systemImage: "plus.circle")
                        .font(.system(size: 11))
                }
                .menuStyle(BorderlessButtonMenuStyle())
                .frame(width: 100)
                .disabled(editor.availableKinds.isEmpty)

                Text(editor.tokenSummary)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    // MARK: - 预览区

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("落盘目录层级")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Text("仅用于场次文件夹命名")
                    .font(.system(size: 9))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                    .foregroundColor(.accentColor)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 3) {
                ForEach(editor.folderLevels) { level in
                    HStack(spacing: 5) {
                        Spacer(minLength: 0)
                            .frame(width: CGFloat(level.depth) * 14)
                        Image(systemName: level.symbolName)
                            .font(.system(size: 9))
                            .foregroundColor(level.isRuleGenerated ? .accentColor : .secondary)
                        Text(level.name)
                            .font(.system(size: 12, weight: level.isRuleGenerated ? .semibold : .regular,
                                          design: .monospaced))
                            .textSelection(.enabled)
                        if level.isRuleGenerated {
                            Text("命名规则生成")
                                .font(.system(size: 8))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                                .foregroundColor(.accentColor)
                        }
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                        .frame(width: CGFloat(editor.folderLevels.count) * 14)
                    Image(systemName: "photo")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Text("IMG_1001.JPG / MVI_2001.MOV")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text("相机原始文件名，不被改写")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )

            HStack(spacing: 6) {
                Text("场次文件夹名示例（连续序号）")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Stepper("\(editor.previewCount) 个",
                        value: Binding(get: { editor.previewCount },
                                       set: { editor.previewCount = max(1, min(10, $0)) }),
                        in: 1...10)
                    .font(.system(size: 10))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(editor.previewFolderNames.enumerated()), id: \.offset) { item in
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                            Text(item.element)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !editor.issues.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(editor.issues, id: \.self) { issue in
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundColor(.orange)
                            Text(issue)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
    }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 8) {
            if let message = editor.errorMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundColor(.red)
                    .lineLimit(2)
            } else if let message = editor.infoMessage {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundColor(.green)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("取消", action: onCancel)
            Button("设为默认并应用") {
                editor.applyAsDefault()
                if editor.errorMessage == nil { onApply() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!editor.isUsable)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - 元素行

struct TokenEditorRow: View {
    var row: NamingTokenRow
    var onToggle: () -> Void
    var onRemove: () -> Void
    var onCustomText: (String) -> Void
    var onDateFormat: (NamingDateFormat) -> Void
    var onSequence: (Int?, Int?) -> Void
    var onMoveUp: () -> Void = {}
    var onMoveDown: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .help("拖动调整顺序")

            Button(action: onToggle) {
                Image(systemName: row.isEnabled ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundColor(row.isEnabled ? .accentColor : .secondary)
            }
            .buttonStyle(PlainButtonStyle())

            Label(row.displayName, systemImage: row.symbolName)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(row.isEnabled ? .primary : .secondary)
                .frame(width: 100, alignment: .leading)

            if row.needsText {
                TextField("自定义文本", text: Binding(get: { row.customText },
                                                  set: { onCustomText($0) }))
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.system(size: 10))
                    .frame(width: 120)
            }

            if row.needsDateFormat {
                Picker("", selection: Binding(get: { row.dateFormat },
                                              set: { onDateFormat($0) })) {
                    ForEach(NamingDateFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
            }

            if row.needsSequence {
                HStack(spacing: 4) {
                    Text("起始")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    TextField("1", value: Binding(get: { row.sequenceStart },
                                                  set: { onSequence($0, nil) }),
                              formatter: NumberFormatter())
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .font(.system(size: 10))
                        .frame(width: 46)
                    Text("位数")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    TextField("3", value: Binding(get: { row.sequencePadding },
                                                  set: { onSequence(nil, $0) }),
                              formatter: NumberFormatter())
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .font(.system(size: 10))
                        .frame(width: 40)
                }
            }

            Spacer(minLength: 4)

            VStack(spacing: 1) {
                Button(action: onMoveUp) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 8, weight: .semibold))
                }
                .buttonStyle(PlainButtonStyle())
                .help("上移")
                Button(action: onMoveDown) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .buttonStyle(PlainButtonStyle())
                .help("下移")
            }
            .foregroundColor(.secondary)

            Button(action: onRemove) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(PlainButtonStyle())
            .help("移除该元素")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(0.07))
        )
        .padding(.vertical, 2)
        .opacity(row.isEnabled ? 1 : 0.55)
    }
}


// MARK: - 拖拽排序代理

private struct TokenDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    let onHover: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging = draggingID, dragging != targetID else { return }
        onHover(dragging, targetID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggingID != nil
    }
}
