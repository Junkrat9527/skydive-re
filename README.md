# ScreenPilot

ScreenPilot 是一个面向 macOS 的 clean-room 桌面代理：通过屏幕截图、辅助功能树和可选的语音输入理解当前桌面，再调用你自行配置的 OpenAI 兼容模型服务生成结构化动作，并在用户确认与安全策略约束下执行。

> 本项目是独立实现的 clean-room 版本，与任何官方应用、OpenAI 或其他模型服务商均无关联，也不包含或复制任何第三方私有二进制、界面素材或提示音。

## 功能概览

- **屏幕理解与连续感知**：按需截图或按配置的 FPS/最大边长采集画面，生成动作建议；支持多显示器、显示选择与画面指纹。
- **桌面操作**：点击、拖动、滚轮、键盘输入、快捷键、窗口聚焦、剪贴板、AX 元素查询/操作、打开 URL、系统设置跳转等。
- **安全确认**：支持安全复核、风险分级、确认气泡、紧急停止（Esc 连按）、物理键鼠输入自动暂停、默认 `--dry-run` 等保护机制。
- **语音输入（可配置 ASR）**：支持关闭（仅文字输入）、macOS 系统语音识别、OpenAI 兼容整段转写、流式 WebSocket ASR（可回退整段 HTTP）；支持 Ctrl+Shift 按住说话、语音播报（TTS）与打断。
- **笔记与任务**：本地 Markdown 笔记、任务历史、断点恢复、工作区状态保存。
- **录制与回放**：屏幕/麦克风/系统音频录制（H.264/HEVC、分片、混音）、桌面批注与笔迹回放库。
- **首次引导**：多步 Onboarding，只读展示配置状态，不显示 API Key 明文。

## 系统要求

- **最低系统版本：macOS 14.0**（以应用 `Info.plist` 的 `LSMinimumSystemVersion=14.0` 与 `Package.swift` 的 `.macOS(.v14)` 为准）。
- **开发与验证环境**：macOS 15.6.1、arm64；本仓库的构建脚本按本机架构构建（已验证 arm64），未生成 universal binary，**Intel 未实测**。
- **Swift 5.9+**（Xcode Command Line Tools）。
- 可选：用于稳定签名和安装到 `/Applications` 的本地代码签名证书（见构建章节）。
- 不支持 Windows/Linux；Windows 适配评估与分阶段建议见 [docs/WINDOWS_PORT.md](docs/WINDOWS_PORT.md)（仅为未验证的技术评估，尚未在 Windows 编译/运行）。

## 构建与自测

```bash
# Debug 构建
swift build

# 离线自测（不访问网络、不抓屏、不注入）
.build/debug/screenpilot selftest

# 构建 .app（默认使用本地固定证书；没有证书可加 --adhoc）
./scripts/build_app.sh --adhoc
# 或使用本机已配置的固定签名身份
./scripts/build_app.sh
```

构建产物位于 `build/ScreenPilot.app`。签名相关的 Keychain 路径可通过环境变量 `SCREENPILOT_SIGN_IDENTITY`、`SCREENPILOT_SIGN_KEYCHAIN`、`SCREENPILOT_KEYCHAIN_PASS_FILE` 覆盖。

### 运行

```bash
# 启动应用（构建产物）
open -a "$PWD/build/ScreenPilot.app"

# 查看权限预检（只读，不弹窗）
.build/debug/screenpilot permissions

# 查看语音通道配置（只读检查，不录音、不请求权限）
.build/debug/screenpilot voice --check

# 查看模型配置摘要（不输出 API Key 明文）
.build/debug/screenpilot config
```

CLI 的常用子命令与选项可通过 `.build/debug/screenpilot --help` 查看。

## 模型配置

ScreenPilot 不内置任何在线账号体系，也不使用 OpenAI 官方登录或官方端点；模型请求发送到你配置的本地或自建 OpenAI 兼容 `/v1` 服务。

### 在应用内配置（推荐）

打开 **设置 → 模型配置**（或菜单栏「模型配置…」）：

| 配置项 | 说明 |
|---|---|
| Base URL | OpenAI 兼容接口地址，默认占位值 `http://127.0.0.1:3000/v1`；请替换为你的服务地址。支持 `http`/`https`，拒绝 `openai.com`/`chatgpt.com` 官方端点 |
| 模型名称 | 默认占位值 `your-model`；请填写你的服务实际提供的模型名 |
| API Key | 仅保存在本机设置文件，输入框不回显已保存的 Key；留空保存表示不修改原 Key，也可显式勾选清除 |
| 请求超时 | 1–600 秒，默认 60 |
| 最大重试次数 | 0–5，默认 2 |

