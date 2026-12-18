# Skydive RE

> **Open-source Skydive alternative（社区热点复刻）**：一个面向 macOS、可本地运行的开源桌面代理实验项目。用屏幕理解 + 辅助功能树 + 语音输入，驱动你自行配置的 OpenAI 兼容模型，在安全边界内完成桌面任务。

**English TL;DR**: Skydive RE is a **clean-room, independent, unofficial** macOS desktop-agent project inspired by the "Skydive" hot topic. It is **not affiliated with, endorsed by, or derived from any official Skydive app or OpenAI product**. It contains no official binaries, UI assets, private protocols, or login flow. Bring your own OpenAI-compatible model and (optionally) your own ASR endpoint.

## 为什么值得关注

Skydive 这类“看着屏幕、听懂人话、直接帮你操作 Mac”的桌面代理是当下最热的方向之一。Skydive RE 把这个方向做成了一个**可审计、可自建、可改代码**的开源实现：

- **实时流式任务循环**：截图 → 模型流式输出 → 解析动作 → 执行 → 观察新画面，持续多轮直到完成。
- **行命令边收边执行**：模型输出按行解析，边接收边推进，不必等整段回答结束。
- **本地上下文**：任务历史、检查点恢复、Markdown 笔记库、工作区状态都保存在本机；支持笔记注入模型上下文。
- **原生 macOS 界面**：AppKit 悬浮 Composer、菜单栏、设置窗口、引导页、历史/笔记/诊断窗口，不是套壳网页。
- **模型与 ASR 全可配置**：在设置里配置 Base URL、模型名、API Key，以及关闭 / 系统语音识别 / 整段 HTTP / 流式 WebSocket 四种 ASR 模式。
- **桌面手绘**：批注覆盖层、笔迹回放库，支持边看边画、边画边讲。
- **权限与安全边界**：遵守 macOS TCC，不绕过系统权限；支持 dry-run、紧急停止、物理键鼠输入自动暂停、安全分级与密码框保护。

> 这不是“官方 Skydive 的 1:1 克隆”，也不承诺与官方功能完全等同。它是一个独立实现的 clean-room 项目，目标是把同一类能力做成开源、透明、可自托管的版本。

## 非官方声明与 clean-room 边界

- 本项目是**独立实现的 clean-room 版本**，与 Skydive 官方、OpenAI 及任何模型/ASR 服务商均**无关联、无合作、无背书**。
- **不包含、不复制**任何第三方应用的二进制、界面素材、图标、提示音、光标皮肤或反编译代码；应用图标由仓库内 `scripts/generate_app_icon.swift` 自绘生成。
- **不使用 OpenAI 官方登录、账号、订阅、私有实时协议或官方端点**；只调用用户自行配置的 OpenAI 兼容 HTTP/WebSocket 接口。
- 不内置任何个人模型、内网地址、密钥或部署信息；仓库中的地址与模型名均为本地占位示例。

## 功能亮点

| 模块 | 能力 |
|---|---|
| 屏幕理解 | 按需截图、连续采集、多显示器选择、画面变化指纹与门控 |
| 任务循环 | 实时流式多轮循环、行命令边收边执行、步数/速度档位、无上限模式 |
| 桌面操作 | 点击、拖拽、滚轮、键盘输入、快捷键、窗口聚焦、剪贴板、AX 元素查询与操作、打开 URL |
| 安全护栏 | 风险分级与复核、确认气泡、Esc 连按紧急停止、物理输入自动暂停、安全输入框/受保护应用拦截 |
| 语音输入 | 四种可切换 ASR 模式；Ctrl + Shift 按住说话；流式转写与失败回退；TTS 播报与打断 |
| 本地数据 | 任务历史、断点恢复、Markdown 笔记库、检查点、工作区状态、笔迹回放库 |
| 录制与批注 | 屏幕/麦克风/系统音频录制（H.264/HEVC）、桌面批注、手绘与回放 |
| 原生界面 | AppKit 悬浮 Composer、菜单栏、设置窗口、首次引导、历史/笔记/诊断窗口 |

## 系统要求

- **最低系统版本：macOS 14.0**（`Info.plist` 的 `LSMinimumSystemVersion=14.0` 与 `Package.swift` 的 `.macOS(.v14)`）。
- **实际验证环境：macOS 15.6.1、arm64**。本仓库按本机架构构建，未生成 universal binary；**Intel 与 macOS 14.x 未实测**。
- **Swift 5.9+**（Xcode Command Line Tools）。
- 可选：本地代码签名证书，用于稳定签名与安装到 `/Applications`；没有证书可用 ad-hoc 签名。
- 不支持 Windows/Linux；Windows 适配评估见 [docs/WINDOWS_PORT.md](docs/WINDOWS_PORT.md)（仅为未验证的技术评估）。

