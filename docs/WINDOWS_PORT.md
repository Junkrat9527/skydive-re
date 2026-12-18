# Windows 移植实现说明（windows-port 分支，开发中）

> 一句话结论：`windows-port` 分支已经有一套**可编译、核心单元测试通过、能由 Windows CI 打出 exe** 的独立 C#/.NET 8 实现（Core + WPF Windows 应用 + xUnit 测试）；它还没有在真实 Windows 桌面上做过 GUI 冒烟、真实键鼠/录屏/语音硬件验证，也还没有安装包和签名。macOS 发布版与 `main` 不受影响。

- 分支：`windows-port`
- CI 工作流：`.github/workflows/windows-ci.yml`（`runs-on: windows-latest`）
- 当前状态（以最新提交的 Actions 结果为准）：Release 构建、Core 单元测试、self-contained win-x64 发布三步全部通过；测试 48 项通过 / 0 失败。CI 只做编译、纯逻辑单测与发布，不启动 WPF 界面，也不注入真实键鼠或抓取真实屏幕。
- 本文档替代 2026-12-18 早些时候的“仅评估、未验证”版本，记录的是**已落地的代码与已知限制**。

## 1. 技术选型与 clean-room 说明

- **为什么不是 WinUI 3**：WinUI 3 仍是首选的长期方向，但这次在 macOS 本机没有 Windows 工具链、只能用 `windows-latest` CI 验证的条件下，优先保证“真实编译出 Windows exe”这一硬目标。WPF（.NET 8，`net8.0-windows10.0.19041.0`）的构建链在 Windows runner 上更确定，不依赖 Windows App SDK / MSIX 打包 / WinUI 模板；因此本分支实际采用 **WPF + .NET 8 现代深色样式**，并保留 WinForms `NotifyIcon` 仅用于系统托盘。这不是说 WinUI 3 在 GitHub Actions 上一定不可行，而是本轮的实现取舍。后续若继续投入，可在现有 Core 不变的前提下替换 UI 层为 WinUI 3。
- **clean-room**：Windows 侧代码、XAML/控件样式、图标均为独立实现；没有复制 Skydive 官方、ChatGPT 或 macOS 版应用的界面素材、图标或二进制。`windows/src/SkydiveRE.Windows/Assets/skydive.ico` 是本分支用自绘脚本生成的多尺寸 PNG-in-ICO。
- **脱敏**：公开配置全部来自设置页或用户本机配置；代码和文档不含真实模型厂商/型号、内网地址、个人路径、公司项目名、真实 Key、邮箱或账号。设置中的 API Key 使用 Windows DPAPI（`ProtectedData`，CurrentUser 范围）加密落盘，日志与异常显示走脱敏函数。
- **不改 macOS**：未修改 `Sources/`、macOS 测试、签名脚本、`v0.4.0` Release 资产或 `/Applications` 安装；仅新增 `windows/`、Windows CI workflow，并在 `README.md` 增加 Windows 开发进度说明（以及 `.gitignore` 忽略 `.NET` 构建产物）。

## 2. 代码结构

