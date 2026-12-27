//
//  SessionListView.swift
//  ReelCopy（拓卡）
//
//  主内容区左侧：场次分类列表。支持三态勾选、选中、改名、合并、拆分、排序与阈值重分类。
//

import SwiftUI

struct SessionListView: View {
    @ObservedObject var model: SessionViewModel
    @ObservedObject var browser: BrowserViewModel
    @EnvironmentObject private var env: AppEnvironment

    /// 请求删除场次（由主流程弹出不可逆确认弹窗）
    var onDeleteSession: (UUID) -> Void = { _ in }

    /// 中间区域无场次时的占位内容（由主流程注入扫描进度 / 未扫描提示，保证版式不随状态切换）
    var emptyStateBuilder: (() -> AnyView)? = nil

    @State private var showingMergeNote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(title: "场次分类",
                       subtitle: model.isEmpty ? "扫描后自动按拍摄日期与时间间隔分组" : model.summaryText) {
                HStack(spacing: 6) {
                    Button {
                        model.mergeSelectedSessions()
                    } label: {
                        Image(systemName: "arrow.triangle.merge")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(!model.canMerge)
                    .help("合并选中场次（至少 2 个）")

                    Button {
                        model.splitBySelectedAssets()
                    } label: {
                        Image(systemName: "scissors")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(!model.canSplitSelectedSession)
                    .help("把当前勾选的素材拆分为新场次")

                    Button {
                        model.reclassify(gapSeconds: env.settings.sessionGapSeconds)
                    } label: {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(model.isEmpty)
                    .help("按当前间隔阈值（\(env.settings.sessionGapText)）重新分类")
                }
            }

            Divider()

            // 来源文件夹筛选区始终保留：无卡 / 未扫描时用等高占位顶上，
            // 避免拔卡后整块消失导致主内容区比例突变。
            if !model.sourceFolders.isEmpty {
                sourceFolderSection
                Divider()
            } else {
                SourceFolderPlaceholderSection(hint: sourceFolderPlaceholderHint)
                Divider()
            }

            if model.isEmpty {
                emptyStateContent
            } else if model.displayedSessions.isEmpty {
                filteredEmptyView
            } else {
                sessionList
            }

            if !model.unreadablePaths.isEmpty {
                Divider()
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                    Text("有 \(model.unreadablePaths.count) 个文件无法读取")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
        }
        .frame(minWidth: 268, idealWidth: 300, maxWidth: 420)
    }

    /// 来源文件夹区占位文案：区分无卡、未扫描、卡内无素材三种情况
    private var sourceFolderPlaceholderHint: String {
        guard let volume = env.selectedVolume else { return "未检测到存储卡" }
        if volume.isScanned { return "「\(volume.name)」上没有素材文件夹" }
        return "「\(volume.name)」尚未扫描，扫描后显示来源文件夹"
    }

    /// 场次区为空时的内容（优先使用主流程注入的占位，保持外框结构一致）
    @ViewBuilder
    private var emptyStateContent: some View {
        if let emptyStateBuilder {
            emptyStateBuilder()
        } else {
            EmptyStateView(symbolName: "square.stack.3d.up.slash",
                           title: "还没有场次",
                           message: "在左侧选择存储卡并点击「扫描」，ReelCopy 会按拍摄日期与时间间隔自动分场次。",
                           actionTitle: nil,
                           action: nil)
        }
    }

    /// 场次列表（可拖动排序；筛选生效时隐藏拖动手柄，避免顺序错乱）
    @ViewBuilder
    private var sessionList: some View {
        if model.isSourceFilterActive {
            List {
                ForEach(model.displayedSessions) { session in
                    rowView(session)
                }
            }
            .listStyle(PlainListStyle())
        } else {
            List {
                ForEach(model.displayedSessions) { session in
                    rowView(session)
                }
                .onMove { offsets, destination in
                    model.moveSessions(fromOffsets: offsets, toOffset: destination)
                }
            }
            .listStyle(PlainListStyle())
        }
    }

    private func rowView(_ session: ShootingSession) -> some View {
        SessionRowView(session: session,
                       isSelected: model.selectedSessionID == session.id,
                       isEditing: model.editingSessionID == session.id,
                       renameText: $model.renameDraft,
                       onSelect: { model.selectedSessionID = session.id },
                       onToggle: { model.toggleSession(session.id) },
                       onBeginRename: { model.beginRename(session.id) },
                       onCommitRename: { model.rename(session.id, to: model.renameDraft) },
                       onCancelRename: { model.cancelRename() },
                       onSplit: {
                           let index = max(1, session.assets.count / 2)
                           model.splitSession(session.id, atAssetIndex: index)
                       },
                       onDelete: { onDeleteSession(session.id) })
            .listRowInsets(EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6))
    }

    /// 来源文件夹区（可折叠、可勾选筛选）
    private var sourceFolderSection: some View {
        SourceFolderFilterSection(model: model)
    }

    /// 筛选后没有任何场次时的占位
    private var filteredEmptyView: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 22))
                .foregroundColor(.secondary)
            Text("当前来源文件夹下没有场次")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Button("勾选全部文件夹") {
                model.checkAllSourceFolders()
            }
            .controlSize(.small)
            Spacer(minLength: 0)
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - 来源文件夹筛选区

