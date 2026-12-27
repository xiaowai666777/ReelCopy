//
//  CopySetupSheet.swift
//  ReelCopy（拓卡）
//
//  拷贝设置面板：目标位置 / 命名规则 / 格式子文件夹 / 校验与收尾。
//  设计约束：全部自绘控件（chips、单选行、勾选行），不使用 NSMenu / Menu，
//  每个选项点击即时生效并写入持久化设置，任何禁用态都给出可读原因，不依赖悬停提示。
//

import SwiftUI

struct CopySetupSheet: View {
    @ObservedObject var workspace: WorkspaceViewModel
    @EnvironmentObject private var env: AppEnvironment

    private var setup: CopySetupViewModel { workspace.setup }

    /// 内置预设 + 用户自定义预设，按名称去重（同名只保留先出现的一项）
    private var uniquePresets: [NamingRule] {
        var seen = Set<String>()
        var result: [NamingRule] = []
        for preset in NamingRule.builtInPresets + env.settings.namingPresets {
            let key = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if seen.contains(key) { continue }
            seen.insert(key)
            result.append(preset)
        }
        return result
    }

    private var selectedKinds: [MediaKind] {
        workspace.sessions.selectedAssets.groupedByKind().keys.sorted { $0.rawValue < $1.rawValue }
    }

