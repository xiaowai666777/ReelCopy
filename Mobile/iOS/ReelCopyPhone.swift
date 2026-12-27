import SwiftUI
import UniformTypeIdentifiers
import QuickLookThumbnailing

private let accent = Color(red: 1, green: 0.67, blue: 0.38)
private let mint = Color(red: 0.46, green: 0.85, blue: 0.73)
private let pageColor = Color(red: 0.067, green: 0.075, blue: 0.094)
private let panel = Color(red: 0.11, green: 0.125, blue: 0.157)

@main
struct ReelCopyPhone: App {
    @StateObject private var model = PhoneModel()
    var body: some Scene {
        WindowGroup {
            NavigationStack { ImportScreen(model: model) }
                .preferredColorScheme(.dark)
                .tint(accent)
        }
    }
}

private extension View {
    func surface() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panel, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.white.opacity(0.08)))
    }
}

private struct ImportScreen: View {
    @ObservedObject var model: PhoneModel
    @State private var choosing = false
    @State private var isTarget = false
    @State private var settings = false
    @State private var confirm = false
    @State private var stopping = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(model.busy ? (model.copying ? "传输任务" : "扫描素材") : "素材导入")
                        .font(.title.bold())
                    Spacer()
                    Label("SHA-256", systemImage: "checkmark.shield.fill")
                        .font(.caption.bold()).foregroundColor(mint)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(mint.opacity(0.1), in: Capsule())
                }
                if model.busy { transfer } else { setup }
            }
            .frame(maxWidth: 600)
            .padding(18)
            .frame(maxWidth: .infinity)
        }
        .background(pageColor.ignoresSafeArea())
        .navigationTitle("ReelCopy  拓卡")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink { HistoryScreen(model: model) } label: {
                    Image(systemName: "clock.arrow.circlepath").accessibilityLabel("拷贝记录")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !model.busy { bottom }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            do {
                if let url = try result.get().first { model.pick(url, isTarget: isTarget) }
            } catch { model.note = error.localizedDescription }
        }
        .sheet(isPresented: $settings) { PlanEditor(model: model) }
        .alert("确认拷贝 \(model.selected.count) 个文件？", isPresented: $confirm) {
            Button("取消", role: .cancel) { }
            Button("开始拷贝") { model.copy() }
        } message: {
            Text("共 \(model.size)，保存到 \(model.target?.lastPathComponent ?? "")。保持应用在前台，并保持读卡器连接。")
        }
        .confirmationDialog("停止当前任务？", isPresented: $stopping, titleVisibility: .visible) {
            Button("停止任务", role: .destructive) { model.stop() }
            Button("返回", role: .cancel) { }
        }
    }

    @ViewBuilder private var setup: some View {
        if !model.note.isEmpty {
            Text(model.note).font(.subheadline).foregroundColor(accent).surface()
        }
        if let report = model.latest {
            NavigationLink { ReportScreen(report: report) } label: {
                ReportLabel(report: report).surface()
            }.buttonStyle(.plain)
        }
        VStack(spacing: 13) {
            location(false)
            Divider()
            location(true)
        }.surface()
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("整理方式").font(.headline)
                Spacer()
                Button("调整") { settings = true }
            }
            Text(model.plan.layout.rawValue + (model.plan.split ? "  ·  按格式分目录" : "") +
                (model.plan.strict ? "  ·  严格校验" : ""))
                .font(.subheadline).foregroundColor(.secondary)
            Text(model.sample).font(.caption).foregroundColor(accent).lineLimit(3)
        }.surface()
        if model.sessions.isEmpty {
            Text("选择「文件」中的文件夹、存储卡或外接硬盘。支持照片、RAW、视频和附属文件，拷贝时保留原件。")
                .font(.subheadline).foregroundColor(.secondary)
        } else {
            HStack {
                Text("拍摄场次  \(model.sessions.count)").font(.headline)
                Spacer()
                Button(model.selected.count == model.count ? "取消全选" : "全选") { model.selectAll() }
            }.padding(.top, 6)
            LazyVStack(spacing: 10) {
                ForEach(model.sessions) { session in
                    SessionRow(model: model, session: session)
                }
            }
            Button("重新扫描") { model.scan() }.font(.subheadline)
        }
        if !model.issues.isEmpty {
            DisclosureGroup("查看 \(model.issues.count) 条扫描提示") {
                ForEach(Array(model.issues.prefix(50).enumerated()), id: \.offset) { _, message in
                    Text(message).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.surface()
        }
    }

    private func choose(_ target: Bool) { isTarget = target; choosing = true }
    private func location(_ destination: Bool) -> some View {
        let url = destination ? model.target : model.source
        let color = destination ? mint : accent
        return Button { choose(destination) } label: {
            HStack(spacing: 14) {
                Image(systemName: destination ? "externaldrive.fill" : "sdcard.fill")
                    .font(.title3).foregroundColor(color).frame(width: 42, height: 42)
                    .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(destination ? "保存位置" : "素材来源").font(.caption).foregroundColor(.secondary)
                    Text(url?.lastPathComponent ?? (destination ? "选择目标文件夹" : "选择存储卡或文件夹"))
                        .font(.body.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var bottom: some View {
        let needsSource = model.count == 0
        let needsTarget = model.target == nil
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(needsSource ? "等待选择素材" : "已选 \(model.selected.count)  ·  \(model.size)")
                    .font(.subheadline.bold())
                Text("同名冲突自动编号").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button {
                if needsSource { choose(false) }
                else if needsTarget { choose(true) }
                else { confirm = true }
            } label: {
                Text(needsSource ? "选择来源" : needsTarget ? "选择目标" : "开始拷贝")
                    .font(.headline).foregroundColor(.black).padding(.horizontal, 8).padding(.vertical, 5)
            }.buttonStyle(.borderedProminent).disabled(!needsSource && !needsTarget && model.selected.isEmpty)
        }.padding(16).background(panel)
    }

    private var transfer: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.paused ? "已暂停" : model.phase).font(.headline)
            if model.copying && model.progress.totalItems > 0 {
                Text(model.progress.currentFileName).lineLimit(2)
                ProgressView(value: model.progress.fraction)
                HStack {
                    Text(model.progress.progressText)
                    Spacer()
                    Text(model.progress.speedText)
                }.font(.caption.monospacedDigit()).foregroundColor(.secondary)
            } else { ProgressView() }
            Text("请保持应用在前台，并保持设备连接。").font(.subheadline).foregroundColor(.secondary)
            HStack {
                if model.copying {
                    Button(model.paused ? "继续" : "暂停") { model.togglePause() }.buttonStyle(.bordered)
                }
                Button("停止", role: .destructive) { stopping = true }.buttonStyle(.bordered)
            }
        }.surface()
    }
}

