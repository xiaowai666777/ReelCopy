//
//  DeleteSessionSheet.swift
//  ReelCopy（拓卡）
//
//  删除场次（不可逆）：Danger 风格确认弹窗 + 手输「删除」校验 + 执行进度 + 结果摘要。
//

import AppKit
import SwiftUI

struct DeleteSessionSheet: View {
    @ObservedObject var workspace: WorkspaceViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    sessionInfo
                    warningBox
                    if let preflight = workspace.deletePreflight, !preflight.blockers.isEmpty {
                        blockerList(preflight.blockers)
                    }
                    if let preflight = workspace.deletePreflight, !preflight.pathIssues.isEmpty {
                        pathIssueList(preflight.pathIssues)
                    }
                    if let preflight = workspace.deletePreflight, !preflight.skippable.isEmpty, !workspace.isDeletingSession {
                        skipList(preflight.skippable)
                    }
                    if let outcome = workspace.deleteOutcome {
                        resultSection(outcome)
                    } else {
                        confirmSection
                    }
                }
                .padding(16)
            }
            Divider()
            footer
        }
        .frame(width: 560, height: 620)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundColor(.red)
            Text("永久删除场次")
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

    // MARK: - 场次信息

    private var sessionInfo: some View {
        let preflight = workspace.deletePreflight
        return VStack(alignment: .leading, spacing: 8) {
            Text(preflight?.sessionName ?? "未知场次")
                .font(.system(size: 13, weight: .semibold))

            VStack(alignment: .leading, spacing: 4) {
                infoRow("素材数量", value: "\(preflight?.assetCount ?? 0) 个"
                        + "（其中已勾选 \(preflight?.selectedCount ?? 0) 个）")
                infoRow("总大小", value: preflight?.totalBytesText ?? "—")
                infoRow("所在卷标", value: preflight?.volumeName ?? "未知存储卡")
                infoRow("挂载位置", value: preflight?.volumeMountPath ?? "—")
                if let capacity = preflight?.volumeCapacityText, !capacity.isEmpty {
                    infoRow("卷容量", value: capacity)
                }
            }
        }
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 风险提示

    private var warningBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "xmark.octagon.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.red)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text("将从存储卡永久删除，无法恢复，不进废纸篓")
                        .font(.system(size: 11, weight: .semibold))
                    Text("该场次内全部 \(workspace.deletePreflight?.assetCount ?? 0) 个素材（不论是否勾选）"
                         + "都会从「\(workspace.deletePreflight?.volumeName ?? "")」上直接抹除，"
                         + "删除后无法通过任何方式找回。请确认这些素材已拷贝到电脑并完成备份。")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - 拦截说明

    private func blockerList(_ blockers: [SessionDeleteBlocker]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("已阻止删除")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.red)
            ForEach(blockers) { blocker in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.red)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(blocker.title)
                            .font(.system(size: 11, weight: .medium))
                        Text(blocker.detail)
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
                .fill(Color.red.opacity(0.05))
        )
    }

    private func pathIssueList(_ issues: [SessionDeletePathIssue]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("已拒绝以下 \(issues.count) 个路径")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.red)
            ForEach(issues) { issue in
                Text("· \(issue.reason)：\(issue.path)")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.red.opacity(0.05))
        )
    }

    private func skipList(_ items: [SessionDeletePathIssue]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("执行时跳过（\(items.count) 项）")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            ForEach(items.prefix(5)) { item in
                Text("· \(item.reason)：\(item.path)")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if items.count > 5 {
                Text("· 另有 \(items.count - 5) 项，详见审计日志")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 确认区

    private var confirmSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()

            Text("请输入「\(SessionDeletionService.confirmationPhrase)」以确认删除，输入完全一致后下方按钮才可点击。")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField(SessionDeletionService.confirmationPhrase,
                      text: Binding(get: { workspace.deleteConfirmText },
                                    set: { workspace.deleteConfirmText = $0 }))
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .font(.system(size: 11, weight: .medium))
                .frame(width: 220)
                .disabled(workspace.isDeletingSession || workspace.isDeleteBlocked)

            if workspace.isDeleteBlocked {
                Text("安全预检未通过，删除入口已禁用。")
                    .font(.system(size: 10))
                    .foregroundColor(.red)
            }

            if let error = workspace.deleteErrorMessage {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 结果区

    private func resultSection(_ outcome: SessionDeleteOutcome) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()

            HStack(spacing: 6) {
                Image(systemName: outcome.failureCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(outcome.failureCount > 0 ? .orange : .green)
                Text(outcome.cancelled ? "已取消（以下为已执行结果）" : "删除已完成")
                    .font(.system(size: 11, weight: .semibold))
            }

            Text(outcome.summaryText + " · 耗时 " + outcome.durationText)
                .font(.system(size: 11))
                .textSelection(.enabled)

            if !outcome.failures.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("删除失败（\(outcome.failureCount) 个）")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.red)
                    ForEach(outcome.failures) { failure in
                        Text("· \(failure.fileName) — \(failure.errorMessage ?? "未知原因")")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(failure.path)
                    }
                }
            }

            if let auditURL = outcome.auditFileURL {
                HStack(spacing: 8) {
                    Text("审计日志：\(auditURL.path)")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(auditURL.path)
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([auditURL])
                    }
                    .font(.system(size: 9))
                }
            } else {
                Text("审计日志写入失败，详细结果见任务日志。")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 8) {
            if workspace.isDeletingSession {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .scaleEffect(0.6)
                Text("正在从存储卡删除 \(workspace.deleteProgressText)…")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            Spacer()
            if workspace.isDeletingSession {
                Button("停止删除") { workspace.stopDeleteSession() }
            } else if workspace.deleteOutcome != nil {
                Button("关闭") { workspace.cancelDeleteSheet() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("取消") { workspace.cancelDeleteSheet() }
                    .keyboardShortcut(.cancelAction)
                Button("永久删除") { workspace.performDeleteSession() }
                    .disabled(!workspace.canConfirmDelete)
                    .foregroundColor(.red)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
