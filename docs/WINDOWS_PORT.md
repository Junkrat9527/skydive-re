# Windows 适配评估（未验证）

> 结论先说：Windows 适配**可行，但不是把 macOS 工程重新编译一遍**。当前应用深度依赖 macOS 专有框架（AppKit、ScreenCaptureKit、Accessibility/AX、CGEvent、AVFoundation、Speech、Carbon），这些部分必须重写；可复用的是协议、动作模型、安全策略、配置校验、状态机、测试用例与图标资产。建议把 Windows 当作**独立端**维护，首选 **C# / .NET + WinUI 3**（调用 WinRT / Win32 API），通过共享协议与测试夹具保证行为一致，不改动现有 macOS 工程。
>
> 评估时间：2026-12-18。评估环境为 macOS 15.6.1 arm64；本机没有 Windows SDK、Windows 虚拟机或 Windows CI runner，**以下全部为技术判断，未在 Windows 上编译、运行或验证**。Windows 最低版本、API 行为与商店/签名要求请以实现时的微软文档和实测为准。

## 1. 现状与依赖盘点

| 能力 | 当前 macOS 实现 | 主要框架 | Windows 是否可复用 | Windows 替代方向（待验证） |
|---|---|---|---|---|
| 配置、设置、本地数据 | `Config.swift`、`Settings.swift`、`NotesStore.swift`、`WorkspaceStore.swift` 等 | Foundation | 逻辑可复用/可移植 | `%APPDATA%` / `%LOCALAPPDATA%` 下的 JSON；ACL 或 DPAPI/Credential Manager 保护密钥 |
| 模型请求 | `ModelClient.swift` | Foundation | 是（纯逻辑） | 保留 OpenAI 兼容 `/v1/chat/completions`、SSE 解析与重试逻辑 |
| 动作与安全策略 | `Actions.swift`、`ActionSafetyReviewer.swift`、`TaskLoopPolicy.swift`、`SteeringQueue.swift` | Foundation + 少量 CoreGraphics 几何类型 | 大部分是 | 去掉 `CGPoint/CGRect` 平台类型或做自有几何结构；风险分级、确认、dry-run、检查点逻辑复用 |
| 配置校验与 ASR 配置 | `ASRConfiguration.swift`、`ASRClient.swift`、`StreamingASRClient.swift` | Foundation | 是（纯逻辑） | 同样的模式选择、校验、multipart 请求、WebSocket 事件解析、回退逻辑 |
| 界面与覆盖层 | `Sources/screenpilot/*` | AppKit | 否 | WinUI 3 / WPF / Win32 透明置顶窗口；或 Tauri/Electron 的 WebView 方案 |
| 屏幕截图/连续采集/录制 | `ScreenCapture.swift`、`ContinuousScreenCapture.swift`、`ScreenRecorder.swift` | ScreenCaptureKit、CoreGraphics、CoreImage、CoreVideo | 否 | Windows.Graphics.Capture（WGC）或 DXGI Desktop Duplication；图像编码用 Windows Imaging Component / Media Foundation |
| 屏幕理解/帧分析 | `FrameAnalysis.swift` | CoreGraphics、ImageIO | 部分 | 缩放、分块、指纹等算法可移植；解码换 WIC/Media Foundation |
| 辅助功能（元素树/焦点） | `AccessibilityService.swift`、`FocusService.swift` | ApplicationServices / AX、AppKit | 否 | UI Automation（COM `IUIAutomation`）为主，MSAA 作为回退；需要处理 COM 线程模型与性能 |
| 输入注入 | `InputExecutor.swift` | CGEvent、Carbon、ApplicationServices | 否 | `SendInput`（user32）、`SetCursorPos`；需处理 UIPI/提权窗口、Secure Desktop 无法注入 |
| 全局快捷键与物理输入监听 | `GlobalHotKey.swift`、`ControlShiftHotKey.swift`、`PhysicalInputMonitor.swift` | Carbon、CoreGraphics | 否 | `RegisterHotKey` 或低级键盘/鼠标钩子（`WH_KEYBOARD_LL`/`WH_MOUSE_LL`）；注意钩子超时与杀软误报 |
| 麦克风采集与音频混合 | `VoiceInput.swift`、`AudioMixer.swift`、`VoiceExceptionGuard` | AVFoundation、CoreAudio、CoreMedia、Objective-C | 否 | WASAPI（共享/独占模式）或 WinRT `MediaCapture`/AudioGraph；重采样到 16 kHz mono s16le；麦克风隐私开关检测 |
| 语音识别（ASR） | `SystemSpeechRecognizer.swift`、`ASRClient.swift`、`StreamingASRClient.swift` | Speech、AVFoundation | 网络模式可复用 | 整段/流式 HTTP/WS 保留；系统语音换 WinRT `Windows.Media.SpeechRecognition` 或 SAPI/`System.Speech`（语言包、离线可用性与企业策略差异大） |
| 语音播报（TTS） | `SpeechOutput.swift` | AVFoundation | 否 | WinRT `Windows.Media.SpeechSynthesis` 或 SAPI |
| 剪贴板 | `ClipboardService.swift` | AppKit | 否 | Win32 剪贴板 API 或 WinRT `Clipboard` |
| 权限与引导 | `Permissions.swift`、`Onboarding.swift` | AppKit、ApplicationServices、AVFoundation | 否 | 麦克风/屏幕/辅助功能/输入在 Windows 上不是同一套 TCC；改查隐私设置与 UAC/安全桌面限制，给出相应引导 |
| 生物识别确认 | `TouchIDAuthorizer.swift` | LocalAuthentication | 否 | 可选用 Windows Hello（`UserConsentVerifier`），或先不提供 |
| 离线测试 | `SelfTest.swift`（3156 项通过、0 失败） | Foundation | 用例与断言可复用 | 建议抽成语言无关 JSON 协议/动作/配置测试夹具，供 Windows 端回归 |

