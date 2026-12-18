# Windows 移植实现说明（已合并到 main，v0.4.0 提供安装包）

> 一句话结论：`windows-port` 分支已合并进 `main`，是一套**可编译、Core 离线单测通过、能由 Windows CI 打出 self-contained exe、执行 CLI 自检并生成 Inno Setup 安装器**的独立 C#/.NET 8 实现（Core + WPF Windows 应用 + xUnit 测试）。WGC 采集、Media Foundation MP4、WinRT 系统语音、Windows Hello、全形状桌面批注、托盘/热键/单实例/开机启动等已补齐到“有真实代码 + CI 编译 + 可测部分有单测/自检”；`v0.4.0` Release 已追加 Windows 安装包与便携 zip（原有 macOS 资产未改动）。**没有在真实 Windows 桌面上做 GUI、键鼠、录屏、语音硬件与多屏 DPI 实机验证**，不能称为“全功能已验证”。

- 分支：`main`（原开发分支 `windows-port` 保留，代码已全部合并）
- 安装包：`SkydiveRE-0.4.0-Windows-x64-Setup.exe`（Inno Setup）+ `SkydiveRE-0.4.0-Windows-x64-Portable.zip`（见 [v0.4.0 Release](https://github.com/Junkrat9527/skydive-re/releases/tag/v0.4.0)）
- CI 工作流：`.github/workflows/windows-ci.yml`（`runs-on: windows-latest`，含安装器构建与 tag 自动上传）
- 最近一次完整验证记录见第 4 节（提交 hash、Actions run URL、制品大小与 hash 以最新 `main` run 为准）。
- 本文档区分四类状态：**[已实现且 CI 编译]**、**[已单测/CLI 自检覆盖]**、**[仅编译未真机验证]**、**[仍简化或未做]**。

## 1. 技术选型与 clean-room 说明

- **为什么不是 WinUI 3**：WPF（.NET 8，`net8.0-windows10.0.19041.0`）构建链在 Windows runner 上确定、不依赖 Windows App SDK / MSIX 打包；因此本分支采用 **WPF + .NET 8 深色样式**，并保留 WinForms `NotifyIcon` 仅用于系统托盘。WinRT API（WGC / SpeechRecognizer / SpeechSynthesizer / UserConsentVerifier）通过 `net8.0-windows10.0.19041.0` 内置投影直接调用，无需额外 WinRT 包。
- **clean-room**：Windows 侧代码、XAML/控件样式、图标均为独立实现；没有复制 Skydive 官方、ChatGPT 或 macOS 版应用的界面素材、图标或二进制。`Assets/skydive.ico` 为自绘脚本生成。
- **脱敏**：公开配置全部来自设置页或用户本机配置；代码和文档不含真实模型厂商/型号、内网地址、个人路径、公司项目名、真实 Key、邮箱或账号。API Key 使用 Windows DPAPI（`ProtectedData`，CurrentUser 范围）加密落盘；日志、审计、异常与 Windows Hello 提示走脱敏函数。
- **不改 macOS**：未修改 `Sources/`、macOS 测试、签名脚本与现有 `v0.4.0` Release 的 macOS 资产；Windows 代码、安装器配置、Windows CI workflow 与文档均已合并在 `main`，Release 只追加 Windows 资产。

## 2. 代码结构

```text
windows/
├── SkydiveRE.Windows.sln
├── Directory.Build.props              # C# latest / nullable / implicit usings
├── src/SkydiveRE.Core/                # 跨平台 net8.0 纯逻辑库
│   ├── Models.cs / ActionParser.cs / LineCommandParser.cs / StreamingCommands.cs
│   ├── Config.cs / Settings.cs        # 配置优先级、校验、Key 脱敏、设置读写
│   ├── PromptContext.cs / ModelClient.cs
│   ├── Safety.cs / ActionSafetyReviewer.cs
│   ├── TaskData.cs / Workspace.cs / ASR.cs / Speech.cs
│   ├── FrameAnalysis.cs / TaskEngine.cs
│   └── WindowsParity.cs               # 录制规格/策略、NV12、坐标几何、变化检测、热键解析、系统语音策略、Hello 策略、权限链接
├── src/SkydiveRE.Windows/             # Windows WPF 应用（x64，PerMonitorV2）
│   ├── Program.cs                     # 单实例 Mutex + 激活事件、--selftest、全局 Dup 排除自身窗口、审批接线
│   ├── SelfTest.cs                    # CLI 自检（不抓屏/不弹权限窗）
│   ├── MainWindow.cs / HubWindow.cs / SettingsWindow.cs / PermissionsWindow.cs
│   ├── OverlayWindow.cs               # 透明置顶点击穿透批注层（全形状 Stroke，物理/DIP 动态映射）
│   ├── ApprovalDialog.cs              # 高风险确认 + 可选 Windows Hello + 失败回退普通确认
│   ├── TrayService.cs / Ui.cs
│   ├── Services/AppServices.cs / Services/VoiceService.cs
│   ├── Native/Win32.cs
│   ├── Native/WgcCaptureService.cs    # Windows.Graphics.Capture + D3D11 staging + 变化检测
│   ├── Native/ScreenCaptureService.cs # WGC 优先 + GDI BitBlt 回退、原始 BGRA 供录制、JPEG/指纹
│   ├── Native/Mp4SinkWriter.cs        # Media Foundation Sink Writer（H.264/HEVC + AAC）
│   ├── Native/AudioRecorder.cs        # WASAPI/WaveIn 麦克风+回环、实时队列、ScreenRecorder（MP4 主链路 / AVI+WAV 回退）
│   ├── Native/WinRtSpeech.cs          # SpeechRecognizer/SpeechSynthesizer 封装
│   ├── Native/WindowsHelloService.cs  # UserConsentVerifier
│   ├── Native/StartupRegistration.cs  # HKCU Run 开机启动
│   ├── Native/InputSimulator.cs / AccessibilityService.cs / Win32HookService.cs
│   ├── Native/DesktopPlatform.cs / DpapiSecretProtector.cs
│   └── Assets/skydive.ico
├── installer/SkydiveRE.iss            # Inno Setup 安装器配置（开始菜单/桌面快捷方式/卸载/图标）
└── tests/SkydiveRE.Core.Tests/        # xUnit 58 项离线单元测试
```

## 3. 功能对齐审计（对照 macOS 版）

### 3.1 已实现且已单测/自检覆盖

| 能力 | 实现与测试 |
|---|---|
| 动作解析/流式执行/模型客户端 | 行命令 DSL + 旧 JSON 兼容、SSE 分片/CRLF/DONE、截断不执行未完成尾行、超时/重试/取消、Base URL 校验；xUnit 覆盖。 |
| 任务循环与上下文 | 多轮滚动上下文、稳定系统提示词、步数上限/不限、暂停/恢复/停止、检查点恢复、FIFO 引导队列；xUnit 覆盖。 |
| 安全门/复核 | 动作上限、屏幕边界（含负坐标）、危险组合键、受保护前台/密码框/安全桌面/提权窗口阻断；累积文本与修饰键复核；模型复核只可升级阻断；xUnit 覆盖。 |
| 工作区/密钥/笔记 | 设置、历史、Markdown 笔记、反馈、审计、连接日志、检查点、Ink 库；API Key DPAPI 加密、留空保留、显式清除、脱敏；xUnit + CLI 自检 `security.dpapi`。 |
| 录制纯逻辑 | 分辨率/码率/文件路径/会话目录/分段判断、HEVC 回退策略、NV12 转换（xUnit + CLI 自检 `core.recordingplan` / `core.nv12`）；64 位坐标几何与 DPI 换算、帧变化检测器（xUnit）；热键格式/解析（xUnit + `core.hotkey`）。 |
| 系统语音策略与 Hello 策略 | WinRT 优先/SAPI 回退选择、SSML 构造与语速音量映射、中文缺失提示、Hello 可用性/结果映射与回退文案（xUnit）。 |
| MP4 封装 | Media Foundation Sink Writer：H.264/HEVC 视频（NV12 输入、码率随质量/分辨率/编码器计算）、AAC 音轨（16kHz 单声道 PCM 输入在线升采样为 48kHz 双声道以匹配 AAC 编码器；单轨混音或双音轨）；HEVC 初始化失败自动尝试 H.264 并带中文回退消息；CLI 自检 `record.mp4.h264_aac`、`record.mp4.hevc_or_fallback` 在 CI Windows runner 上实际写出临时 MP4 并检查文件非空（**CI 结果为准**）。 |
| 离线测试 | **58 项 xUnit**：含上述所有 Core 逻辑、安全门/复核、ASR 协议/VAD/WAV、SSE、检查点、笔记路径穿越、设置读写、Windows 新纯逻辑。 |

### 3.2 已实现且 CI 编译，但仅部分自检、未实机验证

| 能力 | 实现与诚实限制 |
|---|---|
| 屏幕采集 | 默认优先 **Windows.Graphics.Capture（WGC）**：`GraphicsCaptureItem.CreateForMonitor`、D3D11 WinRT 设备、`Direct3D11CaptureFramePool.CreateFreeThreaded`、staging 拷贝、最新帧缓存、帧变化检测/指纹；初始化失败、受保护内容、锁定桌面、强制 GDI 时回退 **GDI BitBlt**，并在界面与连接日志给中文原因。录制使用 `TryCaptureBgra` 原始 BGRA 路径。**未实测**：连续帧率/延迟、HDR、受保护窗口、多屏混合 DPI、负坐标实际映射、自身窗口排除（`SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)`）。WGC 支持性仅在 CLI 自检里探测，不做抓屏。 |
| 多显示器与坐标 | 显示器物理像素枚举、虚拟桌面 bounds、Overlay 用 `GetWindowRect` 与 `ActualWidth/Height` 动态换算物理↔DIP，支持负坐标；Core 几何单测覆盖。**未实测**混合 DPI 下 WPF overlay 偏移。 |
| 录制运行时 | `ScreenRecorder` 每段抓原始帧→缩放→NV12→`Mp4SinkWriter`；按帧率计时写入；WASAPI/WaveIn 麦克风 + 系统回环写入实时队列，音频泵每 50ms 混音/分轨写 AAC；分段按设置轮转；分辨率变化另起一段；HEVC 缺失回退 H.264；**MP4 初始化/写入/封装失败会删除半成品并明确改为 MJPEG AVI + 并排 WAV**，界面与状态栏不假报 MP4。设置项覆盖分辨率/帧率/质量（码率）/编码器/音频模式/混音/分段/目录与打开文件夹。**未实测**：真实音画同步、长时录制、设备热插拔、HEVC 硬件编码、AAC 48k 升采样听感；MP4 仅由 CI CLI 自检做 10 帧短写入验证。 |
| 系统语音识别 | 优先 WinRT `SpeechRecognizer`（按偏好/系统语言选语言，`SpeechRecognitionTopicConstraint(Dictation)` + `ContinuousRecognitionSession`）；初始化/编译约束/启动失败回退 SAPI `System.Speech.Recognition`；无语音包给中文提示。中文/流式 WebSocket/整段 HTTP ASR 保留，WASAPI/WaveIn 实时采集接入。设置页显示 WinRT/SAPI 可用性与检查按钮。**未实测**：未打包桌面应用下 WinRT 麦克风权限与真实识别效果。 |
| 系统语音合成 | 优先 WinRT `SpeechSynthesizer`（选中文音色、SSML 语速/语言、合成后 NAudio 播放、停止/打断）；不可用回退 SAPI（语速/音量映射）；设置页合并 WinRT+SAPI 音色、朗读测试/停止朗读；托盘可停朗读。**未实测**真实声音输出与打断延迟。 |
| Windows Hello 确认 | 设置项“高风险确认时提供 Windows Hello 验证”；`UserConsentVerifier` 可用性检查与验证；仅作为附加确认方式（可点击 Hello 或普通“允许本次动作”），失败/取消/设备不支持/未配置/被策略禁用/异常均回退普通确认；审批仍受倒计时、Esc 拒绝、取消令牌约束；审计记录验证方式与脱敏摘要。**未实测**真实 PIN/指纹弹窗与桌面会话表现。 |
| 桌面批注/Ink | 透明置顶、点击穿透、工具栏可交互；钢笔/荧光/橡皮/撤销/重做/清空，模型下发的矩形/椭圆/箭头/文字/高亮/聚光/编号/路径/遮罩等统一进入 `Stroke` 模型（撤销/重做/擦除覆盖模型标注）；保存到 Ink 库（v2 序列化）；菜单/托盘/按钮入口；自动淡出；全虚拟桌面覆盖（含负坐标）与物理/DIP 动态映射。**未实测**多屏/混合 DPI 下的笔迹位置、点击穿透与淡出。 |
| 快捷键/托盘/单实例/启动 | `RegisterHotKey` 可配置启动器/停止快捷键（默认 Ctrl+Alt+Space / Ctrl+Alt+Q），保存时校验并中文报错；低级钩子 Ctrl+Shift 按住说话、双击 Esc 急停；托盘菜单显示状态（就绪/录制/语音/朗读、采集后端）、动态录制/批注项、停止朗读/急停；命名 Mutex 单实例 + 命名事件激活已有窗口；HKCU Run 开机启动（设置页可关，仅当前用户）。**未实测**系统热键冲突、托盘实际显示、多用户会话。 |
| 界面 parity | 主胶囊、Launcher（Ink 库/停止朗读/急停/历史/笔记/反馈/连接日志/权限）、设置窗口（中文、可滚动、固定底部保存/取消栏、模型/ASR/采集/输入/安全复核/Hello/语音/录制/快捷键/笔记上下文/高级/开机启动）、权限与 Onboarding（动态能力状态、全量系统设置链接）、安全审批弹窗。按钮均接真实逻辑，无假成功提示。**未实测** WPF 布局/字体/高对比度/小屏。 |
| 权限边界 | 继续遵守受保护前台、安全桌面、UAC、密码框、锁屏阻断；不绕 UAC/Defender/策略；不采集密码框内容；不修改系统安全设置；Windows Hello 仅为附加确认。 |

### 3.3 仍简化或未做

1. **无真实 Windows 实机验证**：本机 macOS 只能交叉编译 WPF，不能运行；CI 只做构建、Core 单测、发布与 CLI 自检（DPAPI、MP4 短写、WGC/WinRT/Hello 可用性探测），不启动 GUI、不抓屏、不注键鼠、不弹 Hello/权限窗。
2. **WinRT 识别在未打包桌面应用中的权限/激活**：实现走公开 API，已验证可编译；桌面非打包进程的实际麦克风授权与 `SpeechRecognizer` 可用性需实机确认（失败会回退 SAPI 并给中文提示）。
3. **WGC 细节**：多屏混合 DPI、负坐标、HDR、受保护内容切换、最小化/锁屏恢复、帧率上限与自身窗口排除未实测；WGC 单帧失败冷却 15 秒后继续回退 GDI。
4. **录制**：MP4 音频固定输出 48kHz 双声道 AAC、视频 NV12 软件/硬件变换由系统 Sink Writer 决定；未做可变帧率、字幕/水印、暂停录制、设备切换无缝续录；AVI 回退仍为 MJPEG + 并排 WAV；未实测长时录制与音画同步。
5. **输入/钩子/UIA**：SendInput 的 IME 组合态、多键盘布局、UIPI 提权窗口、低级钩子超时/杀软拦截、UIA 虚拟化列表/跨进程超时未实测。
6. **Overlay 混合 DPI**：物理↔DIP 为基于窗口矩形与 DIP 尺寸的动态换算，单 DPI 准确，混合 DPI 下多屏偏移仍可能为近似，需实机校准。
7. **安装与分发**：已提供 Inno Setup 安装器（`SkydiveRE-0.4.0-Windows-x64-Setup.exe`，开始菜单/桌面快捷方式、卸载信息、应用图标；卸载不删除 `%APPDATA%\SkydiveRE` 与 `%LOCALAPPDATA%\SkydiveRE` 用户数据）与便携 zip。仍无 MSIX、无 Authenticode 签名、无 SmartScreen 信誉/自动更新。
8. **托盘/通知**：无 Toast 通知、无任务栏缩略图工具栏按钮；托盘菜单仅基础项。
9. **ASR 流式 WebSocket**：仍为项目自定义 JSON 协议，与具体服务端兼容性取决于实现；失败回退整段 HTTP 未实机测。
10. **暂停粒度**：步骤边界暂停，已在执行中的单次注入动作不会中途撤销；取消延迟依赖网络/等待取消响应。

## 4. 本地与 CI 验证结果

### 4.1 本机（macOS arm64）

- 本机安装 .NET 8 SDK（`~/.dotnet/dotnet`，`8.0.428`）运行 Core 单测：
  - `dotnet test windows/tests/SkydiveRE.Core.Tests/SkydiveRE.Core.Tests.csproj -c Release`
  - 结果：**58 passed / 0 failed / 0 skipped**。
- 本机执行 `dotnet build windows/src/SkydiveRE.Windows/SkydiveRE.Windows.csproj -c Release` 交叉编译 WPF 项目：通过（0 errors；仅已有非致命警告：未使用字段/事件、manifest 高 DPI 提示、Core nullable 警告）。
- 本机**不能运行** WPF/原生 Windows 代码：未抓屏、未注入输入、未触发权限或 Hello 弹窗、未动 macOS 应用与用户数据。

### 4.2 GitHub Actions（`windows-latest`，权威验证）

工作流 `.github/workflows/windows-ci.yml` 步骤：
1. `dotnet restore windows/SkydiveRE.Windows.sln`
2. `dotnet build windows/SkydiveRE.Windows.sln -c Release`
3. `dotnet test ... -c Release`（58 项 Core 单测）
4. `dotnet restore ... -r win-x64`
5. `dotnet publish ... -c Release -r win-x64 --self-contained true -o publish/windows-x64`
6. `./publish/windows-x64/SkydiveRE.exe --selftest selftest.log`（实际执行 NV12/录制计划/热键/DPAPI/MP4 H.264+AAC/HEVC 回退 自检，并记录 WGC/WinRT/Hello 能力探测；日志随 `windows-build-logs` 制品上传）
7. 读取 csproj `<Version>`，用 Inno Setup（CI 预装，缺失时 Chocolatey 安装）编译 `windows/installer/SkydiveRE.iss` 生成 `SkydiveRE-0.4.0-Windows-x64-Setup.exe`，并打包 `SkydiveRE-0.4.0-Windows-x64-Portable.zip`，生成各自 `.sha256`
8. 上传 `skydive-windows-x64`、`skydive-windows-installer`、`windows-test-results`、`windows-build-logs`；推送 `v*` tag 时由 `release-windows` job（仅该 job 有 `contents: write`）把安装器资产附加到已有 Release

- **实测通过记录（功能提交 `5df47aa5c0b8e645297e6e493fea26a8611cc012`）**：
  - Actions run：https://github.com/Junkrat9527/skydive-re/actions/runs/50271440315 （`conclusion: success`，全部步骤成功）
  - Core 单测：`Passed! - Failed: 0, Passed: 58, Skipped: 0, Total: 58`
  - CLI 自检：`PASS core.nv12 / core.recordingplan / core.hotkey / security.dpapi / record.mp4.h264_aac / record.mp4.hevc_or_fallback`，`SELFTEST OK`
    - H.264+AAC 实际写出 26,290 字节 MP4；HEVC 请求在 runner 上按预期回退 H.264（26,298 字节）并带中文提示：缺少 HEVC 编码器，已回退为 H.264（MP4）。
    - 探测：`WGC supported=True`；WinRT 识别可用（1 种语言 en-US）、WinRT 合成可用（3 个音色，无中文）；SAPI 识别/合成回退可用；runner 上 Windows Hello 不可用（无硬件/未配置），符合回退普通确认路径。
  - 制品：`skydive-windows-x64`（79,629,420 字节，Artifact ID 17214977443）、`windows-test-results`、`windows-build-logs`（含 `selftest.log`）
  - `SkydiveRE.exe` sha256：`02e232aad3e8d8bf88d830cabc560e46c32f54defa401507a2fc991cdc4dd218`（158,720 字节）
- **安装器 build 实测通过记录（合并 `windows-port` 后，提交 `07253276c134af50196b21d1abaef6ca91678483`）**：
  - Actions run：https://github.com/Junkrat9527/skydive-re/actions/runs/50278158532 （`conclusion: success`，含 build/test/selftest/installer/upload 全部步骤）
  - 安装器编译：Inno Setup 6.7.1（`C:\ProgramData\Chocolatey\bin\ISCC.exe`），`Successful compile (38.078 sec)`
  - `SkydiveRE-0.4.0-Windows-x64-Setup.exe`：55,470,151 字节，SHA-256 `eeefbe00772ee01ccaff2ce0539e06d0faa3f50ac05658927cbcd7c2fea7bdde`（PE32 GUI 安装器，`file` 识别为 PE32 executable (GUI) Intel 80386）
  - `SkydiveRE-0.4.0-Windows-x64-Portable.zip`：79,896,230 字节，SHA-256 `9dc7b4ff0523adfb445cfa9f006cc72c6911df0c9b28aa2d27e45e00cc1c02de`
  - 两个 `.sha256` 已用 `shasum -a 256 -c` 校验通过；已上传到 `v0.4.0` Release（与 6 个 macOS 资产并存，未改名/覆盖/删除任何原有资产）
  - 制品：`skydive-windows-installer`（Artifact ID 17217778708）
  - **未实测**：真实 Windows 上双击安装、SmartScreen 提示、快捷方式/卸载程序、安装后启动 GUI。
- 注意：runner 镜像可能含更高版本 .NET SDK，但项目按 `net8.0` 目标构建/测试；CI 不启动图形界面，不做真实桌面自动化。

## 5. 在 Windows 上安装、拉取与构建

### 5.1 直接安装（推荐）

从 [v0.4.0 Release](https://github.com/Junkrat9527/skydive-re/releases/tag/v0.4.0) 下载 `SkydiveRE-0.4.0-Windows-x64-Setup.exe`（Inno Setup **图形化安装向导**，双击弹出向导窗口，可自选安装目录、开始菜单/可选桌面快捷方式、安装后启动与卸载入口；不是 CLI/静默安装器）或 `SkydiveRE-0.4.0-Windows-x64-Portable.zip`（便携版），并下载同名 `.sha256` 核对。安装包未签名，SmartScreen 可能提示，选择「更多信息 → 仍要运行」。安装器支持全用户（默认 Program Files）或仅当前用户，创建开始菜单/可选桌面快捷方式，卸载保留 `%APPDATA%\SkydiveRE` 与 `%LOCALAPPDATA%\SkydiveRE` 中的设置、历史与笔记。

### 5.2 从源码构建

要求：Windows 10 2004+（WGC 需 2004+；更老系统自动走 GDI）/ Windows 11 x64，安装 .NET 8 SDK（或直接使用 Release 安装包 / CI 自包含制品）。

```powershell
git clone https://github.com/Junkrat9527/skydive-re.git
cd skydive-re
git switch main
git pull

dotnet restore windows/SkydiveRE.Windows.sln
dotnet build windows/SkydiveRE.Windows.sln -c Release
dotnet test windows/tests/SkydiveRE.Core.Tests/SkydiveRE.Core.Tests.csproj -c Release

dotnet restore windows/src/SkydiveRE.Windows/SkydiveRE.Windows.csproj -r win-x64
dotnet publish windows/src/SkydiveRE.Windows/SkydiveRE.Windows.csproj -c Release -r win-x64 --self-contained true -o publish/windows-x64

# 可选：不启动 GUI 的 CLI 自检
.\publish\windows-x64\SkydiveRE.exe --selftest selftest.log

# 启动
.\publish\windows-x64\SkydiveRE.exe
```

构建安装器（需安装 Inno Setup 6，`ISCC.exe`）：

```powershell
ISCC.exe /DAppVersion=0.4.0 /O"$PWD\dist\windows" windows\installer\SkydiveRE.iss
```

首次启动弹出权限/配置引导；模型 Key 为空时到“设置 → 模型配置”填写自己的 OpenAI 兼容接口，默认“仅演练”可在设置中调整。验证真实键鼠/语音/录制/多屏时请使用隔离环境并遵守安全边界。

## 6. 建议的实机验证顺序

1. 隔离 Windows 11 x64 虚拟机：核对 `.sha256` → 双击安装器（SmartScreen 提示）→ 安装目录/开始菜单/桌面快捷方式/卸载项 → 卸载后确认 `%APPDATA%\SkydiveRE` 与 `%LOCALAPPDATA%\SkydiveRE` 仍保留；启动 GUI 检查 Onboarding、设置保存/取消、托盘、单实例第二次启动激活、开机启动项写入/删除。
2. 抓屏与多屏：单屏→双屏负坐标→不同 DPI，核对截图坐标与 Overlay 笔迹；WGC 正常与切换 GDI 回退日志。
3. 录制：H.264/HEVC 选择、麦克风/系统回环/混音/双音轨、分辨率/帧率/分段；检查 MP4 可播放与音画同步；断网/占用路径触发回退 AVI+WAV 的提示。
4. 语音：中文 WinRT 识别与 TTS、停止朗读、无语音包中文提示与 SAPI 回退；中文/流式 ASR 服务联调。
5. 安全：高风险确认普通确认与 Windows Hello（可用/不可用/取消）、超时拒绝、审计脱敏；受保护窗口/安全桌面/UAC 阻断。
6. 输入与批注：SendInput、UIA、低级钩子暂停、Ctrl+Shift 说话、双击 Esc、热键冲突提示、Ink 保存/恢复。
