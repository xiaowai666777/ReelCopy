//
//  SessionClassifier.swift
//  ReelCopy（拓卡）
//
//  场次分类：按拍摄日分组 → 单日内按间隔阈值拆分 → 合并 / 拆分 / 改名 / 排序。
//  纯函数式设计：所有调整都返回新的场次数组，便于撤销与单元自测。
//

import Foundation

// MARK: - 日分组

struct SessionDayGroup: Identifiable, Hashable {
    let date: Date
    var assets: [MediaAsset]

    var id: Date { date }
    var totalBytes: Int64 { assets.totalBytes }
    var startTime: Date? { assets.map(\.captureDate).min() }
    var endTime: Date? { assets.map(\.captureDate).max() }
}

// MARK: - 分类器

final class SessionClassifier: @unchecked Sendable {

    /// 场次默认名前缀
    static let defaultNamePrefix = "场次"

    private let calendar: Calendar

    init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    // MARK: - 阈值与排序

    /// 把阈值收敛到允许区间（1 分钟 – 24 小时）
    static func normalizedGap(_ gapSeconds: TimeInterval) -> TimeInterval {
        guard gapSeconds.isFinite else { return AppSettings.default.sessionGapSeconds }
        return min(max(gapSeconds, AppSettings.sessionGapRange.lowerBound),
                   AppSettings.sessionGapRange.upperBound)
    }

    static func defaultName(index: Int) -> String {
        "\(defaultNamePrefix) \(max(1, index))"
    }

    /// 稳定的素材排序：拍摄时间优先，同时间按文件名自然序
    static func assetOrder(_ lhs: MediaAsset, _ rhs: MediaAsset) -> Bool {
        if lhs.captureDate != rhs.captureDate { return lhs.captureDate < rhs.captureDate }
        let nameOrder = lhs.fileName.localizedStandardCompare(rhs.fileName)
        if nameOrder == .orderedSame { return lhs.id < rhs.id }
        return nameOrder == .orderedAscending
    }

    /// Keep an edited subtitle or XMP next to its same-directory primary when grouping by time.
    static func alignSidecars(_ assets: inout [MediaAsset]) {
        guard assets.contains(where: { $0.kind == .sidecar }) else { return }
        var sources: [String: MediaAsset] = [:]
        for asset in assets where asset.kind != .sidecar {
            let key = asset.url.deletingPathExtension().path.lowercased()
            if let current = sources[key], current.kind.sortIndex >= asset.kind.sortIndex { continue }
            sources[key] = asset
        }
        for i in assets.indices where assets[i].kind == .sidecar && assets[i].fileExtension != "wav" {
            let base = assets[i].url.deletingPathExtension()
            let key = base.path.lowercased()
            let extra = MediaKind.kind(for: base) != nil ? sources[base.deletingPathExtension().path.lowercased()] : nil
            if let paired = sources[key] ?? extra {
                assets[i].captureDate = paired.captureDate
                assets[i].captureDateSource = .companion
            }
        }
    }

    // MARK: - 自动分类

    /// 按拍摄日分组，并在单日内按 gapSeconds（相邻间隔 ≥ 阈值）拆分场次
    func classify(assets: [MediaAsset],
                  gapSeconds: TimeInterval,
                  volumeID: String? = nil) -> [ShootingSession] {
        let gap = Self.normalizedGap(gapSeconds)
        var sessions: [ShootingSession] = []
        var order = 0

        for group in groupByDay(assets) {
            let clusters = splitByGap(assets: group.assets, gapSeconds: gap)
            for (offset, cluster) in clusters.enumerated() {
                sessions.append(
                    ShootingSession(date: group.date,
                                    name: Self.defaultName(index: offset + 1),
                                    assets: cluster,
                                    isSelected: false,
                                    orderIndex: order,
                                    isUserRenamed: false,
                                    volumeID: volumeID)
                )
                order += 1
            }
        }

        return sessions
    }

    /// 按拍摄日（本地时区 00:00）分组
    func groupByDay(_ assets: [MediaAsset]) -> [SessionDayGroup] {
        var buckets: [Date: [MediaAsset]] = [:]
        for asset in assets {
            let day = calendar.startOfDay(for: asset.captureDate)
            buckets[day, default: []].append(asset)
        }
        return buckets.keys.sorted().map { day in
            SessionDayGroup(date: day, assets: (buckets[day] ?? []).sorted(by: Self.assetOrder))
        }
    }

    /// 按时间间隔阈值拆分为若干簇（相邻素材间隔 ≥ gapSeconds 即断开）
    func splitByGap(assets: [MediaAsset], gapSeconds: TimeInterval) -> [[MediaAsset]] {
        let gap = Self.normalizedGap(gapSeconds)
        let sorted = assets.sorted(by: Self.assetOrder)
        guard !sorted.isEmpty else { return [] }

        var clusters: [[MediaAsset]] = []
        var current: [MediaAsset] = [sorted[0]]

        for asset in sorted.dropFirst() {
            if let previous = current.last,
               asset.captureDate.timeIntervalSince(previous.captureDate) >= gap {
                clusters.append(current)
                current = [asset]
            } else {
                current.append(asset)
            }
        }
        clusters.append(current)
        return clusters
    }