## 构建与运行

```bash
# Debug 构建
swift build

# 离线自测（不访问网络、不抓屏、不注入）
.build/debug/skydive-re selftest

# 构建 .app（默认使用本机固定证书；没有证书可加 --adhoc）
./scripts/build_app.sh --adhoc
# 或使用本机已配置的固定签名身份
./scripts/build_app.sh
```

构建产物位于 `build/SkydiveRE.app`。签名相关配置可通过环境变量 `SKYDIVE_RE_SIGN_IDENTITY`、`SKYDIVE_RE_SIGN_KEYCHAIN`、`SKYDIVE_RE_KEYCHAIN_PASS_FILE` 覆盖；也可以在本机放置未提交的 `scripts/local_signing.env`（已加入 `.gitignore`）。

```bash
# 启动应用（构建产物）
open -a "$PWD/build/SkydiveRE.app"

# 查看权限预检（只读，不弹窗）
.build/debug/skydive-re permissions

# 查看模型配置摘要（不输出 API Key 明文）
.build/debug/skydive-re config

# 查看语音通道配置（只读检查，不录音、不请求权限）
.build/debug/skydive-re voice --check

# 常用子命令与选项
.build/debug/skydive-re --help
```

## 模型配置

Skydive RE 不内置任何在线账号体系，也不使用 OpenAI 官方登录或官方端点；模型请求发送到你自行配置的本地或自建 OpenAI 兼容 `/v1` 服务。

### 在应用内配置（推荐）

打开 **设置 → 模型配置**（或菜单栏「模型配置…」）：

| 配置项 | 说明 |
|---|---|
| Base URL | OpenAI 兼容接口地址；默认占位值 `http://127.0.0.1:3000/v1`，请替换为你的服务地址。支持 `http`/`https`，拒绝 `openai.com`/`chatgpt.com` 官方端点 |
| 模型名称 | 默认占位值 `your-model`；请填写你的服务实际提供的模型名 |
| API Key | 仅保存在本机设置文件，输入框不回显已保存的 Key；留空保存表示不修改原 Key，也可显式勾选清除 |
| 请求超时 | 1–600 秒，默认 60 |
| 最大重试次数 | 0–5，默认 2 |

保存位置：`~/.config/skydive-re/settings.json`（写入后权限收紧为 `0600`）。API Key 不会写入日志、审计记录或错误文案。可点击「测试连接」发起一次只读连通性检查。

### 通过环境变量或本地 config.json 配置

优先级（字段非空时）：设置窗口 > 环境变量 > `~/.config/skydive-re/config.json`（或 `SKYDIVE_CONFIG` 指定路径）> 默认值。

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `SKYDIVE_API_BASE` | `http://127.0.0.1:3000/v1` | OpenAI 兼容接口 Base URL |
| `SKYDIVE_MODEL` | `your-model` | 模型名称 |
| `SKYDIVE_API_KEY` | 无 | 模型服务 API Key（仅运行时读取，不打印、不落仓库） |
| `SKYDIVE_TIMEOUT_SECONDS` | `60` | 请求超时（秒） |
| `SKYDIVE_MAX_RETRIES` | `2` | 最大重试次数 |

`~/.config/skydive-re/config.json` 支持字段：`api_base`（或 `apiBase`）、`model`、`api_key`（或 `apiKey`）。`.env.example` 提供了配置示例；请复制为 `.env` 或直接导出环境变量，**不要把真实 Key 写入仓库文件**。

## 语音识别（ASR）配置

设置窗口 **设置 → 语音识别（ASR）** 位于模型配置下方（可滚动到达；窗口保持 740×720、内容可滚动、保存栏固定）。保存后立即生效并写入 `~/.config/skydive-re/settings.json`（权限 `0600`）。

| 模式 | 行为与权限 | 必填项 |
|---|---|---|
| 关闭（仅文字输入） | 默认未配置状态；不请求麦克风/语音识别权限，文字输入与桌面操作照常可用 | 无 |
| macOS 系统语音识别 | 使用公开 `Speech` / `SFSpeechRecognizer` API，优先本机识别；仅在你开始语音输入时才请求权限；不可用时给出中文提示并降级文字输入 | 语言（默认 `zh-CN`） |
| OpenAI 兼容整段转写 | 录音结束后 `POST {Base URL}/v1/audio/transcriptions`，multipart 提交 `file`、`model`、可选 `language` | Base URL、模型名称、API Key |
| 流式 WebSocket ASR | 录音过程中通过 `ws://`/`wss://` WebSocket 转写（16k mono s16le，JSON 协议）；可勾选失败回退整段 HTTP | WebSocket URL、模型名称、API Key；回退时还需 Base URL |

