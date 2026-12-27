//
//  BottomBarView.swift
//  ReelCopy（拓卡）
//
//  底部操作栏：目标目录、总进度、拷贝按钮、设置入口。核心操作不超过两步。
//

import SwiftUI

struct BottomBarView: View {
    @ObservedObject var workspace: WorkspaceViewModel
    @ObservedObject var sessions: SessionViewModel
    @ObservedObject var setup: CopySetupViewModel
    @ObservedObject var queue: TaskQueueViewModel
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        VStack(spacing: 0) {
            if let info = workspace.infoMessage {
                BannerView(message: info, level: .info) {
                    workspace.infoMessage = nil
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            if let message = workspace.errorMessage {
                BannerView(message: message, level: .warning) {
                    workspace.errorMessage = nil
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            HStack(spacing: 12) {
                destinationBlock
                Divider().frame(height: 26)
                progressBlock
                Spacer(minLength: 8)
                actions
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(Theme.panelBackground)
    }

    private var canCopy: Bool { workspace.canStartCopy }

    // MARK: - 目标目录

    private var destinationBlock: some View {
        Button {
            workspace.openCopySetup(focus: setup.isDestinationValid ? .none : .destination)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.accentColor)
                    Text("拷贝到")
                        .font(.system(size: 10))
                        .foregroundColor(Theme.secondaryText)
                    Text("拷贝设置…")
                        .font(.system(size: 10))
                        .foregroundColor(.accentColor)
                }
                Text(setup.landingPreviewPath)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(setup.isDestinationValid ? .primary : .orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // 悬停可看到完整落盘路径（根 / 大类 / 每个场次文件夹）
                    .help(setup.landingPreviewHelp)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
            .frame(minWidth: 240, maxWidth: 380, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        // 目标路径优先级高于右侧提示文案：窗口变窄时先压缩提示，不截断路径
        .layoutPriority(1)
    }

    private var hasSelection: Bool { sessions.selectedCount > 0 }

    // MARK: - 进度

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(sessions.selectionSummaryText)
                    .font(.system(size: 11))
                    .foregroundColor(hasSelection ? Theme.secondaryText : Theme.tertiaryText)
                    .lineLimit(1)
                if queue.totalCount > 0 {
                    Text("· 队列 \(queue.totalCount) 个任务")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.secondaryText)
                }
            }
            if queue.isBusy {
                HStack(spacing: 6) {
                    ProgressView(value: max(0, min(1, queue.overallFraction)))
                        .progressViewStyle(.linear)
                        .frame(width: 150)
                    Text(queue.overallText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Theme.secondaryText)
                }
            } else {
                ProgressView(value: 0)
                    .progressViewStyle(.linear)
                    .frame(width: 150)
                    .opacity(0.35)
            }
        }
        .frame(minWidth: 170, alignment: .leading)
    }

    // MARK: - 动作

    private var actions: some View {
        HStack(spacing: 8) {
            if let reason = workspace.copyBlockReason {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                    Text(reason)
                        .font(.system(size: 9))
                        .foregroundColor(Theme.secondaryText)
                        .lineLimit(1)
                }
            }

            Button {
                workspace.openCopySetup(focus: setup.isDestinationValid ? .none : .destination)
            } label: {
                Label("拷贝设置", systemImage: "slider.horizontal.3")
                    .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            // 主按钮始终可点击：命中前置条件不满足时会把原因显示在面板里的高亮项/Banner 中
            Button {
                workspace.startCopy()
            } label: {
                Label(workspace.copyButtonTitle, systemImage: "square.and.arrow.down.on.square")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("r", modifiers: [.command])
            .controlSize(.large)
            .opacity(canCopy ? 1 : 0.55)
            .help("每次都先打开拷贝设置面板确认（预填上次规则），点「保存并开始拷贝」才执行")

            Button {
                env.isShowingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
            }
            .buttonStyle(BorderlessButtonStyle())
            .help("应用设置（⌘,）")
        }
    }
}
