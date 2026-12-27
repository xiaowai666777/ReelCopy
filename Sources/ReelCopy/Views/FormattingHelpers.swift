//
//  FormattingHelpers.swift
//  ReelCopy（拓卡）
//
//  界面层共享的格式化工具与少量通用扩展。
//

import Foundation

extension DateFormatter {
    /// 短日期时间：2026-12-21 05:30
    static let reelCopyShort: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    /// 仅日期：2026-12-21
    static let reelCopyDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}
