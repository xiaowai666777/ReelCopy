//
//  SettingsView.swift
//  ReelCopy（拓卡）
//
//  设置页：分类导航 + 分项设置，全部即时写回 AppSettings。
//

import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: SettingsViewModel
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.accentColor)
                Text("设置")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            Divider()

            HSplitView {
                categoryList
                    .frame(minWidth: 168, idealWidth: 176, maxWidth: 210)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        content
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack(spacing: 8) {
                if let message = model.errorMessage {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundColor(.red)
                        .lineLimit(2)
                } else if let message = model.infoMessage {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundColor(.green)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button("恢复默认设置") { model.restoreDefaults() }
                    .controlSize(.small)
                Button("完成") { env.isShowingSettings = false }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 660, minHeight: 540)
    }

    // MARK: - 分类

    private var categoryList: some View {
        VStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { category in
                Button {
                    model.selectedCategory = category
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: category.symbolName)
                            .font(.system(size: 11))
                            .frame(width: 16)
                        Text(category.title)
                            .font(.system(size: 11))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(model.selectedCategory == category
                                  ? Color.accentColor.opacity(0.16)
                                  : Color.clear)
                    )
                    .foregroundColor(model.selectedCategory == category ? .accentColor : .primary)
                }
                .buttonStyle(PlainButtonStyle())
            }
            Spacer(minLength: 0)
        }
        .padding(9)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch model.selectedCategory {
        case .scanning: scanningSection
        case .naming: namingSection
        case .copying: copyingSection
        case .finishing: finishingSection
        }
    }

    private var scanningSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupTitle("场次自动切分")
            VStack(alignment: .leading, spacing: 6) {
                Text("同一拍摄日内，相邻素材间隔超过该值时自动拆分为新场次")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { model.sessionGapSeconds },
                                          set: { model.sessionGapSeconds = $0 }),
                           in: model.sessionGapRange)
                        .frame(width: 240)
                    Text(model.sessionGapText)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .frame(width: 80, alignment: .leading)
                    Button("恢复 2 小时") {
                        model.sessionGapSeconds = 2 * 3600
                    }
                    .controlSize(.small)
                }
                Text("可在主界面的场次列表上用「重分类」按钮按新阈值重新划分当前存储卡。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }

            Divider()
            groupTitle("扫描选项")
            settingToggle("显示隐藏文件", isOn: Binding(get: { model.showHiddenFiles },
                                                 set: { model.showHiddenFiles = $0 }),
                          detail: "扫描时纳入以「.」开头的文件，默认关闭。")
            settingToggle("生成缩略图", isOn: Binding(get: { model.enableThumbnails },
                                                set: { model.enableThumbnails = $0 }),
                          detail: "网格视图加载缩略图，关闭后仅显示图标以加快大容量素材卡浏览。")
        }
    }

    private var namingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                groupTitle("默认场次文件夹命名规则")
                Text("仅用于场次文件夹命名")
                    .font(.system(size: 9))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                    .foregroundColor(.accentColor)
                Spacer()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(env.settings.defaultNamingRule.name)
                    .font(.system(size: 11, weight: .semibold))
                Text("目标根目录 / 大类 / \(model.namingRulePreview) / 格式 / 原始文件名")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(model.namingRuleSummary)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Text("命名规则不改写文件名，拷贝后仍为相机原始文件名。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }

            Divider()
            groupTitle("格式子文件夹")
            Picker("", selection: Binding(get: { model.formatSubfolderPolicy },
                                          set: { model.formatSubfolderPolicy = $0 })) {
                ForEach(FormatSubfolderPolicy.allCases) { policy in
                    Text(policy.displayName).tag(policy)
                }
            }
            .pickerStyle(RadioGroupPickerStyle())
            .labelsHidden()
            Text("「询问」：只有单一格式时弹窗让你决定是否创建格式子文件夹；「始终创建」：多格式混拍时自动按 JPG / RAW / MOV 分子目录；「从不创建」：所有素材平铺在同一目录。")
                .font(.system(size: 9))
                .foregroundColor(.secondary)

            Divider()
            groupTitle("默认目标目录")
            HStack(spacing: 8) {
                Text(model.defaultTargetRootPath)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 320, alignment: .leading)
                Button("选择…") { model.chooseDefaultTargetRoot() }
                    .controlSize(.small)
            }
            if !model.recentTargets.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最近使用的目录")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    ForEach(model.recentTargets.prefix(4), id: \.path) { url in
                        Text(url.path)
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Button("清空最近目录") { model.clearRecentTargets() }
                        .controlSize(.mini)
                }
            }
        }
    }

    private var copyingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupTitle("完整性校验")
            Picker("", selection: Binding(get: { model.verificationMode },
                                          set: { model.verificationMode = $0 })) {
                ForEach(VerificationMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(RadioGroupPickerStyle())
            .labelsHidden()
            Text(env.settings.verificationMode.detailText)
                .font(.system(size: 9))
                .foregroundColor(.secondary)

            Divider()
            groupTitle("重试与去重")
            HStack(spacing: 8) {
                Text("校验失败自动重拷次数上限")
                    .font(.system(size: 11))
                Stepper("\(model.maxRetryCount) 次",
                        value: Binding(get: { model.maxRetryCount },
                                       set: { model.maxRetryCount = $0 }),
                        in: 0...10)
                    .font(.system(size: 11))
            }
            settingToggle("启用哈希去重", isOn: Binding(get: { model.enableHashDedup },
                                                  set: { model.enableHashDedup = $0 }),
                          detail: "目标目录已存在同名且 SHA-256 完全一致的文件时跳过拷贝，避免重复占用空间。")

            Divider()
            groupTitle("性能")
            HStack(spacing: 8) {
                Text("分块大小")
                    .font(.system(size: 11))
                Picker("", selection: Binding(get: { model.chunkSizeBytes },
                                              set: { model.chunkSizeBytes = $0 })) {
                    Text("1 MB").tag(1 * 1024 * 1024)
                    Text("2 MB").tag(2 * 1024 * 1024)
                    Text("4 MB（推荐）").tag(4 * 1024 * 1024)
                    Text("8 MB").tag(8 * 1024 * 1024)
                    Text("16 MB").tag(16 * 1024 * 1024)
                }
                .labelsHidden()
                .frame(width: 140)
                Text("当前：\(model.chunkSizeText)")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            settingToggle("保留原始时间戳", isOn: Binding(get: { model.preserveTimestamps },
                                                   set: { model.preserveTimestamps = $0 }),
                          detail: "拷贝完成后同步源文件的创建与修改时间，便于后期按拍摄时间归档。")
        }
    }

    private var finishingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            groupTitle("收尾动作")
            settingToggle("任务完成后自动安全弹出存储卡", isOn: Binding(get: { model.autoEjectWhenDone },
                                                              set: { model.autoEjectWhenDone = $0 }),
                          detail: "所有任务成功后自动卸载该卡；失败或仍有未完成任务时不会弹出。")
            Text("也可以在底部操作栏对单张卡手动执行安全弹出。格式化入口位于左侧设备列表中每张卡的菜单。")
                .font(.system(size: 9))
                .foregroundColor(.secondary)

            Divider()
            groupTitle("日志")
            Text(model.logCountText)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            HStack(spacing: 8) {
                Text(model.logExportPath)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 320, alignment: .leading)
                Button("导出全部") { model.exportAllLogs() }
                    .controlSize(.small)
                Button("打开日志目录") { model.openLogDirectory() }
                    .controlSize(.small)
            }
            Button("清空全部日志") { model.clearLogs() }
                .controlSize(.small)
                .foregroundColor(.red)
        }
    }

    // MARK: - 组件

    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: isOn)
                .toggleStyle(CheckboxToggleStyle())
                .font(.system(size: 11))
            Text(detail)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
