import Foundation
import SwiftUI
import UIKit

private final class ScopedDirectory {
    let url: URL
    let scoped: Bool
    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

@MainActor
final class PhoneModel: ObservableObject {
    @Published var source: URL?
    @Published var target: URL?
    @Published var sessions = [ShootingSession]()
    @Published var selected = Set<String>()
    @Published var issues = [String]()
    @Published var history = [CopyLog]()
    @Published var plan: PhonePlan {
        didSet {
            if let data = try? JSONEncoder().encode(plan) { UserDefaults.standard.set(data, forKey: "mobilePlan") }
            if oldValue.gap != plan.gap {
                sessions = SessionClassifier().classify(assets: assets, gapSeconds: Double(plan.gap * 60))
            }
        }
    }
    @Published var busy = false
    @Published var copying = false
    @Published var paused = false
    @Published var phase = ""
    @Published var note = ""
    @Published var progress = CopyProgressSnapshot()
    @Published var latest: CopyLog?
    private var assets = [MediaAsset]()
    private var sourceAccess: ScopedDirectory?
    private var targetAccess: ScopedDirectory?
    private var active: CopyControl?
    private let reports = LocalArchive<CopyLog>("History")
    private let installation: String

    init() {
        let prefs = UserDefaults.standard
        plan = prefs.data(forKey: "mobilePlan").flatMap { try? JSONDecoder().decode(PhonePlan.self, from: $0) } ?? PhonePlan()
        installation = prefs.string(forKey: "installation") ?? UUID().uuidString
        prefs.set(installation, forKey: "installation")
        reports.load(limit: 100) { [weak self] records in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ids = Set(self.history.map(\.taskID))
                self.history += records.filter { !ids.contains($0.taskID) }
            }
        }
    }

    var size: String {
        let total = assets.reduce(Int64(0)) { $0 + (selected.contains($1.id) ? $1.fileSize : 0) }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
    var count: Int { assets.count }
    var sample: String {
        plan.items(sessions, selection: selected, installation: installation, sampleOnly: true)
            .first?.relativePath ?? "选择素材后可预览保存路径"
    }

    func pick(_ url: URL, isTarget: Bool) {
        guard !busy else { return }
        let access = ScopedDirectory(url)
        do {
            if isTarget {
                if let source { try SafeDestination.validate(source: source, destination: url) }
                targetAccess = access
                target = url
                note = ""
            } else {
                if let target { try SafeDestination.validate(source: url, destination: target) }
                sourceAccess = access
                source = url
                scan()
            }
        } catch { note = error.localizedDescription }
    }

    func scan() {
        guard !busy, let source else { return }
        assets = []
        sessions = []
        selected = []
        issues = []
        latest = nil
        let control = begin("正在扫描素材", transfer: false)
        Task {
            defer { finish() }
            do {
                let result = try await PhoneScanner.scan(source, control: control) { [weak self] n in
                    Task { @MainActor [weak self] in
                        if self?.active === control { self?.phase = "已找到 \(n) 个文件" }
                    }
                }
                assets = result.assets
                issues = result.issues
                selected = Set(assets.map(\.id))
                sessions = SessionClassifier().classify(assets: assets, gapSeconds: Double(plan.gap * 60))
                if assets.isEmpty { note = "没有找到支持的照片、RAW 或视频文件" }
            } catch { note = control.isCancelled ? "已停止扫描" : error.localizedDescription }
        }
    }

    func select(_ items: [MediaAsset], all: Bool) {
        let ids = items.map(\.id)
        if all { selected.formUnion(ids) } else { selected.subtract(ids) }
    }
    func selectAll() { select(assets, all: selected.count != assets.count) }
    func togglePause() {
        guard let active else { return }
        if paused { active.resume() } else { active.pause() }
        paused.toggle()
    }
    func stop() { active?.cancel(); paused = false; phase = "正在停止" }

    private func begin(_ label: String, transfer: Bool) -> CopyControl {
        let control = CopyControl()
        active = control
        busy = true
        copying = transfer
        paused = false
        progress = CopyProgressSnapshot()
        note = ""
        phase = label
        UIApplication.shared.isIdleTimerDisabled = true
        return control
    }
    private func finish() {
        busy = false
        copying = false
        active = nil
        paused = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func copy() {
        guard !busy, let source, let target, !selected.isEmpty else { return }
        let control = begin("准备拷贝", transfer: true)
        let settings = plan, groups = sessions, selection = selected, seed = installation
        latest = nil
        Task {
            defer { finish() }
            let engine = CopyEngine()
            let items = await Task.detached(priority: .userInitiated) {
                settings.items(groups, selection: selection, installation: seed)
            }.value
            let task = CopyTask(name: settings.project.isEmpty ? "素材导入" : settings.project,
                sourceVolumeID: source.path, sourceVolumeName: source.lastPathComponent, sourceRootURL: source,
                destinationRootURL: target, createFormatSubfolders: settings.split,
                verificationMode: settings.strict ? .strict : .sha256, maxRetryCount: 2, items: items)
            defer { engine.clearJournal(taskID: task.id, destinationRoot: target) }
            do {
                let result = try await engine.run(task: task, control: control, deduplication: DedupService(),
                    phase: { [weak self] text in
                        Task { @MainActor [weak self] in
                            guard self?.active === control else { return }
                            self?.phase = text ?? "正在拷贝与校验"
                        }
                    }, progress: { [weak self] value in
                        Task { @MainActor [weak self] in
                            guard self?.active === control else { return }
                            self?.progress = value
                        }
                    })
                let report = CopyLog(taskID: task.id, taskName: task.name, volumeName: task.sourceVolumeName,
                    destinationPath: target.path, startedAt: result.startedAt ?? task.createdAt,
                    finishedAt: result.finishedAt, items: result.items)
                history.insert(report, at: 0)
                latest = report
                reports.store(report, id: task.id) { [weak self] problem in
                    Task { @MainActor [weak self] in self?.note = "记录保存失败，\(problem)" }
                }
            } catch {
                note = control.isCancelled ? "已停止。再次选择相同文件和保存位置可核对并续拷。" : error.localizedDescription
            }
        }
    }
}
