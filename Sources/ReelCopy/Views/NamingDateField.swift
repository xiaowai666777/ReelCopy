//
//  NamingDateField.swift
//  ReelCopy（拓卡）
//
//  命名 / 导出设置里的「日期」输入框：可手填的文本框（yyyy-MM-dd），默认当天。
//
//  这里刻意不用 SwiftUI 的 TextField：实测 SwiftUI 文本框的绑定在 macOS 上要等回车或失焦
//  才回写，用户「输完日期直接点保存并开始拷贝」时新日期会丢（文件夹名仍是旧日期）。
//  改成包装 NSTextField 并实现 controlTextDidChange：只要当前文本已是合法完整日期就立刻提交，
//  保证不按回车也能生效；非法 / 半截输入仍留到回车或失焦时统一提示并回退到当天。
//

import AppKit
import SwiftUI

struct NamingDateField: View {
    /// 模型中的规范日期文本（yyyy-MM-dd）
    var modelText: String
    /// 非法输入的提示语（nil 表示当前输入合法）
    var hint: String?
    /// 日期文本变化时提交（合法即时提交，失焦 / 回车时无条件提交交由视图模型校验）
    var onCommit: (String) -> Void
    /// 一键回到当天
    var onToday: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("日期")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)

                DateTextField(text: modelText,
                              forceSync: hint != nil,
                              onEdit: onCommit)
                    .frame(width: 112, height: 21)
                    .help("命名与导出使用的日期，格式 yyyy-MM-dd，可直接手填修改；非法输入会提示并回退到当天")

                Button("今天") { onToday() }
                    .buttonStyle(PlainButtonStyle())
                    .font(.system(size: 10))
                    .foregroundColor(.accentColor)
                    .help("把日期重置为当天")
                    .accessibilityIdentifier("namingDateTodayButton")

                Spacer(minLength: 0)
            }

            if let hint {
                Label(hint, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("namingDateHint")
            }
        }
    }
}

/// 包装 NSTextField 的日期输入框：逐键监听、合法即刻提交，避免 SwiftUI TextField 延迟回写导致改动静默丢失
private struct DateTextField: NSViewRepresentable {
    var text: String
    /// 非法回退后需要强行把输入框内容刷成生效值（即使仍在编辑中）
    var forceSync: Bool
    var onEdit: (String) -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.isEditable = true
        field.isSelectable = true
        field.controlSize = .small
        field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        field.placeholderString = "yyyy-MM-dd"
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("namingDateField")
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        // 编辑过程中不覆盖用户输入；只有模型变化（点「今天」、重开面板）或非法回退时才强制同步
        let isEditing = nsView.currentEditor() != nil
        if (forceSync || !isEditing), nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: DateTextField

        init(_ parent: DateTextField) { self.parent = parent }

        /// 逐键触发：文本一旦构成合法完整日期就立刻提交，用户不必先按回车
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let value = field.stringValue.count == 10
                ? field.stringValue
                : field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.count == 10, AppSettings.date(from: value) != nil else { return }
            parent.onEdit(value)
        }

        /// 回车 / 失焦：无条件提交，非法输入由视图模型提示并回退到当天
        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.onEdit(field.stringValue)
        }
    }
}