保存位置：`~/.config/screenpilot/settings.json`（写入后权限收紧为 `0600`）。API Key 不会写入日志、审计记录或错误文案。

也可以点击「测试连接」发起一次 `GET {baseURL}/models` 来验证连通性；连接测试不会返回响应正文，错误信息会脱敏。

### 通过环境变量或本地 config.json 配置

优先级（字段非空时）：设置窗口 > 环境变量 > `~/.config/screenpilot/config.json`（或 `SKYDIVE_CONFIG` 指定的路径）> 默认值。

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `SKYDIVE_API_BASE` | `http://127.0.0.1:3000/v1` | OpenAI 兼容接口 Base URL |
| `SKYDIVE_MODEL` | `your-model` | 模型名称 |
| `SKYDIVE_API_KEY` | 无 | 模型服务 API Key（仅运行时读取，不打印、不落仓库） |
| `SKYDIVE_TIMEOUT_SECONDS` | `60` | 请求超时（秒） |
| `SKYDIVE_MAX_RETRIES` | `2` | 最大重试次数 |

`~/.config/screenpilot/config.json` 支持字段：`api_base`（或 `apiBase`）、`model`、`api_key`（或 `apiKey`）。

`.env.example` 提供了配置示例；请复制为 `.env` 或直接导出环境变量，**不要把真实 Key 写入仓库文件**。

## 语音识别（ASR）配置

设置窗口 **设置 → 语音识别（ASR）** 位于模型配置下方（可滚动到达；窗口保持 740×720、内容可滚动、保存栏固定）。保存后立即生效并写入 `~/.config/screenpilot/settings.json`（权限 `0600`）。

### 模式

| 模式 | 行为与权限 | 必填项 |
|---|---|---|
| 关闭（仅文字输入） | 默认未配置状态；不请求麦克风/语音识别权限，文字输入与桌面操作照常可用 | 无 |
| macOS 系统语音识别 | 使用公开 `Speech` / `SFSpeechRecognizer` API，优先本机识别；仅在你开始语音输入时才请求语音识别与麦克风权限；系统/语言不可用时给出中文提示并降级为文字输入 | 语言（默认 `zh-CN`） |
| OpenAI 兼容整段转写 | 录音结束后 `POST {Base URL}/v1/audio/transcriptions`（Base URL 以 `/v1` 或完整端点结尾时自动适配），multipart 提交 `file`、`model`、可选 `language` | Base URL、模型名称、API Key |
| 流式 WebSocket ASR | 录音过程中通过 `ws://` 或 `wss://` WebSocket 转写（16k mono s16le，JSON 协议）；可勾选失败时回退到上面的整段 HTTP 转写 | WebSocket URL、模型名称、API Key；回退时还需 Base URL |

### 字段与校验

- **ASR 模式**、**整段转写 Base URL**、**流式 WebSocket URL**、**ASR 模型名称**、**ASR API Key**、**语言**、**超时（1–600 秒，默认 15）**、**流式协议参数（采样率 8000–48000、格式、声道 1–2）**、**流式失败回退整段 HTTP**。
- URL 做基础合法性校验（`http`/`https` 或 `ws`/`wss`，拒绝 `openai.com`/`chatgpt.com` 官方端点）；缺地址、缺模型、缺 Key、超时/协议参数越界都会在设置窗口给出明确中文提示，不泄露 Key。
- API Key 使用密码输入框且不回显已保存明文；**留空保存保持原 Key**，也可勾选「清除设置中保存的 ASR API Key」显式清除。本地无鉴权服务可填写任意占位 Key。
- 设置页优先级高于环境变量与旧配置；同时兼容环境变量和旧配置文件，未配置 ASR 时不会自动启用任何默认外部服务。
- 默认值均为空/关闭；文档与代码中的地址仅为本地占位示例（`http://127.0.0.1:18300`、`ws://127.0.0.1:18310/v1/streaming-asr`），请按实际服务替换。

