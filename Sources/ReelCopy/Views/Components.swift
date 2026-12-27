//
//  Components.swift
//  ReelCopy（拓卡）
//
//  通用小部件：三态勾选、格式徽章、统计标签、空态提示、卡片容器。
//  全部使用 macOS 12 可用 API，跟随系统深浅色自动适配。
//

import SwiftUI

// MARK: - 语义配色（深浅色统一适配）

enum Theme {
    /// 侧栏/底栏等次级面板背景：深色下比窗口背景略亮，形成层次
    static var panelBackground: Color { Color(nsColor: .underPageBackgroundColor) }
    /// 次级文字：比系统 .secondary 再亮一档，保证深色下对比度
    static var secondaryText: Color { Color.primary.opacity(0.76) }
    /// 三级文字（补充说明）
    static var tertiaryText: Color { Color.primary.opacity(0.58) }
    /// 自定义分隔线（跨深浅色一致）
    static var separator: Color { Color.primary.opacity(0.12) }
}

// MARK: - 三态勾选

struct TriStateCheckbox: View {
    var state: ShootingSession.SelectionState
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(PlainButtonStyle())
        .help(helpText)
    }

    private var symbolName: String {
        switch state {
        case .all: return "checkmark.square.fill"
        case .partial: return "minus.square.fill"
        case .none: return "square"
        }
    }

    private var color: Color {
        state == .none ? .secondary : .accentColor
    }

    private var helpText: String {
        switch state {
        case .all: return "取消全选"
        case .partial: return "部分选中，点击全部选中"
        case .none: return "全选"
        }
    }
}

// MARK: - 格式徽章

struct KindBadge: View {
    var kind: MediaKind
    var compact: Bool = false

    var body: some View {
        Text(kind.displayName)
            .font(.system(size: compact ? 9 : 10, weight: .semibold))
            .padding(.horizontal, compact ? 4 : 6)
            .padding(.vertical, compact ? 1 : 2)
            .background(backgroundColor.opacity(0.18))
            .foregroundColor(backgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var backgroundColor: Color {
        switch kind {
        case .image: return .blue
        case .raw: return .orange
        case .video: return .purple
        case .sidecar: return .teal
        }
    }
}

// MARK: - 统计标签

struct StatChip: View {
    var symbolName: String?
    var text: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let symbolName {
                Image(systemName: symbolName).font(.system(size: 10))
            }
            Text(text).font(.system(size: 11))
        }
        .foregroundColor(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.secondary.opacity(0.10))
        .clipShape(Capsule())
    }
}

// MARK: - 空态

struct EmptyStateView: View {
    var symbolName: String
    var title: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 34, weight: .light))
                .foregroundColor(Theme.secondaryText)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 卡片容器

struct CardContainer<Content: View>: View {
    var title: String?
    var symbolName: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 6) {
                    if let symbolName {
                        Image(systemName: symbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
            content()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
        )
    }
}

// MARK: - 键值行

struct InfoRow: View {
    var label: String
    var value: String
    var valueColor: Color = .primary
    var monospaced: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .frame(width: 78, alignment: .trailing)
            Text(value)
                .font(.system(size: 11, design: monospaced ? .monospaced : .default))
                .foregroundColor(valueColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 分区标题

struct PaneHeader<Trailing: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - 提示条

struct BannerView: View {
    var message: String
    var level: BannerLevel = .info
    var onClose: (() -> Void)?

    enum BannerLevel {
        case info, success, warning, error

        var color: Color {
            switch self {
            case .info: return .accentColor
            case .success: return .green
            case .warning: return .orange
            case .error: return .red
            }
        }

        var symbolName: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: level.symbolName)
                .foregroundColor(level.color)
            Text(message)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(level.color.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(level.color.opacity(0.28), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
