//
//  HistoryView.swift
//  ReelCopy（拓卡）
//
//  历史记录：历次拷贝任务结果、日志预览、异常文件、日志导出。
//

import SwiftUI

struct HistoryView: View {
    @ObservedObject var model: HistoryViewModel
    @ObservedObject var queue: TaskQueueViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.entries.isEmpty {
                EmptyStateView(symbolName: "clock.arrow.circlepath",
                               title: "暂无历史记录",
                               message: "完成一次拷贝后，任务的耗时、校验结果与异常文件都会归档在这里，可随时导出日志。",
                               actionTitle: nil,
                               action: nil)
            } else {
                HSplitView {
                    entryList
                        .frame(minWidth: 300, idealWidth: 340, maxWidth: 460)
                    detailPane
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        PaneHeader(title: "历史记录", subtitle: model.summaryText) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    TextField("搜索任务或卡名", text: Binding(get: { model.searchText },
                                                          set: { model.searchText = $0 }))
                        .textFieldStyle(PlainTextFieldStyle())
                        .font(.system(size: 11))
                        .frame(width: 130)
                }
                Toggle("仅看失败", isOn: Binding(get: { model.showsOnlyFailed },
                                                set: { model.showsOnlyFailed = $0 }))
                    .toggleStyle(CheckboxToggleStyle())
                    .font(.system(size: 11))

                Button("导出全部") { model.exportAll() }
                    .controlSize(.small)
            }
        }
    }

    private var entryList: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(model.filteredEntries) { entry in
                    HistoryRowView(entry: entry,
                                   isSelected: model.selectedEntryID == entry.id) {
                        model.select(entry.id)
                    }
                }
            }
            .padding(10)
        }
    }

    private var logText: String {
        guard let log = model.previewLog else { return "（无日志内容）" }
        let text = log.exportText()
        return text.isEmpty ? "（无日志内容）" : text
    }

    @ViewBuilder
    private var detailPane: some View {
        if let entry = model.selectedEntry {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.taskName)
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 10) {
                        Label(entry.volumeName, systemImage: "sdcard")
                        Label(entry.statusText, systemImage: entry.isSuccess ? "checkmark.circle" : "exclamationmark.triangle")
                        Label(entry.durationText, systemImage: "clock")
                        Label(entry.bytesText, systemImage: "internaldrive")
                    }
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)

                    Text(entry.destinationPath)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 8) {
                        Button("导出此日志") { model.exportSelected() }
                            .controlSize(.small)
                        Button("在访达中显示") { model.revealDestination() }
                            .controlSize(.small)
                        Spacer()
                        Button("删除记录") { model.deleteSelectedLog() }
                            .controlSize(.small)
                            .foregroundColor(.red)
                    }
                    .padding(.top, 2)
                }
                .padding(12)

                Divider()

                if !model.abnormalFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.red)
                            Text("异常文件 \(model.abnormalFiles.count) 个")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        ForEach(model.abnormalFiles) { file in
                            Text("\(file.fileName) · \(file.fileSizeText) · \(file.errorMessage)")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(12)
                    Divider()
                }

                ScrollView {
                    Text(logText)
                        .font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
        } else {
            EmptyStateView(symbolName: "doc.text.magnifyingglass",
                           title: "选择左侧记录查看日志",
                           message: "包含每个文件的校验结果、跳过原因与失败明细。",
                           actionTitle: nil,
                           action: nil)
        }
    }
}

// MARK: - 历史行

struct HistoryRowView: View {
    var entry: HistoryEntry
    var isSelected: Bool
    var onTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: entry.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundColor(entry.isSuccess ? .green : .red)
                Text(entry.taskName)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(entry.bytesText)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 6) {
                Text(entry.volumeName)
                Text("·")
                Text(entry.resultSummary)
                if entry.abnormalCount > 0 {
                    Text("·")
                    Text("异常 \(entry.abnormalCount)")
                        .foregroundColor(.red)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 9))
            .foregroundColor(.secondary)
            .lineLimit(1)

            Text(DateFormatter.reelCopyShort.string(from: entry.startedAt))
                .font(.system(size: 9))
                .foregroundColor(.secondary)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}
