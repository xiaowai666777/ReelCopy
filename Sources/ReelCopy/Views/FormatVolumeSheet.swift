//
//  FormatVolumeSheet.swift
//  ReelCopy（拓卡）
//
//  存储卡格式化：风险提示 + 备份确认 + 手输「确认格式化」双重确认。
//

import SwiftUI

struct FormatVolumeSheet: View {
    @ObservedObject var workspace: WorkspaceViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    volumeInfo
                    riskList
                    optionSection
                    confirmSection
                }
                .padding(16)
            }
            Divider()
            footer
        }
        .frame(width: 560, height: 600)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundColor(.red)
            Text("格式化存储卡")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Text("此操作不可撤销")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.red)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.red.opacity(0.08))
    }

    private var volumeInfo: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(workspace.formatTargetVolume?.name ?? "未知存储卡")
                .font(.system(size: 12, weight: .semibold))
            Text(workspace.formatTargetVolume?.capacitySummary ?? "")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Text(workspace.formatTargetVolume?.mountURL.path ?? "")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var riskList: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(workspace.formatRisks) { risk in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: risk.isCritical ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(risk.isCritical ? .red : .orange)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(risk.title)
                            .font(.system(size: 11, weight: .medium))
                        Text(risk.detail)
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.red.opacity(0.07))
        )
    }

    private var optionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("文件系统")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            Picker("", selection: Binding(get: { workspace.formatFileSystem },
                                          set: { workspace.formatFileSystem = $0 })) {
                ForEach(TargetFileSystem.allCases) { fs in
                    Text(fs.displayName).tag(fs)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 360)

            HStack(spacing: 8) {
                Text("卷标")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("最长 11 个字符", text: Binding(get: { workspace.formatVolumeName },
                                                   set: { workspace.formatVolumeName = String($0.prefix(11)) }))
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.system(size: 11))
                    .frame(width: 180)
                Text("\(workspace.formatVolumeName.count)/11")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
        }
    }

    private var confirmSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()

            Toggle("我已确认卡内素材已全部拷贝并完成备份", isOn: Binding(
                get: { workspace.formatAcknowledgedBackup },
                set: { workspace.formatAcknowledgedBackup = $0 }
            ))
            .toggleStyle(CheckboxToggleStyle())
            .font(.system(size: 11))

            Text("请输入「\(FormatService.confirmationPhrase)」以继续，建议先完整走一次拷卡任务并通过 SHA-256 校验。")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField(FormatService.confirmationPhrase, text: Binding(get: { workspace.formatConfirmText },
                                                               set: { workspace.formatConfirmText = $0 }))
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .font(.system(size: 11, weight: .medium))
                .frame(width: 220)
                .disabled(workspace.isFormatting)

            if let error = workspace.formatErrorMessage {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundColor(.red)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if workspace.isFormatting {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .scaleEffect(0.6)
                Text("正在格式化，请勿拔出存储卡…")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("取消") { workspace.cancelFormat() }
                .disabled(workspace.isFormatting)
            Button("格式化") { workspace.performFormat() }
                .keyboardShortcut(.defaultAction)
                .disabled(!workspace.canConfirmFormat)
                .foregroundColor(.red)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