### 环境变量兼容

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `SKYDIVE_ASR_MODE` | 空（未配置则关闭） | `off` / `system` / `batch` / `streaming` |
| `SKYDIVE_ASR_WS` | 显式 streaming 时为占位 `ws://127.0.0.1:18310/v1/streaming-asr` | 流式 WebSocket ASR 地址 |
| `SKYDIVE_ASR_BASE` | 无（示例 `http://127.0.0.1:18300`） | 批量 HTTP ASR 地址（也作流式回退地址） |
| `SKYDIVE_ASR_MODEL` | `your-asr-model` | ASR 模型名 |
| `SKYDIVE_ASR_KEY` | 无 | ASR 服务 API Key（仅运行时读取，不打印） |
| `SKYDIVE_ASR_LANGUAGE` | `zh-CN` | 识别语言 |
| `SKYDIVE_ASR_TIMEOUT_SECONDS` | `15` | 识别/转写超时（秒） |
| `SKYDIVE_ASR_FALLBACK` | 开 | 流式失败回退整段 HTTP；`off` 关闭 |
| `SKYDIVE_ASR_SAMPLE_RATE` / `FORMAT` / `CHANNELS` | `16000` / `pcm_s16le` / `1` | 流式 WS 协议参数 |
| `SKYDIVE_ASR_VAD_SILENCE_SECONDS` / `VAD_THRESHOLD` | `2.5` / `0.015` | 流式静音检测参数 |

未配置 ASR 或不可用时，会给出明确中文提示（提示到 设置 → 语音识别（ASR） 配置，或直接使用文字输入），不会只显示模糊的 `Voice unavailable`；麦克风/ASR 不可用不影响文字输入与桌面操作。

## 隐私与边界

- **本地运行**：应用本身不在后台上传遥测数据；屏幕帧、文本和音频只发送到你配置的模型/ASR 服务。
- **系统语音识别**：仅在用户主动选择并开始语音输入时调用公开 Speech API；优先 on-device，是否完全离线识别取决于系统与语言可用性。未选择该模式不会请求语音识别权限。
- **不使用 OpenAI 官方登录、账号、订阅或私有实时协议**：只调用 OpenAI 兼容的 HTTP/WebSocket 接口。
- **不复制官方素材**：图标由 `scripts/generate_app_icon.swift` 自绘生成；不包含第三方应用二进制、界面资源、提示音或光标皮肤。
- **不绕过系统权限**：屏幕录制、辅助功能、麦克风、语音识别（仅系统语音模式）、输入监控等均通过系统公开 API 和标准 TCC 授权，不修改、不伪造、不绕过 TCC/SIP。
- **敏感数据处理**：设置中的模型/ASR API Key 仅存本机且文件权限为 `0600`；日志和摘要对 Key 做隐藏处理；任务记录、笔记、检查点均保存在本机用户目录。
- **无内置个人/内部配置**：仓库中不包含任何个人或内部模型名称、内网地址、密钥或部署信息；默认值均为本地占位地址/占位模型名。

## 已知未实测项与限制

- 真实桌面交互强依赖 macOS TCC 授权（屏幕录制、辅助功能、麦克风、输入监控、系统语音识别）。未授权时相关功能会给出引导，不会自动绕过。
- 真实录制、系统音频采集、语音播报、真实键鼠注入等交互性能力受系统版本和权限影响；不同 macOS 版本的窗口布局/API 行为可能存在差异。
- 本次自测覆盖 ASR 配置保存/校验、Key 隐藏/保留/清除、未配置提示、请求构造、流式配置选择与假数据/假 Speech 转写；**真实系统语音识别、真实 ASR 服务端点与真实麦克风采集未在自测中验证**。
- 模型侧对推理档位、流式事件、工具调用等扩展字段的支持取决于你配置的服务实现；不支持时应用会回退到基础兼容行为。
- macOS 仅验证 arm64 / macOS 15.6.1；Intel 与更低版本（14.x）未实测。Windows/Linux 未支持。

## 目录结构

```
Sources/
  ScreenPilotCore/      核心逻辑：配置、模型/ASR 客户端、屏幕/录制、输入执行、AX、语音、笔记、安全控制
  screenpilot/          CLI 入口、UI、覆盖层、辅助窗口、离线自测
  VoiceExceptionGuard/  语音相关异常保护（Objective-C）
Resources/              ScreenPilot.icns（自绘可复现图标）
scripts/                应用图标生成与 .app 构建/签名脚本
docs/                   架构、API 兼容、权限说明、路线图
```

## 文档

- [架构说明](docs/ARCHITECTURE.md)
- [macOS API 与兼容性说明](docs/API_COMPAT.md)
- [权限说明](docs/PERMISSIONS.md)
- [路线图](docs/ROADMAP.md)
- [Windows 适配评估（未验证）](docs/WINDOWS_PORT.md)

## 许可证

MIT License，版权归 ScreenPilot contributors 所有。详见 [LICENSE](LICENSE)。
