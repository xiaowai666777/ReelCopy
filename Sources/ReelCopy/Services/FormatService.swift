//
//  FormatService.swift
//  ReelCopy（拓卡）
//
//  存储卡格式化：exFAT / FAT32 / APFS / HFS+，
//  双重确认（手输「确认格式化」）+ 危险源卷硬拦截 + diskutil eraseVolume 真实执行。
//

import Foundation

// MARK: - 文件系统选项

enum TargetFileSystem: String, CaseIterable, Identifiable, Hashable {
    case exFAT
    case fat32
    case apfs
    case macOsExtended

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .exFAT: return "exFAT（推荐，Win/mac 通用）"
        case .fat32: return "FAT32（兼容性最好，单文件≤4GB）"
        case .apfs: return "APFS（仅 macOS）"
        case .macOsExtended: return "Mac OS 扩展（HFS+）"
        }
    }

    var shortName: String {
        switch self {
        case .exFAT: return "exFAT"
        case .fat32: return "FAT32"
        case .apfs: return "APFS"
        case .macOsExtended: return "HFS+"
        }
    }

    /// 传给 diskutil eraseVolume 的文件系统名
    var diskUtilName: String {
        switch self {
        case .exFAT: return "ExFAT"
        case .fat32: return "MS-DOS FAT32"
        case .apfs: return "APFS"
        case .macOsExtended: return "JHFS+"
        }
    }

    /// 单文件大小上限（FAT32 为 4GB）
    var maxFileSizeBytes: Int64 {
        switch self {
        case .fat32: return 4 * 1024 * 1024 * 1024 - 1
        default: return Int64.max
        }
    }

    var detailText: String {
        switch self {
        case .exFAT:
            return "跨 Windows / macOS 读写，无单文件大小限制，适合大容量卡与视频素材。"
        case .fat32:
            return "几乎所有设备都能读，但单个文件不能超过 4GB，长片段素材可能写入失败。"
        case .apfs:
            return "macOS 原生文件系统，性能与可靠性最好，但 Windows 需要额外驱动才能读取。"
        case .macOsExtended:
            return "老式 macOS 文件系统，仅在需要兼容旧设备或旧系统时选用。"
        }
    }
}

// MARK: - 风险条目

struct FormatRisk: Identifiable, Hashable {
    let id = UUID()
    var title: String
    var detail: String
    var isCritical: Bool
}

// MARK: - 执行结果

struct FormatOutcome: Hashable {
    var volumeName: String
    var fileSystem: TargetFileSystem
    var deviceIdentifier: String
    var finishedAt: Date
    var commandOutput: String

    var summaryText: String {
        "「\(volumeName)」已格式化为 \(fileSystem.shortName)（\(deviceIdentifier)）"
    }
}

// MARK: - 错误

enum FormatError: LocalizedError {
    case volumeNotEligible(volumeName: String)
    case riskySourceVolume(reason: String)
    case confirmationMismatch
    case deviceUnresolved(volumeName: String)
    case diskUtilMissing
    case privilegeRequired
    case diskUtilFailed(output: String)
    case verificationFailed(detail: String)

    var errorDescription: String? {
        switch self {
        case .volumeNotEligible(let name):
            return "「\(name)」不允许格式化（系统盘或内置盘）"
        case .riskySourceVolume(let reason):
            return "已拦截：\(reason)"
        case .confirmationMismatch:
            return "确认文本不匹配，请重新输入「确认格式化」"
        case .deviceUnresolved(let name):
            return "无法确定「\(name)」的设备标识，已停止操作"
        case .diskUtilMissing:
            return "系统未找到 diskutil，无法执行格式化"
        case .privilegeRequired:
            return "格式化需要管理员权限，请在系统弹窗中完成授权后重试"
        case .diskUtilFailed(let output):
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return "格式化失败：\(trimmed.isEmpty ? "diskutil 返回非零状态" : trimmed)"
        case .verificationFailed(let detail):
            return "格式化后校验未通过：\(detail)"
        }
    }
}

// MARK: - 服务

final class FormatService: @unchecked Sendable {

    static let confirmationPhrase = "确认格式化"

    /// 挂载点必须位于该前缀下，否则视为危险源卷直接拦截
    private static let mountPrefix = "/Volumes/"
    private static let diskUtilPath = "/usr/sbin/diskutil"

    // MARK: - 风险提示