struct SourceFolderFilterSection: View {
    @ObservedObject var model: SessionViewModel
    @State private var expanded: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                folderList
                footer
            }
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                    Text("来源文件夹")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(Theme.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .help(expanded ? "收起来源文件夹" : "展开来源文件夹")

            Text(model.sourceFolderSummaryText)
                .font(.system(size: 9))
                .foregroundColor(Theme.tertiaryText)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button(model.isAllSourceFoldersChecked ? "全不选" : "全选") {
                if model.isAllSourceFoldersChecked {
                    model.uncheckAllSourceFolders()
                } else {
                    model.checkAllSourceFolders()
                }
            }
            .buttonStyle(PlainButtonStyle())
            .font(.system(size: 9))
            .foregroundColor(.accentColor)
            .help(model.isAllSourceFoldersChecked ? "取消勾选全部来源文件夹" : "勾选全部来源文件夹")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var folderList: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.sourceFolderRows) { row in
                    folderRow(row)
                }
            }
            .padding(.vertical, 2)
        }
        .frame(maxHeight: 138)
    }

    private func folderRow(_ row: SessionViewModel.SourceFolderRow) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Button {
                model.toggleSourceFolder(row.folder.path)
            } label: {
                Image(systemName: row.isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 11))
                    .foregroundColor(row.isChecked ? .accentColor : Theme.tertiaryText)
            }
            .buttonStyle(PlainButtonStyle())
            .help(row.isChecked ? "取消勾选「\(row.folder.displayName)」" : "勾选「\(row.folder.displayName)」")

            VStack(alignment: .leading, spacing: 1) {
                Text(row.folder.displayName)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(row.isChecked ? .primary : Theme.secondaryText)
                    .help(row.folder.displayName)
                Text(row.folder.countText)
                    .font(.system(size: 9))
                    .foregroundColor(Theme.tertiaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 2)

            if row.selectionState == .all {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 8))
                    .foregroundColor(.green)
                    .help("该文件夹素材已全部勾选")
            } else if row.selectionState == .partial {
                Image(systemName: "circle.lefthalf.fill")
                    .font(.system(size: 8))
                    .foregroundColor(.orange)
                    .help("该文件夹素材部分勾选")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button {
                model.selectAssetsInCheckedSourceFolders()
            } label: {
                Label("设为已选", systemImage: "checkmark.circle")
                    .font(.system(size: 9))
            }
            .controlSize(.mini)
            .help("把已勾选文件夹内的素材全部设为勾选状态")

            Spacer(minLength: 2)

            Text("\(model.checkedSourceFolderAssetCount) 个素材")
                .font(.system(size: 9))
                .foregroundColor(Theme.tertiaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

// MARK: - 来源文件夹占位区

/// 来源文件夹筛选区的等高占位：无卡 / 未扫描时占住与真实筛选区一致的高度，
/// 保证拔卡前后主内容区（场次分类 / 浏览区）比例与滚动位置不变。
struct SourceFolderPlaceholderSection: View {
    var hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .opacity(0.35)
                Text("来源文件夹")
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
            }
            .foregroundColor(Theme.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "square")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.tertiaryText)
                        Text(hint)
                            .font(.system(size: 10))
                            .foregroundColor(Theme.tertiaryText)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 138)
        }
    }
}

// MARK: - 场次行

struct SessionRowView: View {
    var session: ShootingSession
    var isSelected: Bool
    var isEditing: Bool
    @Binding var renameText: String
    var onSelect: () -> Void
    var onToggle: () -> Void
    var onBeginRename: () -> Void
    var onCommitRename: () -> Void
    var onCancelRename: () -> Void
    var onSplit: () -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            TriStateCheckbox(state: session.selectionState, action: onToggle)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                if isEditing {
                    TextField("场次名称", text: $renameText)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .font(.system(size: 12, weight: .semibold))
                        .onSubmit(onCommitRename)
                        .onExitCommand(perform: onCancelRename)
                } else {
                    HStack(spacing: 4) {
                        Text(session.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        if session.isUserRenamed {
                            Image(systemName: "pencil")
                                .font(.system(size: 8))
                                .foregroundColor(.secondary)
                        }
                    }
                }

                HStack(spacing: 6) {
                    Text(session.formattedDate)
                    Text(session.timeRangeText)
                }
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)

                HStack(spacing: 4) {
                    Text("\(session.assetCount) 个")
                    Text("·")
                    Text(ByteCountFormatter.string(fromByteCount: session.totalBytes, countStyle: .file))
                    if session.duration > 0 {
                        Text("·")
                        Text(session.durationText)
                    }
                }
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)

                if !session.kindCounts.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(kinds(of: session), id: \.self) { kind in
                            KindBadge(kind: kind, compact: true)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .overlay(
            SessionRowContextMenu(
                canSplit: session.assetCount >= 2,
                onRename: onBeginRename,
                onDelete: onDelete,
                onSplit: onSplit,
                onToggle: onToggle,
                onSelectAll: onSelect
            )
        )
    }

    private func kinds(of session: ShootingSession) -> [MediaKind] {
        MediaKind.allCases.filter { (session.kindCounts[$0] ?? 0) > 0 }
    }
}
