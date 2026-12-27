# ReelCopy 拓卡

**给拍摄现场用的本地素材导入工具。** 选存储卡或文件夹，按拍摄日期和时间间隔挑选素材，拷到目标位置后回读副本，核对 SHA-256 并留下逐文件记录。

这是由 [xiaowai666777/ReelCopy](https://github.com/xiaowai666777/ReelCopy) 的 `d5ae624` 扩展出的 1.1.0 本地测试版。原版说明保存在 [macOS 1.0 文档](docs/macOS-1.0.md)。这次改动、验证范围和仍需检查的项目见 [审查与测试](docs/REVIEW.md)。

## 选择版本

| 平台 | 入口 | 已验证到哪一步 |
| --- | --- | --- |
| Windows x64 | `dist/Windows/ReelCopy.exe` | 原生 WPF 单文件程序，含运行时。已在 Windows 运行并测试 |
| Android 8.0 及以上 | `dist/Android/ReelCopy-Android.apk` | 本地测试签名，已在 Android 15 模拟器通过系统目录授权、拷贝、校验、导出 |
| iPhone 和 iPad | [ReelCopy.xcodeproj](Mobile/iOS/ReelCopy.xcodeproj) | 目标系统 iOS / iPadOS 16 起。已有 SwiftUI 工程，待 Xcode 编译、签名和真机验证 |
| macOS | [Package.swift](Package.swift) 和 [build.sh](build.sh) | 保留 macOS 12 起的原生工程，已更新拷贝引擎和队列。待 Mac 原生构建和设备测试 |

可执行文件只在本地交付目录和整包中。Git 仓库与源码包保留源码、图标、文档和构建脚本。Windows 程序未做发行者签名，安卓包使用本地测试密钥。未发布到应用商店。

## 第一次导入

1. **先用可替换的样本试拷。** 选择来源和单独的目标文件夹，避免同目录或父子目录。Windows 可拖入来源文件夹。手机通过系统文件选择器授权外接存储或本机文件夹。
2. **检查分组和选择。** 默认同一天内相邻素材相隔至少两小时就新建场次。可按格式、文件名筛选，逐文件或整场选择。优先读取拍摄元数据，缺失时使用文件时间。来源显示的扫描提示也要检查。
3. **查看路径预览。** Windows 和手机提供按场次、原目录、平铺三种结构。Mac 可用命名模板设置场次目录。需要让 XMP、SRT 和主文件留在一起时，选原目录并关闭按格式分目录和文件时间前缀。Mac 可关闭格式子目录。
4. **执行并核对。** 推荐保持 SHA-256 开启。严格模式另读一次源文件。Windows 可同时指定两处目标，重要任务请使用两块独立磁盘。两份副本会分别计数。
5. **查看记录。** 同名且内容一致的文件可以跳过，内容不一致时另存编号文件。核对成功、跳过、失败和未扫描的文件数，抽查能否打开。保留原卡直到另有独立、可读取的备份。

ReelCopy 只导入识别并选中的素材。卡内的工程数据库、未识别格式、相机专用目录结构等可能没有包含在拷贝结果中。需要完整保卡时，请另外保存整卡。

## 各端细节

- **Windows** 支持双目标、最多两个无路径冲突的任务同时运行、暂停、停止、重试和断点续拷。打开下一次任务时，再次选择同一来源、目标和整理方式。项目名和路径不会自动套用。`Ctrl+O` 选来源，`Ctrl+F` 搜索，`Ctrl+A` 选择当前筛选结果，`Ctrl+Enter` 开始。右键可用系统默认应用预览。记录和续拷信息位于 `%LOCALAPPDATA%\ReelCopy`。
- **Android** 使用系统目录授权。应用未申请联网或全盘管理权限。可在应用内暂停、继续，拷贝时使用前台服务。停止后会尝试清理当前文件的临时副本，下次跳过校验一致的最终文件，未完成的单个文件重新写入。更换设备或提示来源变化后先点“重扫”。拷贝记录可导出为 TXT。
- **iPhone / iPad** 通过“文件”选文件夹，支持 Quick Look 缩略图、按场次或文件选择、暂停和分享校验记录。传输期间保持应用在前台。重新启动后需重新授权文件夹。可恢复的临时文件会先核对前缀。
- **Mac** 中断任务恢复后需主动点“重新核对并继续”。同卡任务或读写范围相交的任务会排队。目标盘上的 `.reelcopy` 用于任务记录及索引。删除场次和格式化只保留在 Mac，二者都能损失数据，此次没有执行实盘测试。

## 从源码构建

### Windows

需要 .NET 10 SDK。在项目根目录运行 PowerShell。`-TestUi` 会在当前图形会话中启动测试窗口并输出截图到 `evidence/windows`。可另加 `-LargeTest` 验证超过 4 GiB 的中断续拷，临时盘需至少 10 GiB 空闲。

```powershell
.\Windows\build.ps1 -TestUi
```

### Android

可用 Android Studio 打开 `Mobile/Android`。也可以在 Windows 使用 JDK 17、Android SDK Platform 35 与 Build Tools 35.0.0 直接构建，无需 Gradle 守护进程。设置 `JAVA_HOME`、`ANDROID_HOME` 或给脚本传入 `-Java`、`-Sdk`。

```powershell
.\Mobile\Android\build.ps1 -TestOnly
.\Mobile\Android\build.ps1
```

默认在 `Mobile/Android/build` 生成本地测试密钥。此密钥只供开发测试，不能用于公开发行。传入自己的 `-Keystore` 可单独签名。交付目录中 APK 旁的 `.idsig` 是增量安装签名文件，普通手动安装只需要 APK。

### Mac 和 iPhone

在 Mac 上解压整个源码包，选择完整 Xcode 和配套 iOS 模拟器 SDK。下面的验证脚本按顺序运行 Swift 测试、共享引擎检查、Mac 构建与本地签名校验、iPhone 模拟器编译。

```bash
bash Tools/verify-apple.sh
```

只打包 Mac 版可运行 `bash build.sh release`，产物为 `dist/ReelCopy.app`。在 Xcode 打开 `Mobile/iOS/ReelCopy.xcodeproj`，选择 `ReelCopyPhone` 方案及模拟器。真机安装需在 Signing & Capabilities 中设置开发团队及可用的 Bundle ID。项目直接引用仓库的 `Sources/ReelCopy`，移动时请保留整个目录结构。

Windows 上安装 Swift、MSVC 和 Windows SDK 后，可通过 `.\Tools\verify-shared.ps1` 检查 Swift 语法并在本机运行共享逻辑。Windows 测试使用系统 CNG，Apple 应用使用 CryptoKit。

## 文件与隐私

导出记录包含文件名、路径和摘要，分享前请检查内容。选择由云服务提供的文件夹时，后台同步由系统文件提供方控制。外接盘断开、权限丢失或应用被强制结束时可能遗留 `.partial`。先重新连接并核对任务，勿把临时文件当成成功副本。
