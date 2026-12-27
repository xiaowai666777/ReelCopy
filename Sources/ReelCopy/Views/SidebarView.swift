//
//  SidebarView.swift
//  ReelCopy（拓卡）
//
//  左侧栏：分区导航（设备 / 任务队列 / 历史 / 预设）+ 存储卡列表。
//

import SwiftUI

struct SidebarView: View {
    @ObservedObject var workspace: WorkspaceViewModel
    @ObservedObject var volumes: VolumeListViewModel
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            navigation
            Divider()
            volumeSection
            Divider()
            footer
        }
        // 顶部对齐 + 存储卡区可伸缩：插拔卡导致卡片数量变化时，
        // 导航与底部统计的位置保持不变。
        .frame(minWidth: 220, idealWidth: 248, maxWidth: 340, maxHeight: .infinity, alignment: .top)
        .background(Theme.panelBackground)
    }

    // MARK: - 分区导航

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SidebarSection.allCases) { section in
                Button {
                    env.selectedSection = section
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: section.symbolName)
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 16)
                            .foregroundColor(env.selectedSection == section ? .accentColor : .secondary)
                        Text(section.title)
                            .font(.system(size: 12, weight: env.selectedSection == section ? .semibold : .regular))
                            .foregroundColor(.primary)
                        Spacer(minLength: 4)
                        badgeCount(for: section)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(env.selectedSection == section ? Color.accentColor.opacity(0.20) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(8)
    }

    @ViewBuilder
    private func badgeCount(for section: SidebarSection) -> some View {
        switch section {
        case .devices:
            if !env.copyableVolumes.isEmpty {
                Text("\(env.copyableVolumes.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }
        case .tasks:
            if env.taskQueue.tasks.isEmpty == false {
                Text("\(env.taskQueue.tasks.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(env.taskQueue.hasActiveTask ? .accentColor : .secondary)
            }
        case .history:
            let count = env.logService.taskLogs.count
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }
        case .presets:
            EmptyView()
        }
    }

    // MARK: - 存储卡列表

    private var volumeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("存储卡")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.secondaryText)
                Spacer()
                Button {
                    volumes.scanSelectedVolume()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(volumes.isScanning || env.selectedVolume == nil)
                .help("重新扫描当前存储卡")
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            if volumes.cardVolumes.isEmpty {
                // 无卡：占位卡片放在同一个可伸缩滚动区内，
                // 区块高度与有卡时一致，不会把下方开关与底部统计顶上去或吸到中间。
                ScrollView {
                    VStack(spacing: 6) {
                        cardEmptyPlaceholder
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(volumes.cardVolumes) { volume in
                            volumeRow(volume)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
                .frame(minHeight: 120, maxHeight: .infinity)
            }

        }
    }

    /// 无卡占位卡片：与真实存储卡卡片同样式，尺寸更紧凑，居中靠上排布
    private var cardEmptyPlaceholder: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "sdcard")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.secondaryText)
                Text("未检测到存储卡")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer(minLength: 4)
            }
            Text(volumes.emptyHint)
                .font(.system(size: 10))
                .foregroundColor(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("插卡后会自动出现在这里，点「扫描」开始读取素材。")
                .font(.system(size: 10))
                .foregroundColor(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
        )
    }

    /// 单个存储卡行
    private func volumeRow(_ volume: StorageVolume) -> some View {
        VolumeRow(volume: volume,
                  isSelected: env.selectedVolumeID == volume.id,
                  isScanning: volumes.isScanning(volume: volume),
                  isEjecting: volumes.isEjecting(volume: volume),
                  ejectProgress: volumes.ejectProgressText,
                  ejectFailed: volumes.ejectFailure?.volumeID == volume.id,
                  scanPhase: volumes.scanPhaseText,
                  scanFraction: volumes.scanFraction,
                  onSelect: { volumes.select(volumeID: volume.id) },
                  onScan: { volumes.scan(volume: volume) },
                  onEject: { volumes.eject(volume: volume) },
                  onFormat: { workspace.beginFormat(volume: volume) })
    }

    // MARK: - 底部

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure = volumes.ejectFailure {
                ejectFailureCard(failure)
            }
            if let message = volumes.errorMessage {
                BannerView(message: message, level: .error) {
                    volumes.errorMessage = nil
                }
            }
            if let message = volumes.infoMessage {
                BannerView(message: message, level: .success) {
                    volumes.infoMessage = nil
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 10))
                    .foregroundColor(Theme.secondaryText)
                Text("存储卡 \(volumes.cardVolumes.count) 张 · 可拷卡 \(volumes.cardVolumes.filter { $0.isCopyEligible }.count) 张")
                    .lineLimit(1)
                    .font(.system(size: 10))
                    .foregroundColor(Theme.secondaryText)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// 弹出失败卡片：红色错误语义 + 原位「重试弹出」+ 可操作引导。
    /// 旧实现把「未能弹出，卡片仍挂载中」塞进绿色成功横幅，语义与颜色完全相反。
    @ViewBuilder
    private func ejectFailureCard(_ failure: VolumeListViewModel.EjectFailure) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            BannerView(message: "「\(failure.volumeName)」未能弹出，卡片仍挂载中", level: .error) {
                volumes.dismissEjectFailure()
            }
            Text(failure.reason)
                .font(.system(size: 10))
                .foregroundColor(.red)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button {
                    volumes.retryEject()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9, weight: .bold))
                        Text("重试弹出")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundColor(.red)
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(!volumes.canRetryEject)
                .help(volumes.canRetryEject ? "再次尝试安全弹出该卡" : "当前有扫描/弹出任务进行中，完成后再试")
                .accessibilityLabel("重试弹出「\(failure.volumeName)」")
                Spacer(minLength: 0)
            }
            Text(volumes.ejectRetryGuidance)
                .font(.system(size: 10))
                .foregroundColor(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 存储卡行

struct VolumeRow: View {
    var volume: StorageVolume
    var isSelected: Bool
    var isScanning: Bool
    /// 正在弹出该卡：按钮换成只读的「正在弹出…」，禁止重复点击
    var isEjecting: Bool
    /// 弹出中的细粒度进度（重试等待文案），nil 时显示默认提示
    var ejectProgress: String?
    /// 该卡上一次弹出失败：行内用红色提示，避免只有底部横幅才知道
    var ejectFailed: Bool
    var scanPhase: String
    var scanFraction: Double
    var onSelect: () -> Void
    var onScan: () -> Void
    var onEject: () -> Void
    var onFormat: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: volume.isRemovable ? "externaldrive.fill" : "externaldrive.connected.to.line.below.fill")
                    .font(.system(size: 13))
                    .foregroundColor(isSelected ? .accentColor : .secondary)
                Text(volume.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(volume.mediaBadge)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }

            Text(volume.capacitySummary)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)

            if isScanning {
                VStack(alignment: .leading, spacing: 3) {
                    Text(scanPhase.isEmpty ? "正在扫描…" : scanPhase)
                        .font(.system(size: 10))
                        .foregroundColor(.accentColor)
                        .lineLimit(1)
                    ProgressView(value: max(0.02, min(1, scanFraction)))
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }
            } else if let summary = volume.scanSummary {
                HStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Text(summary)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text(volume.scanState.displayName)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            if isEjecting {
                // 重试等待期间显示「正在等待系统释放占用…（第 N 次重试）」，别让界面看起来卡死
                Text(ejectProgress ?? "正在卸载卷，请稍候，勿拔卡")
                    .font(.system(size: 10))
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
            } else if ejectFailed {
                Text("未能弹出，卡片仍挂载中")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.red)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                Button("扫描", action: onScan)
                    .buttonStyle(LinkButtonStyle())
                    .controlSize(.small)
                    .disabled(isScanning || isEjecting)
                if volume.isEjectSupported {
                    if isEjecting {
                        // 点击瞬间就进入可见的进行态，界面不会看起来像卡住
                        HStack(spacing: 4) {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .controlSize(.small)
                                .scaleEffect(0.7)
                            Text("正在弹出…")
                                .foregroundColor(.accentColor)
                        }
                        .disabled(true)
                        .accessibilityLabel("正在弹出「\(volume.name)」")
                    } else {
                        Button("弹出", action: onEject)
                            .buttonStyle(LinkButtonStyle())
                            .controlSize(.small)
                            .accessibilityLabel("安全弹出「\(volume.name)」")
                    }
                }
                if volume.isFormattable {
                    Button("格式化", action: onFormat)
                        .buttonStyle(LinkButtonStyle())
                        .controlSize(.small)
                        .foregroundColor(.red)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10))
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.14),
                              lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}
