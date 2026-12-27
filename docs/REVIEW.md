# 拓卡 1.1.0 本地审查与测试

基线为上游 [d5ae624](https://github.com/xiaowai666777/ReelCopy/tree/d5ae624)。本次在 Windows x64 上完成代码审查、两个可运行版本、原生 iOS 工程、Mac 引擎和界面调整。原版说明中提到的 Mac 验收属于上游记录，未计入本次测试。

## 先看结论

最重要的问题是素材安全。原版直接向目标文件名写入，重试时会对目标路径执行 `removeItem`。一旦目标已有其他文件，存在丢失旧素材的风险。新版让拷贝、校验、最终命名分开进行，保留重名文件和实际落盘路径。测试覆盖了同大小但内容不同、执行期间出现同名文件、取消时不发布成片、损坏断点重拷和双目标独立校验。

**请先用样本和独立备份试用。** 本次没有接入真实相机卡或手机，没有执行格式化、清卡、真实拔盘或断电测试。Mac 与 iPhone 还需要原生构建和设备验收。

## 已处理的问题

| 风险与影响 | 处理方式 | 主要代码 |
| --- | --- | --- |
| 高 · 冲突或重试时可能改写目标素材 | 同目录创建专属临时文件。默认回读验证后才改名。重名另存，记录实际名称。Mac 关闭校验时仍检查字节长度 | [CopyEngine](../Sources/ReelCopy/Services/CopyEngine.swift)、[SafeDestination](../Sources/ReelCopy/Services/SafeDestination.swift) |
| 高 · 来源与目标嵌套、软链接、换盘后复用旧路径 | 校验目录边界、跳过符号链接或重解析点。Windows 记录系统可读的盘序列号，Mac 记录可用的卷 UUID。发现变化拒绝继续 | [Windows 路径与扫描](../Windows/ReelCopy.Core/Library.cs)、[Apple 目标检查](../Sources/ReelCopy/Services/SafeDestination.swift) |
| 高 · 已存在的半成品或过期索引被当作有效副本 | 续拷前分块比较前缀。目标同名且大小匹配时回读比对内容。Mac 并发任务各自使用目标去重索引 | [Windows 传输](../Windows/ReelCopy.Core/Transfer.cs)、[任务队列](../Sources/ReelCopy/Services/TaskQueueService.swift) |
| 高 · 失败后仍自动弹卡，排队任务或其他写入可能受影响 | 同卡、来源与目标交叉、目标路径互相包含的写入串行。失败、恢复及仍占用卡时限制自动弹出。删除和格式化前再核对卷与文件 | [任务队列](../Sources/ReelCopy/Services/TaskQueueService.swift)、[格式化](../Sources/ReelCopy/Services/FormatService.swift)、[删除预检](../Sources/ReelCopy/Services/SessionDeletionService.swift) |
| 中 · 重启后难以找回任务，校验日志缺少可复查的内容 | Mac 在 Application Support 保存未完成任务及历史，重启后手动确认续拷。各平台可查看文件摘要和去重结果 | [本地归档](../Sources/ReelCopy/Services/LocalArchive.swift)、[日志](../Sources/ReelCopy/Models/CopyLog.swift) |
| 中 · 大批量命名时反复复制集合，少量文件也会重复强制刷盘 | 选中项和任务记录建立索引，命名集合原地更新。按时间保存进度，结束时刷盘。保留相机文件名前缀，如 `_DSC0012.JPG` | [命名](../Sources/ReelCopy/Services/NamingEngine.swift)、[拷贝](../Sources/ReelCopy/Services/CopyEngine.swift) |
| 中 · 修改时间较晚的字幕和编辑记录容易归到另一场 | 识别 XMP、SRT、THM、AAE、DOP、WAV 等。按同一目录内的同名主文件对齐附属文件时间，保留 WAV 自己的时间。选择和子目录仍由用户控制 | [场次分类](../Sources/ReelCopy/Services/SessionClassifier.swift)、[安卓分组](../Mobile/Android/app/src/main/java/app/reelcopy/mobile/Media.java) |
| 中 · 手机授权范围与大文件进度 | 安卓使用系统目录权限和前台服务。混合照片和大视频时按字节计算进度，长度未知时回退到文件计数。iOS 维持外部目录访问授权 | [安卓存储](../Mobile/Android/app/src/main/java/app/reelcopy/mobile/Documents.java)、[iOS 状态](../Mobile/iOS/PhoneModel.swift) |

## 实际验证结果

| 项目 | 结果和覆盖范围 |
| --- | --- |
| Windows 核心 | **33 项通过**，其中 4 项需 `-LargeTest`。生成 4,294,967,433 字节的测试文件，写过有符号 32 位边界后取消，确认断点偏移，恢复并写过 4 GiB，再用独立文件流重算两端 SHA-256 |
| Windows 界面 | 创建 14 张带拍摄日期的测试 JPEG，刻意让修改年份不同。测试拍摄时间读取、扫描、搜索、窗口缩小、两次导入、记录和偏好存取。首次复制 14 张，第二次跳过 14 张。单文件 EXE 独立启动，检测到原生窗口并正常关闭 |
| Android 核心 | **22 项通过**，涵盖文件名、目录关系、分组、字节进度、未知长度、截断、摘要、暂停及中止。APK 已通过 v2、v3、v4 签名验证 |
| Android 设备流程 | Android 15 / API 35 自建模拟器。经系统文件选择器授权，验证场次筛选、同名不同内容另存、重复跳过、暂停后继续、取消清理、严格校验、按原目录输出、报告导出。最终 6 个样本约 760.6 MiB，首轮严格模式复制 6 个，复跑跳过 6 个。系统 `sha256sum` 与导出的 6 条结果逐一相符 |
| Apple 共用核心 | **37 项通过**，包括命名、分组、取消、校验、旧断点、冲突、任务归档和 iOS 路径计划。另一次生成 10,000 份唯一命名计划。运行环境为 Windows 上的 Swift 6.2.4，摘要使用仅供测试的 CNG 适配层 |
| Apple 工程检查 | Swift 编译器解析全部 Mac 和 iOS 源码，`plutil` 检查属性表及 Xcode 工程。核对 16 个共享文件、4 个手机文件、两套构建配置、共享 Scheme 和 1024 像素无透明通道图标。两个 Shell 脚本通过语法检查 |

体积测试使用合成二进制数据，部分模拟素材仅借用 RAW、DNG、MOV 等扩展名。相机 RAW 解码质量、所有视频容器、第三方系统缩略图扩展不在这些测试的覆盖范围内。

## 已知限制与下轮验收

1. **Apple 原生验证优先。** 在装有 Xcode 的 Mac 运行 `bash Tools/verify-apple.sh`。重点核对 SwiftUI、CryptoKit、Darwin 独占改名、沙盒目录权限、外接卡扫描、休眠恢复、签名及真机启动。Windows 语法和逻辑测试无法覆盖这些系统行为。
2. **真实介质。** 用可替换样卡分别验证 NTFS、exFAT、APFS、FAT32、读卡器断连、剩余空间不足、同盘符换卡和重新挂载。重要素材建议保存在两块独立磁盘。挂载路径、卷号和文件时间不能识别所有镜像、别名或同内容克隆。
3. **安卓文件提供方。** USB 读卡器能否显示取决于系统。提供方需要支持列目录、创建、读回和重命名。部分远程提供方可能改写文件名，且不保证本地文件系统级的独占或原子改名。提示来源变化时重新扫描。测试曾在取消后复试时触发这一保护，重扫后成功。安卓按已完成文件恢复，不提供单文件跨任务字节续拷。
4. **完整性边界。** SHA-256 验证本次读到的字节。源文件在拍摄时已损坏、尚未写完、扫描被跳过或不在支持列表内的内容，均需人工核对。并发改写相同文件夹、绕过提供方写入或异常断电可能留下临时文件。Mac 允许用户显式关闭校验。iOS 要求前台执行。
5. **交付范围。** EXE 为 x64 自包含测试构建，未做 Authenticode 签名。APK 使用本地测试密钥。没有已签名的 IPA、经公证的 Mac 应用或应用商店发布。仓库未随附明确的 LICENSE 文件，公开发行前需确认上游授权和签名安排。

重跑命令见 [构建指南](../README.md)。本机 `evidence` 目录保存测试记录及截图，交付整包的 `Preview` 目录包含选择的实测画面。