private struct PlanEditor: View {
    @ObservedObject var model: PhoneModel
    @Environment(\.dismiss) var dismiss
    @State private var draft: PhonePlan
    @MainActor init(model: PhoneModel) {
        self.model = model
        _draft = State(initialValue: model.plan)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("保存结构") {
                    TextField("项目名称（可选）", text: $draft.project)
                    Picker("整理方式", selection: $draft.layout) {
                        ForEach(PhonePlan.Layout.allCases) { option in Text(option.rawValue).tag(option) }
                    }.pickerStyle(.segmented)
                    Picker("场次间隔", selection: $draft.gap) {
                        Text("30 分钟").tag(30)
                        Text("2 小时").tag(120)
                        Text("按天").tag(1440)
                    }
                    Toggle("按格式建立子文件夹", isOn: $draft.split)
                    Toggle("文件名前加拍摄时间", isOn: $draft.prefix)
                }
                Section {
                    Toggle("严格模式", isOn: $draft.strict)
                } footer: {
                    Text("始终回读目标并核对 SHA-256。严格模式会额外重读源文件。调整间隔会重新计算场次并重置场次名称。")
                }
            }
            .navigationTitle("整理方式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { draft.project = NamingEngine().sanitize(draft.project); model.plan = draft; dismiss() }
                }
            }
        }
    }
}

private struct SessionRow: View {
    @ObservedObject var model: PhoneModel
    let session: ShootingSession