```text
windows/
├── SkydiveRE.Windows.sln
├── Directory.Build.props              # C# latest / nullable / implicit usings
├── src/SkydiveRE.Core/                # 跨平台 net8.0 纯逻辑库
│   ├── Models.cs                      # 几何类型、53 种 ActionKind、Action、坐标映射
│   ├── ActionParser.cs                # 旧 JSON 动作协议兼容
│   ├── LineCommandParser.cs           # 行命令 DSL 解析
│   ├── StreamingCommands.cs           # SSE 解析 + 流式命令解析（边收边执行）
│   ├── Config.cs / Settings.cs        # 配置优先级、校验、Key 脱敏、设置读写
│   ├── PromptContext.cs               # 稳定系统提示词、上下文/笔记拼装
│   ├── ModelClient.cs                 # OpenAI 兼容 /v1/chat/completions 流式/非流式客户端
│   ├── Safety.cs                      # SafetyGate 确定性安全门 + 风险分级
│   ├── ActionSafetyReviewer.cs        # 累积文本/修饰键本地安全复核 + 可选模型复核
│   ├── TaskData.cs                    # 任务记录、历史、检查点、对话上下文、引导队列
│   ├── Workspace.cs                   # 工作区 JSON/Markdown 笔记/反馈/审计/连接日志/Ink 库
│   ├── ASR.cs                         # 四种 ASR 模式配置、multipart、WS 协议、VAD、WAV
│   ├── Speech.cs                      # TTS 策略/文本清洗/分类
│   ├── FrameAnalysis.cs               # 帧缩放/分块/指纹等纯算法
│   └── TaskEngine.cs                  # 流式任务循环、检查点、恢复、暂停、审批钩子
├── src/SkydiveRE.Windows/             # Windows WPF 应用（x64，PerMonitorV2）
│   ├── Program.cs / MainWindow.cs     # 入口、置顶输入胶囊、任务事件与状态
│   ├── HubWindow.cs                   # 启动面板/历史/笔记/反馈/连接日志/权限
│   ├── SettingsWindow.cs              # 中文全量设置（滚动 + 固定底部保存栏）
│   ├── PermissionsWindow.cs           # 首次引导与权限/系统边界说明
│   ├── OverlayWindow.cs               # 透明置顶点击穿透桌面批注层
│   ├── ApprovalDialog.cs              # 高风险动作确认与倒计时
│   ├── TrayService.cs                 # 系统托盘与菜单
│   ├── Ui.cs                          # 深色主题与控件工厂
│   ├── Services/AppServices.cs        # 依赖装配、审批、暂停/物理输入联动
│   ├── Services/VoiceService.cs       # 麦克风采集、系统/HTTP/WS ASR、TTS
│   ├── Native/Win32.cs                # P/Invoke、DPI、钩子、热键、GDI、SendInput
│   ├── Native/ScreenCaptureService.cs # GDI BitBlt 抓屏、光标合成、JPEG、连续帧缓存
│   ├── Native/InputSimulator.cs       # SendInput 键鼠/滚轮/拖拽/Unicode/剪贴板
│   ├── Native/AccessibilityService.cs # UI Automation 元素树查询/动作/变化观察
│   ├── Native/AudioRecorder.cs        # WASAPI 麦克风/回环、MJPEG AVI + WAV、分段录制
│   ├── Native/Win32HookService.cs     # 低级键鼠钩子：物理输入监听、按住说话、双击 Esc
│   ├── Native/DesktopPlatform.cs      # 平台能力聚合
│   ├── Native/DpapiSecretProtector.cs # DPAPI 密钥保护
│   └── Assets/skydive.ico             # clean-room 图标
└── tests/SkydiveRE.Core.Tests/        # xUnit 48 项离线单元测试
```

## 3. 功能实现情况（真实实现 / 简化 / 未实测）

### 3.1 已实现且可离线测试（Core）

| 能力 | 实现说明 |
|---|---|
| 动作模型与解析 | 支持行命令 DSL（点击/双击/右键/移动/相对移动/拖拽/路径拖拽/滚动/输入/填充/按键/按住/松开/等待/检查/停止/完成/窗口聚焦/剪贴板/截图区域/批注绘制/UI Automation/笔记等）与旧 JSON 动作数组；严格参数校验，错误中文提示。 |
| 边收边执行 | `StreamingCommandParser` 逐行产出动作，首个非空字符判定行命令/JSON；跨 chunk 拼接；截断（`finish_reason=length/content_filter`）时禁止执行未完成尾行并明确报错。 |
| 模型客户端 | OpenAI 兼容 `/v1/chat/completions`；`stream:true` SSE 按原始字节解析（支持 CRLF、空行、注释、多行 data、`[DONE]`、`delta.content`/`delta.reasoning`、网关直接返回 JSON 的回退）；默认不发送 `max_tokens`、默认不发送推理档位参数；支持 Base URL 白名单/协议校验、`GET /models` 测试连接、超时、重试仅限首个增量前且不重复执行已产出动作、取消不重试。 |
| 多轮上下文与任务循环 | 本地滚动对话上下文（按条数/字符裁剪，只保留最新截图）；稳定系统提示词；步数上限/不限；暂停/恢复/停止；检查点落盘（最多 200 条）+ 恢复；FIFO 引导队列；等待策略与 UI 观察注入。暂停在步骤边界检查，不会强行打断已经发出的一次注入动作，也不会在模型 HTTP 流中途强停（取消/停止通过 CancellationToken 生效）。 |
| 安全门与本地复核 | `SafetyGate`：动作数/等待时长/文本长度上限、屏幕边界（含负坐标多显示器）、危险系统组合键、受保护前台进程（登录/凭据/安全界面）、密码框/安全输入/安全桌面/提权窗口阻断。`ActionSafetyReviewer`：累积输入文本与按住修饰键，识别破坏性命令、格式化、防火墙/Defender 修改、编码 PowerShell、凭据外传、提权命令、Windows 高危快捷键等；命中后阻断或需确认（标准/严格模式）；模型复核只能把“需确认”升级为“阻断”，超时/失败回退本地结果。 |
| 工作区与密钥 | 设置、任务历史、笔记 Markdown、反馈、审计、连接日志、检查点、Ink 批注库持久化；路径 `%APPDATA%\SkydiveRE` / `%LOCALAPPDATA%\SkydiveRE`；API Key DPAPI 加密，日志/错误脱敏；笔记文件名清洗与 `..`/路径穿越拒绝；笔记/AX 上下文转义与预算控制。 |
| ASR 配置与协议 | 关闭 / 系统语音 / OpenAI 兼容整段转写（`POST /v1/audio/transcriptions` multipart，文件+model+可选 language）/ 流式 WebSocket（可配 URL、model，JSON `audio` base64 PCM、`end`、`reset`，解析 `ready/partial/final/error`，失败回退 HTTP）；WAV 构造/解析、能量 VAD、转录合并、配置校验。 |
| TTS 策略 | 仅关键回复播报/可配置、可打断、文本清洗与分类，实际播报由 Windows 层调用系统语音。 |
| 离线测试 | 48 项 xUnit：SSE 分片/CRLF/DONE、行命令增量解析、JSON 兼容、流截断、模型重试/取消/解析、安全门/复核/快捷键、密钥脱敏、配置优先级、对话裁剪、检查点、引导队列、笔记路径穿越、ASR 请求/WS/VAD/合并、设置读写等。 |