字段：ASR 模式、整段转写 Base URL、流式 WebSocket URL、ASR 模型名称、ASR API Key、语言、超时（1–600 秒，默认 15）、流式协议参数（采样率 8000–48000、格式、声道 1–2）、流式失败回退整段 HTTP。地址做基础合法性校验并拒绝官方端点；缺地址、缺模型、缺 Key、参数越界都会给出明确中文提示且不泄露 Key。保存的 Key 不明文回显；留空保存保持原 Key，也可显式清除。

环境变量兼容：`SKYDIVE_ASR_MODE`、`SKYDIVE_ASR_BASE`、`SKYDIVE_ASR_WS`、`SKYDIVE_ASR_MODEL`、`SKYDIVE_ASR_KEY`、`SKYDIVE_ASR_LANGUAGE`、`SKYDIVE_ASR_TIMEOUT_SECONDS`、`SKYDIVE_ASR_FALLBACK`、`SKYDIVE_ASR_SAMPLE_RATE` / `FORMAT` / `CHANNELS`、`SKYDIVE_ASR_VAD_SILENCE_SECONDS` / `VAD_THRESHOLD`。默认地址均为本地占位示例（`http://127.0.0.1:18300`、`ws://127.0.0.1:18310/v1/streaming-asr`），未配置时默认关闭。

## 隐私、权限与安全边界

- **本地运行**：应用本身不上传遥测；屏幕帧、文本和音频只发送到你配置的模型/ASR 服务。
- **遵守 TCC**：屏幕录制、辅助功能、麦克风、语音识别（仅系统语音模式）、输入监控均通过 macOS 公开 API 与标准授权流程；不修改、不伪造、不绕过 TCC/SIP。
- **敏感数据**：设置中的模型/ASR API Key 仅存本机且文件权限为 `0600`；日志与摘要对 Key 做隐藏处理；任务记录、笔记、检查点保存在本机用户目录。
- **安全输入保护**：前台为登录/钥匙串/密码管理器、焦点在密码框或开启 Secure Input 时拒绝键鼠注入。
- **人工兜底**：支持 dry-run、Esc 连按停止、物理键鼠输入自动暂停、确认气泡与安全分级。
- **数据兼容**：从旧目录升级时，启动会把旧配置/数据复制到新目录（只复制缺失项，不覆盖新文件，不删除旧数据）。

## 已知限制与未实测项

- 真实桌面交互依赖 macOS 权限授权；未授权时功能会给出引导，不会自动绕过。
- 真实录制、系统音频、语音播报、真实键鼠注入、系统语音识别与真实 ASR 服务受系统版本、权限与设备影响，自动化自测未触发真实 TCC/硬件流程。
- 模型对推理档位、流式事件、工具调用等扩展字段的支持取决于你配置的服务实现；不支持时回退基础兼容行为。
- macOS 仅验证 arm64 / macOS 15.6.1；Intel 与 macOS 14.x 未实测；Windows/Linux 未支持。

## 目录结构

```
Sources/
  SkydiveRECore/        核心逻辑：配置、模型/ASR 客户端、屏幕/录制、输入执行、AX、语音、笔记、安全控制
  SkydiveRE/            CLI 入口、UI、覆盖层、辅助窗口、离线自测
  VoiceExceptionGuard/  语音相关异常保护（Objective-C）
Resources/              SkydiveRE.icns（自绘可复现图标）
scripts/                应用图标生成与 .app 构建/签名脚本
docs/                   架构、API 兼容、权限说明、路线图、Windows 评估
```

## 文档

- [架构说明](docs/ARCHITECTURE.md)
- [macOS API 与兼容性说明](docs/API_COMPAT.md)
- [权限说明](docs/PERMISSIONS.md)
- [路线图](docs/ROADMAP.md)
- [Windows 适配评估（未验证）](docs/WINDOWS_PORT.md)

## 贡献

欢迎 Issue 和 PR：问题复现、权限/兼容性实测、ASR 服务适配、安全策略讨论、文档改进都很有价值。提交前请先跑离线自测，并确保不包含个人 Key、内网地址、个人路径或第三方专有素材。

## 许可证与免责声明

MIT License，版权归 Skydive RE contributors 所有。详见 [LICENSE](LICENSE)。

本项目按“现状”提供，不附带任何明示或默示担保；使用桌面自动化能力产生的风险由使用者自行承担。请联系并遵守你所在地区、组织以及所使用模型/ASR 服务商的相关条款。