## 2. 技术路线对比

| 路线 | 优点 | 缺点/风险 | 适用判断 |
|---|---|---|---|
| **C# / .NET 8+ + WinUI 3（推荐）** | Windows 原生 API（WinRT、WGC、UIA、WASAPI、Hello）接入最直接；工具链、调试、签名与打包成熟；UI 性能与系统集成好 | 核心逻辑需要从 Swift 移植到 C#；WinUI 3 打包/部署与最低系统版本要验证；共享测试需靠协议夹具 | **首版 Windows 首选**，与 macOS 工程互不影响 |
| C# / WPF | 成熟稳定，窗口透明/置顶/DPI 方案资料多 | UI 风格较旧；WinRT API 需额外互操作；新项目长期维护吸引力弱于 WinUI 3 | 若 WinUI 3 在目标环境受阻的备选 |
| Rust + Tauri（WebView2 UI） | 后端可用 `windows` crate 调 Win32/WinRT；前端可复刻 Web 风格界面；包体较小 | 仍需完整实现采集/UIA/输入/音频；WebView2 运行时依赖；透明覆盖层与输入法/焦点细节需实测 | 若团队更偏 Web/跨平台前端，可选 |
| Electron + 原生模块 | UI 迭代最快，Web 生态丰富 | 包体和内存占用大；采集/UIA/输入/音频仍要写 C++/Rust 原生模块；安全面更大 | 只适合快速原型，不建议作为首版正式端 |
| Swift for Windows + Win32/WinRT | 理论上可最大程度复用 Swift 纯逻辑与团队现有语言 | Windows 版 Swift 生态与 WinRT 投影/COM 互操作成本高；AppKit/ScreenCaptureKit/Speech 等全不存在；打包、签名、CI 案例少 | **不作为首选**；仅在必须单一语言且愿意承担工具链风险时评估 |
| Win32 + C++ | 控制力最强、无额外运行时 | 开发成本最高，UI、异步、网络、JSON 全要自建或引库 | 不推荐，除非有极致体积/性能约束 |

**建议**：以“协议与安全逻辑复用、平台能力重写”为原则，Windows 端采用 **C# / .NET + WinUI 3**。把 macOS 侧 `ModelClient`、`Actions`、`ActionSafetyReviewer`、`TaskLoopPolicy`、`ASRConfiguration`、`ASRClient`、`StreamingASRClient` 的行为规格和测试数据抽成共享夹具（JSON 请求/响应、动作样例、配置校验用例），Windows 端按同一夹具实现，避免两端语义漂移。

## 3. 可复用资产与必须重写的部分

### 可直接复用或低成本移植

