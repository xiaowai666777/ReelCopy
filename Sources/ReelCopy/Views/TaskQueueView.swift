//
//  TaskQueueView.swift
//  ReelCopy（拓卡）
//
//  任务队列：多任务并行（同卡串行）、暂停/继续/取消、进度、完成后安全弹出。
//

import SwiftUI

struct TaskQueueView: View {
    @ObservedObject var workspace: WorkspaceViewModel
    @ObservedObject var model: TaskQueueViewModel
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.rows.isEmpty {
                EmptyStateView(symbolName: "tray",
                               title: "队列为空",
                               message: "在「设备」勾选素材后点击底部「开始拷贝」，任务会加入队列并可随时暂停。",
                               actionTitle: nil,
                               action: nil)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .finishedHeader:
                                finishedSectionHeader
                            case .row(_, let row):
                                TaskRowView(row: row,
                                            onPause: { model.pause(taskID: row.id) },
                                            onResume: { model.resume(taskID: row.id) },
                                            onCancel: { model.cancel(taskID: row.id) },
                                            onRemove: { model.remove(taskID: row.id) },
                                            onReveal: { workspace.revealTaskDestination(row) },
                                            onExportLog: { model.exportLog(for: row.id) })
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 统一列表条目。
    ///
    /// 关键修复：条目身份必须带上「所在分组」。
    /// 之前用三个平级 `ForEach`（进行中 / 等待中 / 已完成）渲染同一个 `row.id`，
    /// LazyVStack 会把三者摊平到同一容器，同一个 id 会在容器内重复出现，
    /// SwiftUI 便把它当成「同一个老视图」直接复用、不再重建行内容。
    /// 结果是任务已经完成、模型数据也已更新，任务卡却永久停在首次渲染的那一帧
    /// （表现为「准备中 / 拷贝中 0/0 — 剩余 —」永不前进）。
    private enum QueueEntry: Identifiable {
        case row(bucket: String, row: TaskRowModel)
        case finishedHeader

        var id: String {
            switch self {
            case .row(let bucket, let row):
                return "\(bucket)-\(row.id.uuidString)"
            case .finishedHeader:
                return "finished-header"
            }
        }
    }

    private var entries: [QueueEntry] {
        var result: [QueueEntry] = []
        result.append(contentsOf: model.activeRows.map { QueueEntry.row(bucket: "active", row: $0) })
        result.append(contentsOf: model.pendingRows.map { QueueEntry.row(bucket: "pending", row: $0) })
        let finished = model.finishedRows
        if finished.isEmpty == false {
            result.append(.finishedHeader)
            result.append(contentsOf: finished.map { QueueEntry.row(bucket: "finished", row: $0) })
        }
        return result
    }

    private var finishedSectionHeader: some View {
        HStack {
            Text("已完成")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            Spacer()
            Button("清空已完成") { model.clearFinished() }
                .buttonStyle(LinkButtonStyle())
                .controlSize(.mini)
        }
        .padding(.top, 6)
    }

    private var header: some View {
        PaneHeader(title: "任务队列",
                   subtitle: "\(model.overallText) · 并发上限 \(model.maxConcurrentTasks)（同卡串行）") {
            HStack(spacing: 6) {
                Button(model.isQueuePaused ? "继续全部" : "暂停全部") {
                    if model.isQueuePaused { model.resumeQueue() } else { model.pauseQueue() }
                }
                .controlSize(.small)
                .disabled(model.activeRows.isEmpty)

                Button("全部取消") { model.cancelAll() }
                    .controlSize(.small)
                    .foregroundColor(.red)
                    .disabled(model.activeRows.isEmpty)
            }
        }
    }
}

// MARK: - 任务行

func traceRenderLog(_ line: String) {
    guard let path = ProcessInfo.processInfo.environment["REELCOPY_RENDER_LOG"], !path.isEmpty else { return }
    let url = URL(fileURLWithPath: path)
    let data = ("[\(stampText())] " + line + "\n").data(using: .utf8)
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile(); handle.write(data ?? Data()); try? handle.close()
    } else {
        try? data?.write(to: url)
    }
}