### 3.2 Windows 原生能力（已写真实代码，但**只在 Windows CI 编译通过，未实机验证运行**）

| 能力 | 实现与诚实限制 |
|---|---|
| 屏幕捕获 | **GDI `BitBlt`**（含 `CAPTUREBLT`）、光标合成、多显示器枚举、物理像素坐标、`System.Drawing` JPEG 编码、16x16 指纹；连续采集采用定时轮询缓存最新帧。**未使用** Windows.Graphics.Capture / DXGI Desktop Duplication；HDR、受保护内容、最小化窗口、混合 DPI 缩放与实际帧率未验证；多显示器坐标映射为近似实现。 |
| 输入执行 | `SendInput` 鼠标/键盘/滚轮/拖拽/Unicode/剪贴板；注入事件带标记；按住/松开与文本延迟；UIPI 提权窗口、安全桌面、密码框等由安全门阻断。**未在真实桌面注入**；输入法/IME 组合态、多键盘布局未验证。 |
| 物理输入监听与自动暂停 | 低级键盘/鼠标钩子检测物理输入，任务运行时自动暂停；按住 Ctrl+Shift 说话；双击 Esc 紧急停止。钩子超时、杀软拦截、与系统快捷键冲突未实测。 |
| UI Automation | `System.Windows.Automation` 元素树查询、焦点/控件模式动作、结构变化观察并限长注入上下文；可在设置中关闭“包含 AX 上下文”。虚拟化列表、跨进程超时、管理员窗口与性能未实测。 |
| 全局快捷键 | `RegisterHotKey` 注册可配置的启动/停止快捷键（默认 Ctrl+Alt+Space / Ctrl+Alt+Q）；注册失败状态会在权限页显示，不强行抢占系统组合键。 |
| 录制 | NAudio WASAPI 麦克风 + 系统回环（16 kHz mono s16le 采集/混音）；屏幕帧写入 **MJPEG AVI**，音频写入**并排 WAV 文件**；支持分段、最大长边/帧率/质量设置。**没有实现 H.264/HEVC MP4/AAC 封装**，因此与 macOS 的 MP4 录制不等价；真实音画同步、长时录制、性能与设备切换未验证。 |
| 桌面批注 | 透明置顶、点击穿透覆盖层；钢笔/荧光笔/橡皮、撤销/重做/清空；图形/文字/箭头/高亮/编号/聚光/遮罩等命令绘制；保存到 Ink 库；托盘/按钮切换。物理像素到 WPF DIP 的换算为近似，混合 DPI 未实测。 |
| 系统语音识别 / TTS | 系统 ASR 使用 `System.Speech.Recognition`（SAPI，非 WinRT `SpeechRecognizer`）；TTS 使用 `System.Speech.Synthesis`。依赖系统已安装语音包/语言与麦克风权限；未安装时会给出中文提示，文字输入始终可用。真实识别/TTS 未实测。 |
| 权限与系统状态 | 首次引导与权限窗口，可跳转 Windows 隐私设置页（麦克风/语音等）；显示模型 Key、ASR 模式、快捷键注册状态；检测安全桌面/提权窗口/受保护前台并阻断，不绕过 UAC/锁屏/Secure Desktop，不关闭 Defender。Windows 没有 macOS TCC 一一对应物，文档与界面不宣称完全一致。 |
| 系统托盘与窗口 | 托盘图标/菜单（显示胶囊、面板、设置、批注、录制、权限、退出）；主窗口无边框半透明置顶圆角胶囊；关闭可最小化到托盘（受设置控制）；PerMonitorV2 DPI 感知；未实机测试多屏负坐标与 WPF 渲染细节。 |