- **协议与数据模型**：OpenAI 兼容请求/响应、SSE 解析、动作 JSON 协议、风险等级与确认策略、任务状态机、暂停/紧急停止规则、检查点格式。
- **配置语义**：模型/ASR 的优先级（设置页 > 环境变量 > 旧配置 > 默认值）、校验规则、Key 脱敏/留空保留/显式清除、流式失败回退整段 HTTP 的判定。
- **ASR 网络通道**：multipart 表单字段（`file`/`model`/可选 `language`）、WS 协议消息格式、VAD 阈值与文本合并策略。
- **测试用例**：离线 `SelfTest.swift` 的输入输出可转成共享夹具（假传输、假识别结果、假时间），在 macOS 与 Windows 两端跑同一套。
- **文档与图标**：隐私边界、权限说明、API 兼容说明；`Resources/ScreenPilot.icns` 可由 `scripts/generate_app_icon.swift` 重新导出多尺寸 PNG 再生成 `.ico`（图标生成步骤本身也需要在 macOS 上跑或移植绘图逻辑）。

### 必须重写或适配

- 所有 AppKit 窗口、菜单栏、悬浮 Composer、设置/引导/历史/笔记界面。
- ScreenCaptureKit 截图、录制与连续帧流；DXGI/WGC 的显示器选择、光标、缩放、HDR/DPI 处理。
- AX 元素树查询与焦点跟踪；UIA 控件模式、虚拟化列表、跨进程超时与 COM 单元线程。
- CGEvent 输入注入与物理输入监听；Windows 的 UIPI、管理员窗口、Secure Desktop、输入法/IME 与多键盘布局。
- 音频采集、异常保护（Objective-C 的 `VoiceExceptionGuard`）、TTS 与系统语音识别。
- TCC 等价权限体验、Keychain 等价密钥保存、Touch ID 等价确认（Windows Hello，可选）。
- `.app` 打包/签名流程；Windows 需要可执行文件/安装包、Authenticode 签名，可能还要考虑 SmartScreen 与更新机制。

## 4. 平台抽象与接口建议（macOS 侧渐进整理，不改现有行为）

建议在 macOS 工程中**逐步**抽出平台无关核心与平台适配层，避免一次性大重构；每一步都用现有 `selftest` 守住行为。概念分层：

```text
ScreenPilotCore (纯逻辑：配置/协议/动作/安全/状态机/ASR 解析)
        │ 依赖抽象协议
        ▼
ScreenPilotPlatform (平台接口)
        ├── macOSDarwin 实现（现有 AppKit/SCStream/AX/CGEvent/AVFoundation/Speech）
        └── WindowsWinUI 实现（后续独立项目，不在本仓库强行编译）
```

建议接口（命名可按现有代码调整）：

- `ScreenCaptureProvider`：列出显示器/窗口、抓取单帧、开始/停止连续帧流、返回像素缓冲与尺寸/缩放信息。
- `AccessibilityProvider`：获取前台应用、焦点元素、元素树快照（含 role/title/bounds/可用动作）、执行元素动作或设置值。
- `InputSimulator`：发送键鼠/文本事件；`PhysicalInputMonitor` 单独负责检测用户真实输入并触发暂停。
- `HotKeyRegistrar`：注册/注销全局快捷键，回调在主线程或指定队列派发。
- `AudioCaptureProvider`：开始/停止麦克风 PCM 采集，输出统一格式（16 kHz mono s16le）与音量电平。
- `SpeechRecognitionProvider`：系统语音/在线识别抽象，返回 partial/final/error，支持取消与超时；网络 ASR 可直接复用纯逻辑客户端。
- `SpeechSynthesizer`：播报文本、停止播报、回调完成/被用户打断。
- `PermissionService`：查询/引导屏幕、辅助功能、麦克风、语音识别、输入监控权限；不得绕过系统授权。
- `SecretStore`：保存/读取/清除模型与 ASR Key；macOS 用现有 0600 设置文件或 Keychain，Windows 用 Credential Manager/DPAPI + 受限 ACL。
- `ClipboardService`、`OverlayHost`、`SystemAppearance`：剪贴板、悬浮层承载与主题/DPI 适配。

落地顺序建议：先把 `Actions.swift` 里的 `CGPoint/CGRect` 等几何类型与 `ASRConfiguration`、客户端逻辑解耦出平台无关目标（例如新增 `ScreenPilotProtocol` 目标，先只被现有代码调用），确认 macOS 侧构建与 3156 项自测不退化；再为 Windows 端按同一规格实现。**不要在本仓库里为了 Windows 引入无法在 macOS 构建的条件编译分支。**

## 5. 分阶段实施步骤（Windows 端，均未开始/未验证）

### Phase 0：规格与测试夹具
- 导出协议/动作/配置/ASR 的网络样例与预期结果，建立语言无关 fixtures。
- 确认目标系统版本：建议首版以 **Windows 11 22H2+（x64）** 为主，Windows 10 1809+ 尽力支持；具体 API 可用性需实测。
- 建立 Windows 构建/测试 runner（本地虚拟机或 CI），先跑通 `dotnet test`。