func stampText() -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: Date())
}

struct TaskRowView: View {
    var row: TaskRowModel
    var onPause: () -> Void
    var onResume: () -> Void
    var onCancel: () -> Void
    var onRemove: () -> Void
    var onReveal: () -> Void
    var onExportLog: () -> Void

    var body: some View {
        let _ = traceRenderLog("TaskRowView render id=\(row.id.uuidString.prefix(4)) status=\(row.statusText) canPause=\(row.canPause) progress=\(row.progressText) phase=\(row.phaseText ?? "nil")")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: statusSymbol)
                    .font(.system(size: 12))
                    .foregroundColor(statusColor)
                Text(row.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(row.statusText)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(statusColor.opacity(0.14))
                    )
                    .foregroundColor(statusColor)
                Spacer(minLength: 6)

                if row.canPause {
                    Button("暂停", action: onPause).controlSize(.mini)
                }
                if row.canResume {
                    Button("继续", action: onResume).controlSize(.mini)
                }
                if row.status == .failed || row.status == .cancelled {
                    Button("重新核对并继续", action: onResume).controlSize(.mini)
                }
                if row.canCancel {
                    Button("取消", action: onCancel).controlSize(.mini).foregroundColor(.red)
                }
                if !row.isActive {
                    Menu {
                        Button("在访达中显示", action: onReveal)
                        Button("导出日志", action: onExportLog)
                        Divider()
                        Button("从队列移除", action: onRemove)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(BorderlessButtonMenuStyle())
                    .frame(width: 22)
                }
            }

            ProgressView(value: max(0, min(1, row.progressFraction)))
                .progressViewStyle(.linear)

            HStack(spacing: 8) {
                Text(row.progressText)
                    .font(.system(size: 10, design: .monospaced))
                if !row.speedText.isEmpty {
                    Text(row.speedText)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                if !row.remainingText.isEmpty {
                    Text("剩余 \(row.remainingText)")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                Text(row.revealPath)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // 展示的必须是文件真正落盘的目录（根 / 大类 / 场次），而不是只有目标根目录
                    .help("真实落盘目录：\(row.revealPath)")
            }

            // 任务结束后直接把「文件在哪」写在卡片上，并给出一步到位的定位入口，
            // 否则用户只看到「已完成」却要在目标根目录下逐层翻找不到文件。
            if row.status.isFinished {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Text(row.status == .completed ? "已保存到" : "落盘目录")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Text(row.revealPath)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(row.revealPath)
                    Spacer(minLength: 4)
                    Button(action: onReveal) {
                        Label("在访达中显示", systemImage: "arrow.up.forward.app")
                            .font(.system(size: 10))
                    }
                    .controlSize(.mini)
                    .help("在访达中打开并选中真实输出文件夹")
                }
            }

            if row.isActive, let phase = row.phaseText, !phase.isEmpty {
                HStack(spacing: 4) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                    Text(phase)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.accentColor)
                        .lineLimit(1)
                }
            }

            if row.isActive && !row.currentFileName.isEmpty {
                Text(row.currentFileName)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 10) {
                Text("\(row.volumeName)")
                if row.failedItems > 0 {
                    Text("失败 \(row.failedItems)")
                        .foregroundColor(.red)
                }
                if row.skippedItems > 0 {
                    Text("跳过 \(row.skippedItems)")
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
                if let finished = row.finishedAt {
                    Text(DateFormatter.reelCopyShort.string(from: finished))
                        .foregroundColor(.secondary)
                }
            }
            .font(.system(size: 9))
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.12), lineWidth: 1)
        )
    }

    private var statusSymbol: String {
        switch row.status {
        case .pending: return "clock"
        case .preparing: return "hourglass"
        case .running: return "arrow.triangle.2.circlepath"
        case .paused: return "pause.circle"
        case .cancelling: return "xmark.circle"
        case .cancelled: return "slash.circle"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch row.status {
        case .completed: return .green
        case .failed: return .red
        case .paused, .cancelling, .cancelled: return .orange
        case .running, .preparing: return .accentColor
        case .pending: return .secondary
        }
    }
}
