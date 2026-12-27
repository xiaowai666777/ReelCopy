//
//  FormatAskSheet.swift
//  ReelCopy（拓卡）
//
//  单格式时的「是否按格式创建子文件夹」询问弹窗。
//

import SwiftUI

struct FormatAskSheet: View {
    @ObservedObject var workspace: WorkspaceViewModel

    private var decision: FormatSubfolderDecision? { workspace.formatDecision }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.system(size: 14))
                    .foregroundColor(.accentColor)
                Text("格式子文件夹")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                if let decision {
                    Text(decision.note)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !decision.formatNames.isEmpty {
                        HStack(spacing: 6) {
                            Text("本次格式：")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                            ForEach(decision.formatNames, id: \.self) { name in
                                Text(name)
                                    .font(.system(size: 10))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                            }
                        }
                    }

                    Toggle("为该格式单独创建子文件夹（例如 \(decision.formatNames.first ?? "JPG")/）",
                           isOn: Binding(get: { workspace.setup.singleFormatSubfolder },
                                         set: { workspace.setup.singleFormatSubfolder = $0 }))
                        .toggleStyle(CheckboxToggleStyle())
                        .font(.system(size: 11))
                        .disabled(decision.isForced)
                } else {
                    Text("尚未确定格式策略")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Text("可在「设置 → 命名与目录」中修改默认策略，避免每次都询问。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(16)

            Divider()

            HStack(spacing: 8) {
                Spacer()
                Button("取消") { workspace.cancelFormatDecision() }
                Button("继续拷贝") { workspace.confirmFormatDecision() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 460)
    }
}