### Phase 1：无界面 CLI MVP（低风险）
- 实现配置读取、Key 存储、`ModelClient`（SSE/非流式/重试/取消）、动作解析、安全复核、dry-run 与日志脱敏。
- 用共享 fixtures 对齐 macOS 行为；不做屏幕采集和输入注入。

### Phase 2：WinUI 3 基础界面
- 设置窗口（模型配置 + 语音识别 ASR 四模式、校验、Key 不清空回显、保存立即生效）、悬浮 Composer、全局快捷键、剪贴板、历史/笔记/检查点。
- 处理多显示器 DPI、置顶/点击穿透窗口、键盘焦点与输入法。

### Phase 3：屏幕采集与辅助功能读取
- WGC 捕获指定显示器/窗口，处理 DPI、HDR、光标与最小化窗口；帧缩放/指纹算法复刻。
- UIA 读取焦点元素与元素树，设置跨进程超时和缓存；对比 AX 能力差异并调整动作可用性判定。

### Phase 4：输入执行与安全护栏
- `SendInput` 键鼠/文本注入，确认 UIPI/管理员窗口限制；物理输入监听与自动暂停；Esc 紧急停止。
- 高风险动作确认、权限不足提示、失败回滚/停止；大量真实桌面场景测试（需在隔离虚拟机中进行）。

### Phase 5：语音输入
- 先复用 OpenAI 兼容整段 HTTP 与流式 WebSocket，接入 WASAPI 采集、VAD、超时与回退。
- 再评估 WinRT `Windows.Media.SpeechRecognition`（或 SAPI）作为系统语音模式：检查语言包、离线可用性、企业策略与权限提示；TTS 接系统合成。
- 无 ASR 配置时保持明确的“未配置语音识别，请配置或使用文字输入”提示，文字输入不受影响。

### Phase 6：打包、签名与发布
- 生成安装包、Authenticode 签名、版本信息与卸载；评估 SmartScreen 体验。
- 无障碍/隐私说明、第三方许可、崩溃日志与本地数据清理路径。

## 6. 阻塞点与风险（需实测确认）

1. **没有 Windows 构建/运行环境**：当前无法编译或运行任何 Windows 代码，不能声称 Windows 可用。需要先准备 Windows 11 虚拟机或 CI runner。
2. **UIA 与 AX 能力不等价**：UIA 控件模式、虚拟化列表、跨进程超时、管理员/系统窗口行为与 macOS AX 差异大，动作成功率需要逐类应用验证。
3. **输入注入限制**：UIPI 阻止低完整性进程向高完整性窗口注入；登录界面/Secure Desktop 不可注入；杀软可能拦截低级钩子。应用必须明确提示而不是尝试绕过。
4. **屏幕采集细节**：WGC/DXGI 在多显示器、DPI 缩放、HDR、受保护内容、最小化窗口上的行为需实测；Windows 10 与 11 版本差异需处理。
5. **音频与系统语音**：WASAPI 设备切换/采样率转换、麦克风隐私开关；系统语音识别依赖语言包与在线/离线策略，离线识别不能默认保证。
6. **窗口与输入法**：透明置顶覆盖层、点击穿透、焦点保持、中文输入法组合态在 WinUI 3 与 WebView 方案下都需专门验证。
7. **密钥与权限模型**：Windows 没有 macOS TCC 一一对应物，需把“应用权限”“系统隐私设置”“UAC 提权”分别设计，不能给用户“与 macOS 完全一致”的承诺。
8. **签名与分发**：Authenticode 证书、SmartScreen 信誉、安装/升级与卸载体验需要额外流程。
9. **双端漂移**：若直接复制核心逻辑到 C#，需用共享 fixtures 与双端 CI 防止协议/安全策略不一致。

## 7. 下一步建议

- 先在非公开实验分支/独立仓库建立 Windows 虚拟机与 CI，跑通 Phase 0–1；本仓库当前不加入无法在 macOS 构建的 Windows 代码。
- 若确认投入 Windows，优先验证三个最高风险点：WGC 捕获、UIA 读取、`SendInput` 注入在目标 Windows 版本与常见应用中的表现，再决定 UI 框架（WinUI 3 或 Tauri）与最终支持版本。
- 本文件所有 Windows 结论在真正完成编译与实机测试前都应视为**待验证设计假设**。