    /// 风险提示清单
    func risks(for volume: StorageVolume) -> [FormatRisk] {
        var items: [FormatRisk] = [
            FormatRisk(title: "此操作不可撤销",
                       detail: "格式化将抹掉「\(volume.name)」上的全部数据（\(ByteCountFormatter.string(fromByteCount: volume.usedCapacity, countStyle: .file))），且无法通过系统回收站恢复。",
                       isCritical: true),
            FormatRisk(title: "请先完成备份",
                       detail: "确认素材已成功拷入目标目录并完成完整性校验，再执行格式化。",
                       isCritical: true),
            FormatRisk(title: "文件系统将变更为单一卷",
                       detail: "格式化后该卡仅保留一个分区，卡内相机目录结构会被重建。",
                       isCritical: false)
        ]
        if volume.isSystemVolume || volume.isInternal {
            items.insert(FormatRisk(title: "该卷已禁止格式化",
                                    detail: "系统盘 / 内置盘始终被拦截，无法执行格式化。",
                                    isCritical: true),
                         at: 0)
        }
        return items
    }

    /// 卷是否允许格式化（不含运行期安全校验）
    func canFormat(volume: StorageVolume) -> Bool {
        volume.isFormattable
    }

    /// 校验手输确认文本
    func validateConfirmation(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines) == Self.confirmationPhrase
    }

    // MARK: - 硬拦截

    /// 危险源卷硬拦截：系统盘、内置盘、非 /Volumes 挂载、与启动盘同物理盘一律拒绝
    func safetyGuard(volume: StorageVolume) throws {
        if volume.isSystemVolume {
            throw FormatError.riskySourceVolume(reason: "「\(volume.name)」是系统卷，禁止格式化")
        }
        if volume.isInternal {
            throw FormatError.riskySourceVolume(reason: "「\(volume.name)」是内置磁盘，禁止格式化")
        }
        if !volume.isFormattable {
            throw FormatError.volumeNotEligible(volumeName: volume.name)
        }

        let path = volume.mountURL.standardizedFileURL.path
        guard path != "/", path.hasPrefix(Self.mountPrefix), path.count > Self.mountPrefix.count else {
            throw FormatError.riskySourceVolume(reason: "「\(volume.name)」挂载点 \(path) 不在 /Volumes 下，疑似系统目录")
        }
        if path.contains("/System") || path.contains("/Applications") {
            throw FormatError.riskySourceVolume(reason: "挂载点位于系统目录内，已拦截")
        }

        // 与启动盘同物理盘时无条件拒绝（整卡擦除会毁掉系统）
        guard Self.isCurrentVolume(volume),
              let bootDisk = Self.bootDiskIdentifier(),
              let targetDisk = Self.baseDiskIdentifier(Self.deviceIdentifier(for: volume) ?? volume.id) else {
            throw FormatError.riskySourceVolume(reason: "无法核对设备标识或原挂载点，请重新扫描")
        }
        if bootDisk == targetDisk {
            throw FormatError.riskySourceVolume(reason: "「\(volume.name)」与启动盘同属 \(bootDisk)，格式化会破坏系统")
        }
    }

    // MARK: - 执行

    /// 执行格式化
    /// - Parameters:
    ///   - volumeName: 格式化后的卷名，默认沿用原卷名
    @discardableResult
    func format(volume: StorageVolume,
                fileSystem: TargetFileSystem,
                confirmation: String,
                volumeName: String? = nil) async throws -> FormatOutcome {
        guard validateConfirmation(confirmation) else {
            throw FormatError.confirmationMismatch
        }
        guard FileManager.default.isExecutableFile(atPath: Self.diskUtilPath) else {
            throw FormatError.diskUtilMissing
        }

        let targetName = Self.sanitizeVolumeName(volumeName ?? volume.name)

        // 安全校验含 diskutil 查询，统一放到后台线程，避免阻塞界面
        let device = try await Task.detached(priority: .userInitiated) { [self] () throws -> String in
            try safetyGuard(volume: volume)
            guard let resolved = Self.deviceIdentifier(for: volume) else {
                throw FormatError.deviceUnresolved(volumeName: volume.name)
            }
            guard Self.isValidDeviceIdentifier(resolved), Self.isCurrentVolume(volume) else {
                throw FormatError.deviceUnresolved(volumeName: volume.name)
            }
            return resolved
        }.value

        let args = ["eraseVolume", fileSystem.diskUtilName, targetName, device]
        let output = try await Self.runDiskUtil(args)

        // 格式化后校验：等待卷重新挂载并确认文件系统类型
        let expected = Self.expectedFileSystemName(fileSystem)
        var observed: String?
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let info = Self.diskInfo(device), let mount = info["MountPoint"] as? String,
               !mount.isEmpty, info["DeviceIdentifier"] as? String == device,
               let current = Self.fileSystemType(at: mount) {
                observed = current
                if current == expected { break }
            }
        }
        if let observed, observed != expected {
            throw FormatError.verificationFailed(detail: "文件系统为 \(observed)，期望 \(expected)")
        }
        if observed == nil {
            throw FormatError.verificationFailed(detail: "命令已结束，但未能确认重新挂载后的卷，请手动检查")
        }

        return FormatOutcome(volumeName: targetName,
                             fileSystem: fileSystem,
                             deviceIdentifier: device,
                             finishedAt: Date(),
                             commandOutput: output)
    }

    // MARK: - diskutil 调用

    private static func runDiskUtil(_ args: [String]) async throws -> String {
        try await Task.detached(priority: .userInitiated) { () throws -> String in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: diskUtilPath)
            process.arguments = args

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
            } catch {
                throw FormatError.diskUtilFailed(output: error.localizedDescription)
            }

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? ""

            if process.terminationStatus != 0 {
                if output.contains("Permission denied") || output.contains("must be run as root") {
                    throw FormatError.privilegeRequired
                }
                throw FormatError.diskUtilFailed(output: output)
            }
            return output
        }.value
    }

    private static func diskInfo(_ path: String) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: diskUtilPath)
        process.arguments = ["info", "-plist", path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    /// A BSD number can be reused. Refuse stale confirmations after unplug/reinsert.
    static func isCurrentVolume(_ volume: StorageVolume) -> Bool {
        let path = volume.mountURL.standardizedFileURL.path
        guard let info = diskInfo(path), info["MountPoint"] as? String == path,
              let identifier = info["DeviceIdentifier"] as? String, isValidDeviceIdentifier(identifier),
              identifier == (volume.bsdName ?? volume.id), info["Internal"] as? Bool == false,
              let expected = volume.volumeUUID, !expected.isEmpty,
              let current = SafeDestination.volumeID(at: volume.mountURL)
        else { return false }
        return current == expected
    }

    /// 通过 diskutil info 解析 BSD 设备标识（如 disk4s1）
    static func deviceIdentifier(for volume: StorageVolume) -> String? {
        if isValidDeviceIdentifier(volume.id) {
            return volume.id
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: diskUtilPath)
        process.arguments = ["info", volume.mountURL.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return nil }

        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("Device Identifier:") else { continue }
            let value = trimmed.replacingOccurrences(of: "Device Identifier:", with: "")
                .trimmingCharacters(in: .whitespaces)
            if isValidDeviceIdentifier(value) {
                return value
            }
        }
        return nil
    }

    static func isValidDeviceIdentifier(_ value: String) -> Bool {
        guard value.hasPrefix("disk") else { return false }
        let body = value.dropFirst(4)
        guard !body.isEmpty else { return false }
        let digits = body.prefix { $0.isNumber }
        guard !digits.isEmpty else { return false }
        let rest = body.dropFirst(digits.count)
        if rest.isEmpty { return true }
        guard rest.hasPrefix("s") else { return false }
        let slice = rest.dropFirst()
        guard !slice.isEmpty else { return false }
        return slice.allSatisfy { $0.isNumber }
    }

    /// 取整盘标识（disk4s1 → disk4）
    static func baseDiskIdentifier(_ value: String) -> String? {
        guard isValidDeviceIdentifier(value) else { return nil }
        let digits = value.dropFirst(4).prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return "disk\(digits)"
    }

    /// 启动盘所在物理盘标识
    static func bootDiskIdentifier() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: diskUtilPath)
        process.arguments = ["info", "/"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("Device Identifier:") else { continue }
            let value = trimmed.replacingOccurrences(of: "Device Identifier:", with: "")
                .trimmingCharacters(in: .whitespaces)
            return baseDiskIdentifier(value)
        }
        return nil
    }

    static func sanitizeVolumeName(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|")
        var cleaned = name.components(separatedBy: illegal).joined(separator: "-")
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            cleaned = "REELCOPY"
        }
        if cleaned.count > 11 {
            // FAT32/exFAT 卷标上限 11 字符（部分实现更宽松，这里保守处理）
            cleaned = String(cleaned.prefix(11))
        }
        return cleaned
    }

    /// statfs 读取挂载点的文件系统类型名（exfat / msdos / apfs / hfs）
    static func fileSystemType(at path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let name = withUnsafePointer(to: &info.f_fstypename) { pointer -> String in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { cString in
                String(cString: cString)
            }
        }
        return name.isEmpty ? nil : name
    }

    /// 目标文件系统在 statfs 中的类型名
    static func expectedFileSystemName(_ fileSystem: TargetFileSystem) -> String {
        switch fileSystem {
        case .exFAT: return "exfat"
        case .fat32: return "msdos"
        case .apfs: return "apfs"
        case .macOsExtended: return "hfs"
        }
    }
}