### 3.3 中文界面

- 主输入胶囊：中文状态（等待模型响应/生成中/执行中/已暂停·已保存断点/完成/错误等）、回复气泡、步骤提示、停止/暂停/恢复、发送/引导、按住说话、面板/设置/批注/录制入口；风险审批弹窗带倒计时。
- 面板（Launcher）：启动任务、历史记录/断点恢复、Markdown 笔记、反馈、连接日志、权限说明。
- 设置窗口：中文、可滚动内容区 + **固定底部保存/取消栏**，小屏可调整；覆盖模型配置（Base URL、模型名、API Key 密码框不回显、留空保留、显式清除、超时、重试、测试连接）、ASR（四模式与网络参数）、速度/推理档位（含不限）、屏幕捕获、输入、安全复核（含默认仅演练/严格模式）、语音播报、录制、快捷键、笔记/AX 上下文、高级等。
- 图标为 clean-room 自绘 `.ico`。

## 4. 本地与 CI 验证结果（如实区分）

### 4.1 本机（macOS arm64）

- 本机原先没有 Windows 工具链；为了能实际跑纯逻辑测试，仅在用户目录安装了 .NET 8 SDK（`~/.dotnet/dotnet`，版本 `8.0.428`）。
- 本机实际执行：`dotnet test windows/tests/SkydiveRE.Core.Tests/SkydiveRE.Core.Tests.csproj -c Release`
  - 结果：**48 passed / 0 failed / 0 skipped**。
- 本机**不能**编译/运行 WPF Windows 应用（`net8.0-windows` 需要 Windows Desktop 工具链与 Windows 运行时），未在本机启动任何 Windows 窗口、未抓屏、未注入输入、未触发 macOS TCC；WPF 应用的“能编译出 exe”完全以 GitHub Actions 的 Windows runner 结果为准。

### 4.2 GitHub Actions（`windows-latest`，权威验证）

- 工作流：`.github/workflows/windows-ci.yml`
- 触发：push `windows-port` / `main`、PR 到 `main`、手动 `workflow_dispatch`。
- 实际步骤与结果：
  1. `dotnet restore`：通过。
  2. `dotnet build windows/SkydiveRE.Windows.sln -c Release`：通过（Core + WPF Windows 应用 + 测试项目全部编译，x64）。
  3. `dotnet test ... -c Release`：**Passed 48 / Failed 0 / Skipped 0**。
  4. `dotnet restore ... -r win-x64` + `dotnet publish ... -c Release -r win-x64 --self-contained true`：通过，产出 `publish/windows-x64/SkydiveRE.exe`（158,720 字节，自包含目录约 79 MB）。