    var body: some View {
        let count = session.assets.filter { model.selected.contains($0.id) }.count
        let full = count == session.assets.count
        HStack(spacing: 10) {
            Button { model.select(session.assets, all: !full) } label: {
                Image(systemName: full ? "checkmark.circle.fill" : (count > 0 ? "minus.circle.fill" : "circle"))
                    .font(.title2).frame(minWidth: 34, minHeight: 40)
            }.accessibilityLabel("勾选整场")
            NavigationLink {
                SessionScreen(model: model, sessionID: session.id)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(session.name)   \(session.formattedDate)").font(.subheadline.bold())
                        Text("\(session.timeRangeText)   ·   已选 \(count) / \(session.assets.count)")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.surface()
    }
}

private struct SessionScreen: View {
    @ObservedObject var model: PhoneModel
    let sessionID: UUID
    @State private var filter: MediaKind?
    @State private var title = ""
    @State private var search = ""

    var body: some View {
        if let group = model.sessions.first(where: { $0.id == sessionID }) {
            let files = group.assets.filter { (filter == nil || $0.kind == filter) &&
                (search.isEmpty || $0.fileName.localizedCaseInsensitiveContains(search)) }
            List {
                Section {
                    TextField("场次名称", text: $title)
                    Picker("格式", selection: $filter) {
                        Text("全部").tag(Optional<MediaKind>.none)
                        ForEach(MediaKind.allCases) { kind in Text(kind.displayName).tag(Optional(kind)) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Button("全选当前") { model.select(files, all: true) }
                        Spacer()
                        Button("清空当前") { model.select(files, all: false) }
                    }.buttonStyle(.borderless)
                }
                ForEach(files) { asset in
                    let on = model.selected.contains(asset.id)
                    Button { model.select([asset], all: !on) } label: {
                        HStack {
                            Thumbnail(asset: asset)
                            VStack(alignment: .leading) {
                                Text(asset.fileName).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle)
                                Text("\(asset.captureTimeText)   ·   \(asset.formattedFileSize)")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundColor(accent)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .navigationTitle(group.formattedDate)
            .searchable(text: $search, prompt: "搜索文件名")
            .onAppear { title = group.name }
            .onDisappear {
                let name = NamingEngine().sanitize(title)
                if !name.isEmpty, let index = model.sessions.firstIndex(where: { $0.id == sessionID }) {
                    model.sessions[index].name = name
                }
            }
        }
    }
}

private struct Thumbnail: View {
    let asset: MediaAsset
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.07))
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: asset.kind.symbolName).foregroundColor(.secondary) }
        }
        .frame(width: 64, height: 50).clipShape(RoundedRectangle(cornerRadius: 7))
        .task(id: asset.id) {
            let request = QLThumbnailGenerator.Request(fileAt: asset.url, size: CGSize(width: 100, height: 80),
                                                        scale: 2, representationTypes: .thumbnail)
            let thumb = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            if !Task.isCancelled { image = thumb?.uiImage }
        }
    }
}

private struct ReportLabel: View {
    let report: CopyLog
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(report.failedCount == 0 ? "校验完成" : "有文件未完成")
                .font(.headline).foregroundColor(report.failedCount == 0 ? mint : accent)
            Text("新拷贝 \(report.copiedCount)   ·   跳过 \(report.skippedCount)   ·   失败 \(report.failedCount)")
                .font(.subheadline)
            Text(report.startedAt, style: .date).font(.caption).foregroundColor(.secondary)
        }
    }
}

private struct HistoryScreen: View {
    @ObservedObject var model: PhoneModel
    var body: some View {
        List {
            if model.history.isEmpty { Text("暂无拷贝记录").foregroundColor(.secondary) }
            ForEach(model.history) { report in
                NavigationLink { ReportScreen(report: report) } label: { ReportLabel(report: report) }
            }
        }.navigationTitle("拷贝记录")
    }
}

private struct ReportScreen: View {
    let report: CopyLog
    var body: some View {
        List {
            ReportLabel(report: report)
            ForEach(report.items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.relativePath).font(.subheadline.bold())
                    Text(item.statusDetail).foregroundColor(item.status == .failed ? accent : mint)
                    if let hash = item.destinationHash {
                        Text(hash).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("校验明细")
        .toolbar { ShareLink(item: report.exportText()) }
    }
}
