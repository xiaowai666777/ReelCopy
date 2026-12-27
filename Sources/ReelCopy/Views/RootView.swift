//
//  RootView.swift
//  ReelCopy（拓卡）
//
//  三段式主界面：左侧栏（设备 / 任务队列 / 历史 / 预设）+ 主内容区 + 底部操作栏。
//  全部弹窗（拷贝设置、命名编辑器、格式询问、格式化、异常汇总、设置）在此统一挂载。
//

import AppKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var env: AppEnvironment
    @StateObject private var workspace: WorkspaceViewModel

    init() {
        let environment = AppEnvironment.shared
        _workspace = StateObject(wrappedValue: WorkspaceViewModel(env: environment))
    }

    var body: some View {
        HSplitView {
            SidebarView(workspace: workspace, volumes: workspace.volumes)
                .frame(minWidth: 220, idealWidth: 250, maxWidth: 340, maxHeight: .infinity)

            VStack(spacing: 0) {
                content
                Divider()
                BottomBarView(workspace: workspace,
                              sessions: workspace.sessions,
                              setup: workspace.setup,
                              queue: workspace.queue)
            }
            .frame(minWidth: 740, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 1024, minHeight: 660, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        // 空格快速预览：网格 / 列表 / 侧栏任意焦点状态下按空格都能弹出预览，
        // 预览打开后空格与方向键交给预览浮层；方向键在主界面移动素材聚焦格。
        .sessionDeleteKeys(isEnabled: env.selectedSection == .devices
                                       && workspace.preview == nil
                                       && !workspace.isShowingDeleteSessionSheet
                                       && !workspace.isShowingFormatSheet,
                           onDelete: {
                               guard let id = workspace.sessions.selectedSessionID else {
                                   workspace.deleteKeyHint()
                                   return
                               }
                               workspace.beginDeleteSession(id)
                           })
        .quickLookKeys(isPreviewOpen: { workspace.isPreviewOpen },
                       onSpace: { workspace.openQuickLook() },
                       onArrow: { horizontal, vertical in
                           workspace.moveFocus(horizontal: horizontal, vertical: vertical)
                       })
        .overlay {
            if let preview = workspace.preview {
                MediaPreviewView(model: preview,
                                 sessions: workspace.sessions,
                                 onClose: { workspace.closePreview() })
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $env.isShowingSettings) {
            SettingsView(model: workspace.settingsModel)
                .environmentObject(env)
        }
        .sheet(isPresented: $workspace.isShowingCopySetup) {
            CopySetupSheet(workspace: workspace)
                .environmentObject(env)
        }
        .sheet(isPresented: namingEditorPresented) {
            if let editor = workspace.namingEditor {
                NamingRuleEditorView(editor: editor,
                                     onApply: { workspace.applyEditedRule() },
                                     onCancel: { workspace.cancelNamingEditor() })
                    .environmentObject(env)
            }
        }
        .sheet(isPresented: $workspace.isShowingFormatAskSheet) {
            FormatAskSheet(workspace: workspace)
                .environmentObject(env)
        }
        .sheet(isPresented: $workspace.isShowingDeleteSessionSheet) {
            DeleteSessionSheet(workspace: workspace)
                .environmentObject(env)
        }
        .sheet(isPresented: $workspace.isShowingFormatSheet) {
            FormatVolumeSheet(workspace: workspace)
                .environmentObject(env)
        }
        .sheet(isPresented: createFolderPresented) {
            CreateFolderSheet(workspace: workspace)
                .environmentObject(env)
        }
        .sheet(isPresented: Binding(get: { workspace.queue.isShowingAbnormalSheet },
                                    set: { workspace.queue.isShowingAbnormalSheet = $0 })) {
            AbnormalFilesSheet(workspace: workspace)
                .environmentObject(env)
        }
        .onAppear {
            switch ProcessInfo.processInfo.environment["REELCOPY_UI_SMOKE"] {
            case "settings": env.isShowingSettings = true
            case "copysetup": workspace.isShowingCopySetup = true
            case "naming": workspace.openNamingEditorForPresets()
            case "format": if let v = workspace.volumes.selectedVolume { workspace.beginFormat(volume: v) }
            case "preview", "preview-video", "preview-focus":
                // 预览相关自测需要先完成一次扫描，扫描结束会回调 runUISmokeAction
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { workspace.scanSelectedVolume() }
            case "scan":
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { workspace.scanSelectedVolume() }
            case "bigindex", "formatcycle", "formatalways", "deletesession":
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { workspace.scanSelectedVolume() }
            case "deletesafetyprobe":
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { workspace.runDeleteSafetyProbe() }
            case "deleteprobeinternal":
                // 预检探针需要等卷列表装载完成，再跑一次真实卷的删除预检
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { workspace.runDeleteProbeForInternalVolume() }
            case "copyedit":
                workspace.isShowingCopySetup = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    workspace.openNamingEditor(rule: workspace.setup.namingRule)
                }
            case "copyfolder":
                workspace.isShowingCopySetup = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { workspace.beginCreateFolder() }
            default: break
            }
        }
        .alert(isPresented: Binding(get: { env.bannerMessage != nil },
                                    set: { if !$0 { env.bannerMessage = nil; env.bannerRevealURL = nil } })) {
            // 拷贝完成等提示里带上「在访达中显示」，让用户一步就能落到真实输出文件夹，
            // 而不是只看一句「已完成」再去目录树里自己找。
            if let revealURL = env.bannerRevealURL {
                return Alert(title: Text("提示"),
                             message: Text(env.bannerMessage ?? ""),
                             primaryButton: .default(Text("在访达中显示")) {
                                 // 与任务卡按钮共用同一套定位逻辑：目录直接打开，文件才做选中定位。
                                 workspace.revealInFinder(path: revealURL.path)
                                 env.bannerMessage = nil
                                 env.bannerRevealURL = nil
                             },
                             secondaryButton: .cancel(Text("好")) {
                                 env.bannerMessage = nil
                                 env.bannerRevealURL = nil
                             })
            }
            return Alert(title: Text("提示"),
                         message: Text(env.bannerMessage ?? ""),
                         dismissButton: .default(Text("好")))
        }
    }

    // MARK: - 分区内容

    /// 拷贝设置面板打开时，命名编辑器由面板自身挂载，根视图不再重复排队
    private var namingEditorPresented: Binding<Bool> {
        Binding(get: { workspace.isShowingNamingEditor && !workspace.isShowingCopySetup },
                set: { workspace.isShowingNamingEditor = $0 })
    }

    /// 同上：新建大类面板
    private var createFolderPresented: Binding<Bool> {
        Binding(get: { workspace.isShowingCreateFolderSheet && !workspace.isShowingCopySetup },
                set: { workspace.isShowingCreateFolderSheet = $0 })
    }

    @ViewBuilder
    private var content: some View {
        switch env.selectedSection {
        case .devices:
            devicesContent
        case .tasks:
            TaskQueueView(workspace: workspace, model: workspace.queue)
        case .history:
            HistoryView(model: workspace.history, queue: workspace.queue)
        case .presets:
            PresetsView(model: workspace.presets, workspace: workspace)
        }
    }

    private var devicesContent: some View {
        // 无论有无存储卡、有无场次都保持「场次分类 + 素材浏览」两栏结构，
        // 只有栏内占位文案变化，避免拔卡后整块版式塌缩重排。
        HSplitView {
            SessionListView(model: workspace.sessions,
                            browser: workspace.browser,
                            onDeleteSession: { workspace.beginDeleteSession($0) },
                            emptyStateBuilder: { AnyView(devicesEmptyState) })
                .frame(minWidth: 268, idealWidth: 300, maxWidth: 420)
            BrowserPane(browser: workspace.browser,
                        sessions: workspace.sessions,
                        onOpenPreview: { asset in workspace.openPreview(asset: asset) })
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 场次为空时中间栏的占位：无卡 / 扫描中 / 已扫无素材 / 未扫描
    @ViewBuilder
    private var devicesEmptyState: some View {
        if env.selectedVolume == nil {
            EmptyStateView(symbolName: "sdcard",
                           title: "未检测到存储卡",
                           message: "插入 CFexpress / SD / SSD 等存储卡后会自动出现在左侧列表，点击「扫描」即可开始。",
                           actionTitle: nil,
                           action: nil)
        } else if workspace.volumes.isScanning {
            VStack(spacing: 10) {
                ProgressView(value: max(0.02, min(1, workspace.volumes.scanFraction)))
                    .progressViewStyle(.linear)
                    .frame(width: 220)
                Text(workspace.volumes.scanPhaseText)
                    .font(.system(size: 12, weight: .medium))
                Text(workspace.volumes.scanDetailText)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.secondaryText)
                    .lineLimit(1)
                Button("取消扫描") { workspace.volumes.cancelScan() }
                    .controlSize(.small)
                    .disabled(workspace.volumes.isCancellingScan)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if env.selectedVolume?.isScanned == true {
            EmptyStateView(symbolName: "tray",
                           title: "该存储卡上已没有素材",
                           message: "场次内素材被删除后会从存储卡物理移除，此处的场次也会随之消失。可点「重新扫描」核对存储卡当前内容。",
                           actionTitle: "重新扫描「\(env.selectedVolume?.name ?? "")」",
                           action: { workspace.scanSelectedVolume() })
        } else {
            EmptyStateView(symbolName: "sparkle.magnifyingglass",
                           title: "尚未扫描该存储卡",
                           message: "扫描后会读取全部图片 / RAW / 视频的元数据，并按拍摄日期与时间间隔自动生成场次。",
                           actionTitle: "扫描「\(env.selectedVolume?.name ?? "")」",
                           action: { workspace.scanSelectedVolume() })
        }
    }
}