- 最近一次完整通过记录（提交 `1df4c28`）：[Actions run 50264624822](https://github.com/Junkrat9527/skydive-re/actions/runs/50264624822)；上传的制品包括 `skydive-windows-x64`、`windows-test-results`、`windows-build-logs`。当前分支后续若再提交文档，最新提交会触发新的 run，以仓库 Actions 页面为准。
- 注意：runner 日志显示系统里还装有更高版本 .NET SDK，但项目按 `net8.0` 目标构建与测试；CI 没有启动图形界面，也没有做真实桌面自动化测试。
- 早期 CI 失败均已修复：编译期语法/类型/命名冲突（WinForms 与 WPF 隐式 using、Core `Action` 与 `System.Action` 同名等）、8 项测试失败（`SafetyGate` 结构体默认构造清零导致上限为 0、流式解析测试断言与实现不一致、笔记路径穿越校验顺序、安全复核快捷键 win 映射、累积文本误报、Guid 比较用错断言等），以及发布前缺少 win-x64 runtime pack 的 restore。

## 5. 在 Windows 上拉取、构建与运行

要求：Windows 10 1809+ / Windows 11 x64，安装 .NET 8 SDK（或使用 CI 制品直接运行自包含目录）。

```powershell
git clone https://github.com/Junkrat9527/skydive-re.git
cd skydive-re
git switch windows-port
git pull

# 构建
dotnet restore windows/SkydiveRE.Windows.sln
dotnet build windows/SkydiveRE.Windows.sln -c Release

# 跑 Core 离线测试
dotnet test windows/tests/SkydiveRE.Core.Tests/SkydiveRE.Core.Tests.csproj -c Release

# 发布自包含 win-x64（先恢复 runtime pack，再 publish）
dotnet restore windows/src/SkydiveRE.Windows/SkydiveRE.Windows.csproj -r win-x64
dotnet publish windows/src/SkydiveRE.Windows/SkydiveRE.Windows.csproj -c Release -r win-x64 --self-contained true -o publish/windows-x64

# 运行
.\publish\windows-x64\SkydiveRE.exe
```

也可以从对应 Actions run 页面下载 `skydive-windows-x64` 制品压缩包并解压运行。首次启动默认弹出权限/配置引导；模型 Key 为空时请到“设置 → 模型配置”填写自己的 OpenAI 兼容接口，默认“仅演练”可在设置中调整。验证真实键鼠/语音/录制时请自行使用隔离环境并遵守安全边界。

## 6. 已知限制、未实测项与后续建议

1. **未在真实 Windows 桌面启动过 GUI**：CI 只验证编译、纯逻辑测试和发布；需要 Windows 实机做启动、设置保存、任务流、模式对话框、托盘、DPI 布局的冒烟测试。
2. **屏幕捕获为 GDI BitBlt 而非 WGC/DXGI**：性能、HDR、受保护内容、最小化窗口、多显示器/混合 DPI、连续采集帧率需要实测；若追求 macOS 同等体验，后续应实现 Windows.Graphics.Capture 或 DXGI Desktop Duplication + WIC/Media Foundation 编码。
3. **录制未达到 macOS 的 MP4/H.264/HEVC + AAC 体验**：当前为 MJPEG AVI 视频 + 并排 WAV 音频侧车文件；需要后续接入 Media Foundation Sink Writer（H.264/HEVC + AAC 封装 MP4、多轨），并验证音画同步、分段与性能。当前界面会诚实提示音频为并排 WAV，不伪造 MP4 成功。
4. **原生能力均未实机验证**：SendInput（UIPI/输入法/管理员窗口）、低级钩子（超时/杀软/快捷键冲突）、UI Automation（跨进程/虚拟化列表/权限）、WASAPI（设备热插拔/回环/重采样）、DPAPI、安全桌面检测、全局热键注册失败路径。这些代码已编译通过，但不能据此宣称 Windows 实机可用。
5. **系统语音与 TTS 依赖系统语言包**：使用 `System.Speech`（SAPI）而非 WinRT 识别；中文语音包缺失时会提示，不保证离线识别；真实识别率/TTS 打断需要实测。
6. **ASR 流式 WebSocket 是自定义 JSON 协议**：与具体服务端是否兼容需按实际服务验证；失败回退整段 HTTP 已有逻辑但未实机测。
7. **暂停粒度**：在步骤边界检查暂停，已在执行中的单次键鼠动作不会中途撤销；停止使用 CancellationToken，流式请求/等待会响应取消，但实际网络/模型客户端的取消延迟需实测。
8. **覆盖层坐标换算**：混合 DPI/多显示器下 WPF DIP 与物理像素换算为近似；需在 PerMonitorV2 实机校准。
9. **未做安装与分发**：没有 MSIX/NSIS 安装器、Authenticode 签名、SmartScreen 信誉、自动更新、Windows Hello 确认；当前只有自包含目录/CI 制品。
10. **建议下一步**：先在隔离 Windows 11 x64 虚拟机跑通 GUI 冒烟和权限边界测试；优先验证 GDI 抓屏/DPI、SendInput 与 UIA、WASAPI 录制；再决定是否把 UI 迁到 WinUI 3，并补 Media Foundation MP4 录制与安装签名流程。