    private var decision: FormatSubfolderDecision {
        setup.formatDecision(for: selectedKinds)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    summaryCard
                    destinationCard
                    namingCard
                    formatCard
                    optionCard
                }
                .padding(14)
            }
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 580)
        .sheet(isPresented: $workspace.isShowingNamingEditor) {
            if let editor = workspace.namingEditor {
                NamingRuleEditorView(editor: editor,
                                     onApply: { workspace.applyEditedRule() },
                                     onCancel: { workspace.cancelNamingEditor() })
                    .environmentObject(env)
            }
        }
        .sheet(isPresented: $workspace.isShowingCreateFolderSheet) {
            CreateFolderSheet(workspace: workspace)
                .environmentObject(env)
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12))
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("拷贝设置")
                    .font(.system(size: 13, weight: .semibold))
                Text("每次拷贝前都会经过本面板确认；选项点击即生效并自动保存")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Text("已勾选 \(workspace.sessions.selectedCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: workspace.sessions.selectedBytes, countStyle: .file))")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 本次拷贝摘要

    /// 本次拷贝确认摘要：素材数 + 目标路径预览，每次打开面板都按当前选择实时计算
    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.accentColor)
                Text("本次拷贝确认")
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 0)
                Text("点「保存并开始拷贝」才执行，点「取消」不产生任何任务")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 6) {
                Text("素材数")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Text("\(workspace.sessions.selectedCount) 个")
                    .font(.system(size: 12, weight: .semibold))
                Text("· \(ByteCountFormatter.string(fromByteCount: workspace.sessions.selectedBytes, countStyle: .file))")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
                Text("目标根目录：\(setup.destinationURL == nil ? "未选择" : "已就绪")")
                    .font(.system(size: 9))
                    .foregroundColor(setup.destinationURL == nil ? .orange : .secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("目标路径预览（与真实落盘一致）")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Text(setup.absolutePathPreviewText(decision: decision, sampleKinds: selectedKinds))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.accentColor.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.accentColor.opacity(0.55), lineWidth: 1)
        )
    }

    // MARK: - 卡片容器

    private func card<Content: View>(title: String,
                                     subtitle: String?,
                                     focus: CopySetupFocus,
                                     @ViewBuilder content: () -> Content) -> some View {
        let highlighted = workspace.copySetupFocus == focus
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                if highlighted {
                    Text("待处理")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.20)))
                        .foregroundColor(.orange)
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.panelBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(highlighted ? Color.orange.opacity(0.75) : Theme.separator,
                        lineWidth: highlighted ? 1.2 : 0.8)
        )
    }

    // MARK: - 目标位置

    private var destinationCard: some View {
        card(title: "目标位置",
             subtitle: "根目录 / 大类 / 场次文件夹",
             focus: .destination) {
            VStack(alignment: .leading, spacing: 8) {
                Text("目标根目录")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)

                HStack(spacing: 8) {
                    Text(setup.destinationBase.path)
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button("选择…") { workspace.pickDestination() }
                        .controlSize(.small)
                }

                if !setup.recentTargetURLs.isEmpty {
                    Text("最近使用")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    chipRow {
                        ForEach(setup.recentTargetURLs, id: \.path) { url in
                            chip(title: url.lastPathComponent,
                                 selected: setup.destinationBase.standardizedFileURL.path == url.standardizedFileURL.path,
                                 enabled: true,
                                 helpText: url.path) {
                                setup.setDestinationBase(url)
                                setup.persistNow()
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text("大类（根目录下的子文件夹）")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                    Button("新建大类…") { workspace.beginCreateFolder() }
                        .controlSize(.mini)
                }

                chipRow {
                    chip(title: "不选（直接放根目录）",
                         selected: setup.trimmedCategory.isEmpty,
                         enabled: true,
                         helpText: "素材直接落在目标根目录下") {
                        setup.selectCategory("")
                    }
                    ForEach(setup.existingCategories, id: \.self) { name in
                        chip(title: name,
                             selected: setup.trimmedCategory == name,
                             enabled: true,
                             helpText: "选择大类「\(name)」") {
                            setup.selectCategory(name)
                        }
                    }
                }

                HStack(spacing: 5) {
                    Image(systemName: setup.isDestinationValid ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(setup.isDestinationValid ? .green : .red)
                    Text(setup.destinationDisplayPath)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("在访达中显示") { workspace.revealDestination() }
                        .controlSize(.mini)
                    Spacer(minLength: 0)
                }

                if let reason = setup.categoryInvalidReason {
                    reasonLine(reason)
                } else if !setup.isDestinationValid {
                    reasonLine("目标根目录不存在或不可写，请重新选择")
                }
            }
        }
    }

    // MARK: - 命名规则

    private var namingCard: some View {
        card(title: "场次文件夹命名",
             subtitle: "只影响场次文件夹名，文件名保持相机原始名",
             focus: .naming) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(setup.namingRule.name)
                            .font(.system(size: 11, weight: .semibold))
                        Text(setup.namingRule.summaryText)
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button("编辑规则…") { workspace.openNamingEditor(rule: setup.namingRule) }
                        .controlSize(.small)
                }

                Text("预设（点击即切换）")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                chipRow {
                    ForEach(uniquePresets) { preset in
                        chip(title: preset.name,
                             selected: setup.namingRule.id == preset.id,
                             enabled: true,
                             helpText: preset.summaryText) {
                            setup.namingRule = preset
                            setup.persistNow()
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("项目名称")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    TextField("填写项目名，如「2025 春季婚礼」",
                              text: Binding(get: { setup.projectName },
                                            set: { setup.projectName = $0 }))
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .font(.system(size: 11))
                        .frame(width: 200)
                    Spacer(minLength: 0)
                }

                projectNameStatusView

                NamingDateField(modelText: setup.namingDateDisplay,
                                hint: setup.namingDateHint,
                                onCommit: { setup.namingDateText = $0 },
                                onToday: { setup.resetNamingDateToToday() })

                folderLevelsView

                ForEach(setup.namingIssues, id: \.self) { issue in
                    reasonLine(issue)
                }
            }
        }
    }

    /// 项目名称输入框的即时反馈：让「填了但没作用」变成可见原因 + 可执行操作
    @ViewBuilder
    private var projectNameStatusView: some View {
        switch setup.projectNameStatus {
        case .ruleMissingElement:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundColor(.orange)
                Text("当前规则「\(setup.namingRule.name)」没有使用「项目名」元素，填写的项目名不会出现在文件夹名里。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("加入场次文件夹命名") { setup.addProjectNameToRule() }
                    .controlSize(.mini)
                Spacer(minLength: 0)
            }
        case .emptyValue:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Text("规则已使用「项目名」，但这里为空：该段不会生成，也不会留下多余分隔符。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        case .active:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 9))
                    .foregroundColor(.green)
                Text("已生效：场次文件夹名将包含「\(setup.trimmedProjectName)」。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    private var folderLevelsView: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("落盘目录层级")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
            ForEach(setup.folderLevels(sampleKinds: selectedKinds,
                                       createFormatSubfolders: decision.create)) { level in
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                        .frame(width: CGFloat(level.depth) * 14)
                    Image(systemName: level.symbolName)
                        .font(.system(size: 9))
                        .foregroundColor(level.isRuleGenerated ? .accentColor : .secondary)
                    Text(level.name)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                    if level.isRuleGenerated {
                        Text("命名规则生成")
                            .font(.system(size: 8))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                            .foregroundColor(.accentColor)
                    }
                    Text(level.note)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
    }

    // MARK: - 格式子文件夹

    private var formatCard: some View {
        card(title: "格式子文件夹",
             subtitle: "决定场次文件夹内是否再按 JPG / RAW / MOV 分层",
             focus: .format) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(FormatSubfolderPolicy.allCases) { policy in
                        formatPolicyRow(policy)
                    }
                }

                if setup.formatPolicy == .ask {
                    formatToggleRow
                }

                if decision.isForced {
                    reasonLine("已勾选 \(decision.formatNames.count) 种格式（\(decision.formatNames.joined(separator: " / "))），实际按格式分建；所选策略在改为只勾一种格式后生效。")
                } else {
                    Text(decision.note)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                livePreviewRow
            }
        }
    }

    /// 单条策略选项：整行可点击，点击立即高亮
    private func formatPolicyRow(_ policy: FormatSubfolderPolicy) -> some View {
        let isActive = setup.formatPolicy == policy
        return Button {
            setup.formatPolicy = policy
            setup.persistNow()
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: isActive ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 11))
                    .foregroundColor(isActive ? .accentColor : .secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.shortTitle(for: policy))
                        .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                        .foregroundColor(isActive ? .primary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.hintText(for: policy))
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isActive {
                    Text("已选")
                        .font(.system(size: 8))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.12) : Theme.panelBackground)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    /// 「在场次文件夹内按格式再分子文件夹」：始终可点击，非询问策略下点击会切回询问策略并开启
    private var formatToggleRow: some View {
        let editable = setup.formatPolicy == .ask
        let isOn = decision.isForced ? true : setup.singleFormatSubfolder
        return Button {
            if editable {
                setup.singleFormatSubfolder.toggle()
            } else {
                setup.formatPolicy = .ask
                setup.singleFormatSubfolder = true
                setup.persistNow()
            }
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 11))
                    .foregroundColor(isOn ? .accentColor : .secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text("在场次文件夹内按格式再分子文件夹")
                        .font(.system(size: 11))
                    Text(editable
                         ? "可随时开关；勾选后场次文件夹内多出一层 JPG / RAW / MOV"
                         : "当前策略为「\(setup.formatPolicy.displayName)」；点击此行将切回「\(FormatSubfolderPolicy.ask.displayName)」并开启本项")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.panelBackground)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    /// 实时路径预览：每次点击策略或勾选都会立即更新
    private var livePreviewRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 9))
                .foregroundColor(.accentColor)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("将生成（完整路径）")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Text(setup.absolutePathPreviewText(decision: decision, sampleKinds: selectedKinds))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if decision.create && !decision.formatNames.isEmpty {
                HStack(spacing: 4) {
                    ForEach(decision.formatNames, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 9))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.14)))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
    }

    private static func shortTitle(for policy: FormatSubfolderPolicy) -> String {
        switch policy {
        case .ask: return "只选一种格式时询问我"
        case .always: return "始终创建格式子文件夹"
        case .never: return "从不创建格式子文件夹"
        }
    }

    private static func hintText(for policy: FormatSubfolderPolicy) -> String {
        switch policy {
        case .ask:
            return "默认沿用上次回答，可在下方随时改"
        case .always:
            return "每个场次下都按格式建 JPG / RAW / MOV 子文件夹"
        case .never:
            return "所有素材直接放在场次文件夹内，不按格式分层"
        }
    }

    // MARK: - 校验与收尾

    private var optionCard: some View {
        card(title: "校验与收尾",
             subtitle: "影响拷贝完成后的动作",
             focus: CopySetupFocus.none) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("完整性校验")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Picker("", selection: Binding(get: { setup.verificationMode },
                                                  set: {
                                                      setup.verificationMode = $0
                                                      setup.persistNow()
                                                  })) {
                        ForEach(VerificationMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    Text(setup.verificationMode.detailText)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                // 去重与断点续拷：每次拷贝前都要确认的模式开关
                Button {
                    setup.enableHashDedup.toggle()
                } label: {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: setup.enableHashDedup ? "checkmark.square.fill" : "square")
                            .font(.system(size: 11))
                            .foregroundColor(setup.enableHashDedup ? .accentColor : .secondary)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("启用哈希去重")
                                .font(.system(size: 11))
                            Text(setup.enableHashDedup
                                 ? "文件名 + SHA-256 双判，目标已有的相同素材自动跳过"
                                 : "关闭后不做去重，目标目录中已有的相同素材也会重复拷入")
                                .font(.system(size: 9))
                                .foregroundColor(setup.enableHashDedup ? .secondary : .orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Theme.panelBackground)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())

                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: setup.resumeEnabled ? "checkmark.square.fill" : "square")
                        .font(.system(size: 11))
                        .foregroundColor(setup.resumeEnabled ? .accentColor : .secondary)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("断点续拷")
                            .font(.system(size: 11))
                        Text("按 journal 记录同一场次进度，中断后重跑从断点继续，已完成的文件不重复写入")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Text("常开")
                        .font(.system(size: 8))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                        .foregroundColor(.accentColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Text("失败重拷次数")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Stepper("\(setup.maxRetryCount) 次",
                            value: Binding(get: { setup.maxRetryCount },
                                           set: {
                                               setup.maxRetryCount = max(0, min(10, $0))
                                               setup.persistNow()
                                           }),
                            in: 0...10)
                        .font(.system(size: 11))
                    Spacer(minLength: 0)
                }

                let ejectSupported = env.selectedVolume?.isEjectSupported ?? false
                Button {
                    guard ejectSupported else { return }
                    setup.autoEject.toggle()
                    setup.persistNow()
                } label: {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: setup.autoEject && ejectSupported ? "checkmark.square.fill" : "square")
                            .font(.system(size: 11))
                            .foregroundColor(setup.autoEject && ejectSupported ? .accentColor : .secondary)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("任务完成后安全弹出存储卡")
                                .font(.system(size: 11))
                            if !ejectSupported {
                                Text(env.selectedVolume == nil ? "请先选择一张存储卡" : "当前存储卡不支持安全弹出")
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())

                if let error = setup.errorMessage {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let info = setup.infoMessage {
                    Text(info)
                        .font(.system(size: 10))
                        .foregroundColor(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 8) {
            if !setup.missingItems.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                    Text(setup.missingItems.joined(separator: "；"))
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button("取消") { workspace.cancelCopySetup() }
            Button("保存并开始拷贝（\(workspace.sessions.selectedCount) 个文件）") {
                workspace.startCopyFromSetup()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!setup.isDestinationValid || !setup.namingRule.isUsable || workspace.sessions.selectedAssets.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 小部件

    private func chipRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                content()
            }
            .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(title: String,
                      selected: Bool,
                      enabled: Bool,
                      helpText: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: {
            guard enabled else { return }
            action()
        }) {
            Text(title)
                .font(.system(size: 10, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .frame(minHeight: 20)
                .background(
                    Capsule().fill(selected ? Color.accentColor.opacity(0.18) : Theme.panelBackground)
                )
                .overlay(
                    Capsule().stroke(selected ? Color.accentColor.opacity(0.65) : Theme.separator,
                                     lineWidth: selected ? 1 : 0.8)
                )
                .foregroundColor(selected ? .accentColor : .primary)
                .contentShape(Capsule())
        }
        .buttonStyle(PlainButtonStyle())
        .help(helpText)
    }

    private func reasonLine(_ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9))
                .foregroundColor(.orange)
            Text(text)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}
