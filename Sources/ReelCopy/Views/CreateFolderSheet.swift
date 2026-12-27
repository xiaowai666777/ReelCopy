//
//  CreateFolderSheet.swift
//  ReelCopy（拓卡）
//
//  在目标根目录下新建「大类」文件夹（如 婚礼摄影、汽车摄影）。
//

import SwiftUI

struct CreateFolderSheet: View {
    @ObservedObject var workspace: WorkspaceViewModel

    private var trimmed: String {
        workspace.newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var invalidReason: String? {
        if trimmed.isEmpty { return "请输入大类名称" }
        if trimmed.contains("/") || trimmed.contains(":") { return "名称不能包含 / 或 :" }
        if workspace.setup.existingCategories.contains(trimmed) { return "该大类已存在，将直接使用" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 13))
                    .foregroundColor(.accentColor)
                Text("新建大类")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: 9) {
                Text("将在目标根目录 \(workspace.setup.destinationBase.path) 下创建")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                TextField("例如 婚礼摄影、汽车摄影", text: Binding(get: { workspace.newFolderName },
                                                          set: { workspace.newFolderName = $0 }))
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.system(size: 11))
                    .onSubmit { submit() }

                if let invalidReason {
                    Text(invalidReason)
                        .font(.system(size: 9))
                        .foregroundColor(trimmed.isEmpty ? .secondary : .orange)
                }

                if !workspace.setup.existingCategories.isEmpty {
                    Text("已有大类：" + workspace.setup.existingCategories.prefix(6).joined(separator: "、"))
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

                Text("大类内部的场次文件夹才由命名规则生成；文件名保持相机原始名。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(16)

            Divider()

            HStack(spacing: 8) {
                Spacer()
                Button("取消") { workspace.isShowingCreateFolderSheet = false }
                Button("创建") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || trimmed.contains("/") || trimmed.contains(":"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 460)
    }

    private func submit() {
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains(":") else { return }
        workspace.confirmCreateFolder()
    }
}
