//
//  NamingToken.swift
//  ReelCopy（拓卡）
//
//  命名元素（Token）：目录 / 文件名可自由组合的原子单元，支持拖拽排序与实时预览。
//

import Foundation

// MARK: - 元素类型

enum NamingTokenKind: String, CaseIterable, Identifiable, Hashable, Codable {
    case date
    case time
    case sessionName
    case customText
    case projectName
    case cameraModel
    case volumeName
    case format
    case sequence

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .date: return "日期"
        case .time: return "时间"
        case .sessionName: return "场次名"
        case .customText: return "自定义文本"
        case .projectName: return "项目名"
        case .cameraModel: return "相机型号"
        case .volumeName: return "存储卡名"
        case .format: return "格式"
        case .sequence: return "序号"
        }
    }

    var symbolName: String {
        switch self {
        case .date: return "calendar"
        case .time: return "clock"
        case .sessionName: return "rectangle.stack"
        case .customText: return "textformat"
        case .projectName: return "folder"
        case .cameraModel: return "camera"
        case .volumeName: return "sdcard"
        case .format: return "doc"
        case .sequence: return "number"
        }
    }

    /// 是否需要用户填写文本内容
    ///
    /// 注意：「项目名」元素的取值来自拷贝设置面板的「项目名称」输入框，
    /// 不再要求在本元素上填写兜底文本，因此不计入「需要填写文本」。
    var requiresText: Bool {
        self == .customText
    }

    /// 是否使用日期格式配置
    var usesDateFormat: Bool {
        self == .date
    }

    /// 是否使用序号配置
    var usesSequence: Bool {
        self == .sequence
    }
}

// MARK: - 日期格式

enum NamingDateFormat: String, CaseIterable, Identifiable, Hashable, Codable {
    case yearMonthDay
    case compactDate
    case yearMonthDayTime
    case compactDateTime
    case yearMonth

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .yearMonthDay: return "2024-05-18"
        case .compactDate: return "20240518"
        case .yearMonthDayTime: return "2024-05-18_1430"
        case .compactDateTime: return "20240518_143005"
        case .yearMonth: return "2024-05"
        }
    }

    /// DateFormatter 使用的格式串
    var pattern: String {
        switch self {
        case .yearMonthDay: return "yyyy-MM-dd"
        case .compactDate: return "yyyyMMdd"
        case .yearMonthDayTime: return "yyyy-MM-dd_HHmm"
        case .compactDateTime: return "yyyyMMdd_HHmmss"
        case .yearMonth: return "yyyy-MM"
        }
    }
}

// MARK: - 命名元素

struct NamingToken: Identifiable, Hashable, Codable {

    let id: UUID
    var kind: NamingTokenKind
    var isEnabled: Bool
    /// 自定义文本（仅「自定义文本」元素使用；「项目名」元素取值来自面板输入框）
    var customText: String
    var dateFormat: NamingDateFormat
    var sequenceStart: Int
    var sequencePadding: Int

    init(id: UUID = UUID(),
         kind: NamingTokenKind,
         isEnabled: Bool = true,
         customText: String = "",
         dateFormat: NamingDateFormat = .yearMonthDay,
         sequenceStart: Int = 1,
         sequencePadding: Int = 3) {
        self.id = id
        self.kind = kind
        self.isEnabled = isEnabled
        self.customText = customText
        self.dateFormat = dateFormat
        self.sequenceStart = max(1, sequenceStart)
        self.sequencePadding = min(8, max(1, sequencePadding))
    }

    // MARK: - 派生

    var displayName: String {
        kind.displayName
    }

    var symbolName: String {
        kind.symbolName
    }

    /// 需要填写内容但当前为空
    var needsConfiguration: Bool {
        kind.requiresText && customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 预览示例值
    var sampleValue: String {
        switch kind {
        case .date:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = dateFormat.pattern
            return formatter.string(from: Date())
        case .time:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HHmmss"
            return formatter.string(from: Date())
        case .sessionName:
            return "场次1"
        case .customText:
            return customText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "自定义文本"
                : customText.trimmingCharacters(in: .whitespacesAndNewlines)
        case .projectName:
            // 取值来自拷贝设置面板的「项目名称」，未填写时该段不生成
            return "项目名"
        case .cameraModel:
            return "ILCE-7M4"
        case .volumeName:
            return "CARD_A"
        case .format:
            return "mov"
        case .sequence:
            return String(format: "%0\(sequencePadding)d", sequenceStart)
        }
    }

    var summaryText: String {
        switch kind {
        case .date: return "\(displayName)(\(dateFormat.displayName))"
        case .sequence:
            return "\(displayName)(\(sequenceStart) 起，\(sequencePadding) 位)"
        case .customText:
            return needsConfiguration ? "\(displayName)(待填写)" : "\(displayName)(\(customText))"
        case .projectName:
            return "\(displayName)(取面板填写值)"
        default:
            return displayName
        }
    }

    // MARK: - 默认组合

    /// 默认启用的元素组合：日期 + 场次名 + 序号
    static func defaultTokens() -> [NamingToken] {
        [
            NamingToken(kind: .date, dateFormat: .yearMonthDay),
            NamingToken(kind: .sessionName),
            NamingToken(kind: .sequence)
        ]
    }

    /// 全部可选元素（供「添加元素」菜单使用）
    static func allAvailableKinds() -> [NamingTokenKind] {
        NamingTokenKind.allCases
    }
}
