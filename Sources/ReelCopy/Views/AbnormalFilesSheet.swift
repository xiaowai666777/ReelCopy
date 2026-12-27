//
//  AbnormalFilesSheet.swift
//  ReelCopy（拓卡）
//
//  校验失败且重拷仍未通过的异常文件汇总弹窗。
//

import SwiftUI

struct AbnormalFilesSheet: View {
    @ObservedObject var workspace: WorkspaceViewModel
    @EnvironmentObject private var env: AppEnvironment

    private var queue: TaskQueueViewModel { workspace.queue }

    private var files: [AbnormalFileRecord] { queue.abnormalFiles }

    private var taskName: String {
        queue.abnormalTaskSnapshot?.name ?? queue.abnormalTask?.name ?? "拷贝任务"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14))
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("发现异常文件")
                        .font(.system(size: 13, weight: .semibold))
                    Text(taskName)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text("\(files.count) 个")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.orange)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("以下文件多次重拷后仍校验不一致，可能是源卡读取异常或文件本身损坏。建议更换读卡器或重新拍摄确认，已拷贝成功的文件不受影响。")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if files.isEmpty {
                    Text("无异常文件明细")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 12)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(files) { file in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "doc.badge.exclamationmark")
                                        .font(.system(size: 10))
                                        .foregroundColor(.red)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.fileName)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(file.fileSizeText + " · 重试 \(file.attemptCount) 次")
                                            .font(.system(size: 9))
                                            .foregroundColor(.secondary)
                                        Text(file.errorMessage)
                                            .font(.system(size: 9))
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                        Text(file.filePath)
                                            .font(.system(size: 8, design: .monospaced))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 4)
                                    Button("定位") {
                                        NSWorkspace.shared.activateFileViewerSelecting(
                                            [URL(fileURLWithPath: file.filePath)]
                                        )
                                    }
                                    .controlSize(.mini)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.secondary.opacity(0.06))
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                }
            }
            .padding(16)

            Divider()

            HStack(spacing: 8) {
                Button("导出日志") {
                    if let task = queue.abnormalTaskSnapshot ?? queue.abnormalTask {
                        queue.exportLog(for: task.id)
                    } else {
                        queue.exportAllLogs()
                    }
                }
                .controlSize(.small)
                Spacer()
                Button("我知道了") {
                    queue.acknowledgeAbnormal()
                    queue.isShowingAbnormalSheet = false
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 560, height: 440)
    }
}