    // MARK: - 合并

    /// 合并多个场次（返回 nil 表示无有效输入）
    func merge(_ sessions: [ShootingSession], name: String? = nil) -> ShootingSession? {
        let ordered = sessions.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.orderIndex < rhs.orderIndex
        }
        guard let first = ordered.first else { return nil }

        let assets = ordered.flatMap(\.assets).sorted(by: Self.assetOrder)
        let date = assets.first.map { calendar.startOfDay(for: $0.captureDate) } ?? first.date
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (trimmedName?.isEmpty == false ? trimmedName! : first.name)

        return ShootingSession(id: first.id,
                               date: date,
                               name: finalName,
                               assets: assets,
                               isSelected: ordered.contains { $0.isSelected },
                               orderIndex: ordered.map(\.orderIndex).min() ?? first.orderIndex,
                               isUserRenamed: trimmedName?.isEmpty == false || ordered.contains { $0.isUserRenamed },
                               volumeID: first.volumeID ?? ordered.compactMap(\.volumeID).first)
    }

    /// 在列表中合并指定场次，合并结果占据被合并场次的最前位置
    func merge(_ sessions: [ShootingSession],
               merging ids: Set<UUID>,
               name: String? = nil) -> [ShootingSession] {
        guard ids.count >= 2 else { return sessions }

        let ordered = sessions.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.orderIndex < rhs.orderIndex
        }
        let targets = ordered.filter { ids.contains($0.id) }
        guard targets.count >= 2, let merged = merge(targets, name: name) else { return sessions }

        var result: [ShootingSession] = []
        var didInsert = false
        for session in ordered {
            if ids.contains(session.id) {
                if !didInsert {
                    result.append(merged)
                    didInsert = true
                }
            } else {
                result.append(session)
            }
        }
        return resequence(result)
    }

    // MARK: - 拆分

    /// 按素材下标拆分场次（index 为右侧起点，必须在 1..<count 之间）
    func split(_ session: ShootingSession, atIndex index: Int) -> [ShootingSession] {
        guard index > 0, index < session.assets.count else { return [session] }

        let sorted = session.assets.sorted(by: Self.assetOrder)
        var left = session
        left.assets = Array(sorted.prefix(index))

        let right = ShootingSession(id: UUID(),
                                    date: session.date,
                                    name: "\(session.name) (2)",
                                    assets: Array(sorted.suffix(from: index)),
                                    isSelected: session.isSelected,
                                    orderIndex: session.orderIndex + 1,
                                    isUserRenamed: true,
                                    volumeID: session.volumeID)

        left.name = "\(session.name) (1)"
        left.isUserRenamed = true
        return [left, right]
    }

    /// 把选中的素材拆成新场次；未被选中的留在原场次
    func split(_ session: ShootingSession,
               movingAssetIDs ids: Set<String>,
               newName: String? = nil) -> [ShootingSession] {
        guard !ids.isEmpty, ids.count < session.assets.count else { return [session] }

        let moved = session.assets.filter { ids.contains($0.id) }.sorted(by: Self.assetOrder)
        let staying = session.assets.filter { !ids.contains($0.id) }.sorted(by: Self.assetOrder)
        guard !moved.isEmpty, !staying.isEmpty else { return [session] }

        var left = session
        left.assets = staying

        let trimmed = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = ShootingSession(id: UUID(),
                                    date: session.date,
                                    name: (trimmed?.isEmpty == false ? trimmed! : "\(session.name) 拆分"),
                                    assets: moved,
                                    isSelected: true,
                                    orderIndex: session.orderIndex + 1,
                                    isUserRenamed: true,
                                    volumeID: session.volumeID)
        return [left, right]
    }

    /// 在列表中执行拆分（自动重排 orderIndex）
    func split(_ sessions: [ShootingSession],
               sessionID: UUID,
               atIndex index: Int) -> [ShootingSession] {
        guard let target = sessions.first(where: { $0.id == sessionID }) else { return sessions }
        let pieces = split(target, atIndex: index)
        guard pieces.count == 2 else { return sessions }

        var result: [ShootingSession] = []
        for session in sessions.sorted(by: Self.sessionOrder) {
            if session.id == sessionID {
                result.append(contentsOf: pieces)
            } else {
                result.append(session)
            }
        }
        return resequence(result)
    }

    // MARK: - 改名

    func rename(_ session: ShootingSession, to newName: String) -> ShootingSession {
        var copy = session
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return copy }
        copy.name = trimmed
        copy.isUserRenamed = true
        return copy
    }

    /// 在列表中按 id 改名
    func rename(_ sessions: [ShootingSession], sessionID: UUID, to newName: String) -> [ShootingSession] {
        sessions.map { session in
            session.id == sessionID ? rename(session, to: newName) : session
        }
    }

    /// 为未改名场次按日重新生成默认名（「场次 1」「场次 2」…）
    func autoRename(_ sessions: [ShootingSession]) -> [ShootingSession] {
        var counters: [Date: Int] = [:]
        return sessions.sorted(by: Self.sessionOrder).map { session in
            var copy = session
            let next = (counters[session.date] ?? 0) + 1
            counters[session.date] = next
            if !session.isUserRenamed {
                copy.name = Self.defaultName(index: next)
            }
            return copy
        }
    }

    // MARK: - 排序

    static func sessionOrder(_ lhs: ShootingSession, _ rhs: ShootingSession) -> Bool {
        // orderIndex 优先：用户手动拖拽后的顺序必须覆盖拍摄日期顺序
        if lhs.orderIndex != rhs.orderIndex { return lhs.orderIndex < rhs.orderIndex }
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    /// 归一化 orderIndex（0..n-1），并返回同一排序下的新数组
    func resequence(_ sessions: [ShootingSession]) -> [ShootingSession] {
        // 按传入顺序回写序号（调用方已完成排序），避免二次排序抹掉用户手动顺序
        sessions.enumerated().map { index, session in
            var copy = session
            copy.orderIndex = index
            return copy
        }
    }

    /// 拖拽重排（fromOffsets 为当前数组下标，toOffset 为目标插入位置）
    func reorder(_ sessions: [ShootingSession], fromOffsets: IndexSet, toOffset: Int) -> [ShootingSession] {
        let ordered = sessions.sorted(by: Self.sessionOrder)
        let validOffsets = fromOffsets.filter { $0 >= 0 && $0 < ordered.count }.sorted()
        guard !validOffsets.isEmpty else { return ordered }

        let moving = validOffsets.map { ordered[$0] }
        var remaining = ordered
        for index in validOffsets.reversed() {
            remaining.remove(at: index)
        }

        let removedBefore = validOffsets.filter { $0 < toOffset }.count
        let insertIndex = min(max(0, toOffset - removedBefore), remaining.count)
        remaining.insert(contentsOf: moving, at: insertIndex)
        return resequence(remaining)
    }

    /// 按 id 列表顺序重排（用于拖拽结束后按 UI 顺序回写）
    func reorder(_ sessions: [ShootingSession], byOrderedIDs ids: [UUID]) -> [ShootingSession] {
        let map = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        var result = ids.compactMap { map[$0] }
        for session in sessions.sorted(by: Self.sessionOrder) where !ids.contains(session.id) {
            result.append(session)
        }
        return resequence(result)
    }

    // MARK: - 阈值变更重算

    /// 用新的间隔阈值重新划分（保留用户已改的场次名，按素材集合精确匹配）
    func applyGapThreshold(_ sessions: [ShootingSession],
                           gapSeconds: TimeInterval) -> [ShootingSession] {
        let gap = Self.normalizedGap(gapSeconds)
        let existing = sessions.sorted(by: Self.sessionOrder)
        let allAssets = existing.flatMap(\.assets)
        guard !allAssets.isEmpty else { return sessions }

        var userNamed: [Set<String>: ShootingSession] = [:]
        for session in existing where session.isUserRenamed {
            userNamed[Set(session.assets.map(\.id))] = session
        }

        var result: [ShootingSession] = []
        for group in groupByDay(allAssets) {
            let clusters = splitByGap(assets: group.assets, gapSeconds: gap)
            for (offset, cluster) in clusters.enumerated() {
                let key = Set(cluster.map(\.id))
                if let previous = userNamed[key] {
                    var copy = previous
                    copy.assets = cluster
                    copy.date = group.date
                    result.append(copy)
                } else {
                    result.append(
                        ShootingSession(date: group.date,
                                        name: Self.defaultName(index: offset + 1),
                                        assets: cluster,
                                        orderIndex: result.count,
                                        volumeID: cluster.first.flatMap { asset in
                                            existing.first(where: { $0.assets.contains(where: { $0.id == asset.id }) })?.volumeID
                                        })
                    )
                }
            }
        }
        return autoRename(resequence(result))
    }

    // MARK: - 一致性校验

    /// 返回结构性告警（空场次、跨日、orderIndex 重复等）
    func validate(_ sessions: [ShootingSession]) -> [String] {
        var issues: [String] = []

        for session in sessions where session.assets.isEmpty {
            issues.append("场次「\(session.name)」不含任何素材")
        }

        var seenOrder = Set<Int>()
        for session in sessions where !seenOrder.insert(session.orderIndex).inserted {
            issues.append("场次排序序号重复：\(session.orderIndex)")
        }

        for session in sessions {
            let days = Set(session.assets.map { calendar.startOfDay(for: $0.captureDate) })
            if days.count > 1 {
                issues.append("场次「\(session.name)」跨越了多个拍摄日")
            }
        }

        var seenAssets = Set<String>()
        for asset in sessions.flatMap(\.assets) where !seenAssets.insert(asset.id).inserted {
            issues.append("素材重复出现：\(asset.fileName)")
        }

        return issues
    }
}
