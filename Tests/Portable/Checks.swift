import Foundation
#if canImport(ReelCopy)
@testable import ReelCopy
#endif

enum MediaChecks {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ReelCopy-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("A001", isDirectory: true)
        let dest = root.appendingPathComponent("Export", isDirectory: true)
        let second = root.appendingPathComponent("Export2", isDirectory: true)
        for url in [source,dest,second] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }

        var count = 0
        func check(_ condition: Bool, _ text: String) throws {
            guard condition else { throw Failure(description: text) }
            count += 1
            print("ok \(count) \(text)")
        }
        let data = Data((0..<270_001).map { UInt8(truncatingIfNeeded: $0) })
        let file = source.appendingPathComponent("A001.mov")
        let existing = dest.appendingPathComponent("A001.mov")
        try data.write(to: file)
        let sha = HashService.sha256Hex(of: data)
        try check(HashService.sha256Hex(of: Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "known SHA-256 digest")
        let engine = CopyEngine(chunkSize: 65536)
        let item = CopyItemRecord(sourceURL: file, relativePath: file.lastPathComponent, fileName: file.lastPathComponent, kind: .video, fileSize: Int64(data.count))
        let task = CopyTask(name: "test", sourceVolumeID: "card", sourceVolumeName: "Card", sourceRootURL: source,
                            destinationRootURL: dest, verificationMode: .strict, maxRetryCount: 0, items: [item])
        let settings = try JSONDecoder().decode(CopyTask.self, from: JSONEncoder().encode(task))
        try check(settings.items[0].id == item.id, "stable persisted item ID")
        try check(SafeDestination.contains(source, file) && !SafeDestination.contains(dest, second), "component-aware containment")
        for invalid in ["../invalid", "A/../invalid", "/bad", "a//b", "."] {
            try check((try? SafeDestination.child(root: dest, relative: invalid)) == nil,"reject \(invalid)")
        }
        try check((try? SafeDestination.validate(source: source, destination: source.appendingPathComponent("other"))) == nil, "reject recursive target")
        #if canImport(Darwin)
        let link = dest.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        try check((try? SafeDestination.child(root: dest, relative: "link/file.mov")) == nil,"reject symlink escape")
        #endif
        let keep = Data(repeating: 91, count: data.count)
        try keep.write(to: existing)
        let first = try await engine.run(task: task, deduplication: DedupService())
        try check(first.completedItems == 1 && first.status == .completed, "copy completed: \(first.items[0].lastError ?? "")")
        let published = try require(first.items.first?.destinationURL)
        try check(published.lastPathComponent == "A001_2.mov" && first.items[0].relativePath == "A001_2.mov", "actual collision name logged")
        try check(try Data(contentsOf: existing) == keep, "existing file preserved")
        try check(try Data(contentsOf: published) == data, "byte comparison")
        try check(first.items[0].sourceHash == sha && first.items[0].destinationHash == sha, "strict verification")
        let repeatTask = try await engine.run(task: task, deduplication: DedupService())
        try check(repeatTask.skippedItems == 1 && repeatTask.items[0].destinationURL?.lastPathComponent == published.lastPathComponent, "repeat finds numbered duplicate")
        var task2 = task
        task2.destinationRootURL = second
        let other = try await engine.run(task: task2, deduplication: DedupService())
        try check(other.completedItems == 1 && other.skippedItems == 0, "second target independent")
        let cancelled = CopyControl()
        let part = dest.appendingPathComponent("interrupted.mov")
        var cancelledOK = false
        do {
            _ = try await engine.copyItem(item, to: part, control: cancelled, progress: { _ in cancelled.cancel() })
        } catch CopyEngineError.cancelled { cancelledOK = true }
        let stage = SafeDestination.stage(for: part, itemID: item.id)
        let offset = try require(SafeDestination.regularSize(stage))
        try check(cancelledOK && offset > 0 && offset < item.fileSize && !fm.fileExists(atPath: part.path), "cancel publishes no partial media")
        let done = try await engine.copyItem(item, to: part, startOffset: offset)
        try check(done.hashMatched == true && !fm.fileExists(atPath: stage.path), "verified byte resume")
        try keep.prefix(65536).write(to: stage)
        let reset = dest.appendingPathComponent("repaired.mov")
        let repaired = try await engine.copyItem(item, to: reset, verificationMode: .off, startOffset: 65536)
        try check(repaired.status == .completed && repaired.sourceHash == nil,"resume with optional verification off")
        try check(try Data(contentsOf: reset) == data, "damaged prefix is not trusted")
        let during = dest.appendingPathComponent("arrived.mov")
        let race = try await engine.copyItem(item, to: during, progress: { progress in
            if case .verifying = progress.phase { try? keep.write(to: during, options: .withoutOverwriting) }
        })
        try check(race.status == .completed && race.destinationURL != during, "concurrent collision")
        try check(try Data(contentsOf: during) == keep, "concurrent file survives")
        let abort = CopyControl()
        let interrupted = dest.appendingPathComponent("verify.mov")
        do {
            _ = try await engine.copyItem(item, to: interrupted, control: abort, progress: { p in
                if case .verifying = p.phase { abort.cancel() }
            })
        } catch CopyEngineError.cancelled { }
        try check(!fm.fileExists(atPath: interrupted.path), "cancel during verification")
        try check(try Data(contentsOf: file) == data, "source unchanged")
        let wrong = try await engine.copyItem(item, to: file)
        try check(wrong.status == .failed, "direct self-copy rejected")
        let assets = [0, 1800, 9600].enumerated().map { i, delta in
            MediaAsset(url: source.appendingPathComponent("\(i).mov"), kind: .video, fileSize: 1,
                       captureDate: Date(timeIntervalSince1970: TimeInterval(1_706_781_600+delta)))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        try check(SessionClassifier(calendar: calendar).classify(assets: assets, gapSeconds: 7200).count == 2, "time-gap grouping")
        try check(MediaKind.kind(for: URL(fileURLWithPath: "video.WEBM")) == .video, "WebM support")
        var changed = task
        changed.items[0].sourceModifiedAt = Date(timeIntervalSince1970: 42)
        let stale = try await engine.run(task: changed, deduplication: DedupService())
        try check(stale.status == .failed && stale.skippedItems == 0, "same-size stale source blocked before dedup")
        let cam = MediaAsset(url: source.appendingPathComponent("_DSC0012.JPG"), kind: .image,
                             fileSize: 42, captureDate: assets[0].captureDate, sourceFolder: "DCIM/100")
        let otherCam = MediaAsset(url: second.appendingPathComponent("_DSC0012.JPG"), kind: .image,
                                  fileSize: 42, captureDate: assets[0].captureDate, sourceFolder: "DCIM/101")
        let session = ShootingSession(date: cam.captureDate, name: "拍摄场次", assets: [cam, otherCam, cam])
        let naming = NamingEngine()
        let plan = naming.makePlan(assets: [cam,otherCam], sessions: [session], rule: .defaultRule(), volumeName: "card")
        try check(plan.count == 2 && plan[0].fileName == "_DSC0012.JPG" &&
                  plan[1].fileName == "_DSC0012_1.JPG", "preserve camera prefix, stable collision and unique source")
        try check(naming.sanitize(String(repeating: "摄影", count: 120)).utf8.count <= 240, "folder byte budget")
        let batch = (0..<10_000).map { i in
            MediaAsset(url: source.appendingPathComponent("C\(i).JPG"), kind: .image, fileSize: 1,
                       captureDate: cam.captureDate.addingTimeInterval(TimeInterval(i)))
        }
        let start = Date()
        let largePlan = naming.makePlan(assets: batch, sessions: [], rule: .defaultRule(), volumeName: "test")
        try check(Set(largePlan.map(\.relativePath)).count == 10_000, "10,000 unique plans in \(Date().timeIntervalSince(start))s")
        var related = [cam, MediaAsset(url: source.appendingPathComponent("_DSC0012.JPG.xmp"), kind: .sidecar,
                                             fileSize: 10, captureDate: Date()),
                       MediaAsset(url: second.appendingPathComponent("_DSC0012.srt"), kind: .sidecar, fileSize: 10,
                                  captureDate: Date())]
        SessionClassifier.alignSidecars(&related)
        try check(MediaKind.kind(forExtension: "SRT") == .sidecar && related[1].captureDate == cam.captureDate &&
                  related[2].captureDateSource == .fileModification, "sidecar grouping respects folder and nested extension")
        let archive = LocalArchive<CopyTask>("History", base: root)
        func readArchive() async -> [CopyTask] {
            await withCheckedContinuation { continuation in
                archive.load { continuation.resume(returning: $0) }
            }
        }
        archive.store(changed, id: changed.id) { reason in print(reason) }
        let recovered = await readArchive()
        try check(recovered.count == 1 && recovered[0].items[0].id == item.id &&
                  recovered[0].items[0].sourceModifiedAt == changed.items[0].sourceModifiedAt, "recovery from local JSON")
        let unrelated = root.appendingPathComponent("ReelCopy/History/notes.json")
        try keep.write(to: unrelated)
        archive.clear()
        let cleared = await readArchive()
        try check(cleared.isEmpty && fm.fileExists(atPath: unrelated.path), "clear only app-owned reports")
        #if os(Windows) || PHONE_PLAN_TESTS
        var phone = PhonePlan()
        phone.layout = .original
        phone.split = false
        let ordered = ShootingSession(date: cam.captureDate, name: "原始", assets: [cam, otherCam])
        let a = phone.items([ordered], selection: [cam.id], installation: "A")
        try check(a.count == 1 && a.first?.relativePath == "DCIM/100/_DSC0012.JPG", "phone selection and source structure")
        let b = phone.items([ordered], selection: [cam.id], installation: "A", sampleOnly: true)
        let c = phone.items([ordered], selection: [cam.id], installation: "B")
        try check(a[0].id == b[0].id && a[0].id != c[0].id, "phone stable staging ID and installation isolation")
        phone.layout = .flat
        phone.project = "Film/01"
        let d = phone.items([ordered], selection: [cam.id,otherCam.id], installation: "A")
        try check(d.count == 2 && d[1].relativePath == "Film-01/_DSC0012_2.JPG", "phone flat collision")
        #endif
        print("Passed \(count) Swift checks")
    }
    static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure(description: "expected a value") }
        return value
    }
}
