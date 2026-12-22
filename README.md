# Skydive RE

> 开源、可自托管的 macOS 桌面 AI 操作助手。用屏幕理解、辅助功能树和语音输入，驱动你自行配置的 OpenAI 兼容模型，在安全边界内完成桌面任务。

[![GitHub Release](https://img.shields.io/github/v/release/Junkrat9527/skydive-re)](https://github.com/Junkrat9527/skydive-re/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

![Skydive RE 界面演示：顶部输入任务、自动写入并批注文档、配置模型与语音识别、展开更多面板](docs/assets/demo.gif)

> **合成界面演示动画（示例数据，非实机录屏）**：按应用真实界面布局与文案复刻渲染，实际界面与行为以当前版本为准。也可[下载高清 MP4](docs/assets/demo.mp4)。

当前提供 macOS 14+（arm64 / x86_64 / universal）安装包；Linux 未支持。Windows 版已下架，暂不提供安装包。

**立即下载：** [最新版本（GitHub Releases）](https://github.com/Junkrat9527/skydive-re/releases/latest) — macOS 安装包（.dmg，支持 Apple Silicon 与 Intel），当前版本 `v0.5.0`

> Skydive RE 是一个 **clean-room、独立实现、非官方** 的桌面代理应用。与 Skydive 官方、OpenAI 及任何模型/ASR 服务商均无关联、无合作、无背书；不包含、不复制任何第三方应用的二进制、界面素材或私有协议。

## 这是什么

Skydive RE 是一个原生 macOS 桌面 AI 操作助手（Swift/AppKit）。它能“看着屏幕、听懂人话、直接帮你操作电脑”。它把屏幕截图、辅助功能元素树和可选的语音输入交给你自己配置的 OpenAI 兼容模型，由模型以流式命令驱动点击、输入、窗口聚焦、剪贴板、打开 URL 等桌面操作，并在本机保存任务上下文与笔记。

应用不内置账号体系、模型或 API Key，也不使用任何官方端点；你提供模型服务（以及可选的语音识别服务），Skydive RE 负责把任务循环、权限与安全边界跑起来。

## 核心功能

- **实时流式任务循环**：截图 → 模型流式输出 → 解析动作 → 执行 → 观察新画面，持续多轮直到任务完成。
- **完成判定与等待恢复**：`done` 只用于真正完成或确实需要用户处理；加载/启动/等待进度不会被当成完成，而是继续 `wait`/`inspect` 观察下一张截图。需要手动登录/验证码/确认时暂停并保留原任务断点与进度，用户发送「继续/好了/已登录」或屏幕明显变化后自动恢复原任务，不把主任务遗忘，也不把「继续」当成新任务。
- **边接收边执行**：模型输出按行解析，收到一条动作即可推进，不必等待整段回答结束。
- **本地上下文**：任务历史、检查点恢复、Markdown 笔记库和工作区状态保存在本机，并支持把笔记注入模型上下文；另提供本地 SQLite 存储（公开 9 表名 + 本地扩展表，先备份/事务/幂等迁移旧 JSON/Markdown/检查点/队列，失败回滚不损坏源数据）。本地历史按会话保存安全摘要、支持任务/断点绑定、分页与修订号，历史窗口优先读取 SQLite 并在为空时回退检查点；本地记忆同步支持分块重组、updateID 幂等去重、基础修订冲突保护、事务应用与原始审计，最新记忆/历史上下文经安全分隔与限长后注入模型请求（不接官方云同步）。
- **多画布与批注**：最多 32 个本地画布，独立批注/墨迹/撤销历史；支持 `canvas`/`canvasList`/`clearAnnotations`；自绘圆角玻璃/磨砂 `platter`、CoreGraphics 真圆弧 `arc`、角度批注 `angle`、独立墨迹文档与平滑笔触/手势编辑（不复制官方 shader/素材/笔迹材质）。
- **多任务队列**：本地顺序排队与安全单执行（同一时刻最多一个运行任务，避免抢键鼠），支持暂停/恢复/取消/切换/关闭、断点关联与诊断窗口可见；暂不做并行执行。
- **连续画面理解**：按需截图、连续采集、多显示器选择、画面变化指纹与门控。
- **桌面操作**：点击、拖拽、滚轮、键盘输入、快捷键、窗口聚焦、剪贴板、辅助功能元素查询与操作、打开 URL。
- **原生桌面界面**：macOS 为 AppKit 悬浮 Composer、菜单栏、设置窗口、首次引导、历史/笔记/诊断窗口。
- **模型配置**：在设置里填写 OpenAI 兼容接口的 Base URL、模型名称、API Key、请求超时与重试次数，并支持「测试连接」。
- **语音识别（ASR）**：支持关闭、macOS 系统语音识别、OpenAI 兼容整段转写、流式 WebSocket 四种模式，可按住快捷键说话。
- **桌面手绘**：批注覆盖层与笔迹回放库，支持边看边画、边画边讲。
- **录制**：屏幕、麦克风与系统音频录制（H.264 / HEVC）。
- **安全护栏**：dry-run、紧急停止、物理键鼠输入自动暂停（本 App 自注入事件已打标记并过滤，不会误触发自动暂停）、确认气泡、风险分级与密码框保护。

## 下载与安装

前往 **[GitHub Releases](https://github.com/Junkrat9527/skydive-re/releases/latest)** 下载对应平台的安装包（当前版本 `v0.5.0`）。

### macOS 安装包（arm64 / x86_64 / universal）

| 你的 Mac | 下载文件 | 大小 | SHA-256 |
|---|---|---|---|
| Apple Silicon（M1 / M2 / M3 / M4 等） | `SkydiveRE-0.5.0-macOS-arm64.dmg` | 5,432,405 字节 | `88b957b115c81118d0b27b65c72c8ad5627b0f7dcf73c4f5dd3bc6b497aec373` |
| Intel（x86_64） | `SkydiveRE-0.5.0-macOS-x86_64.dmg` | 5,778,550 字节 | `9b22e6e12f916766d450ada0942a8d51237640a3a6198f216383c25c923f66f8` |
| 不确定架构，或希望一个包通用 | `SkydiveRE-0.5.0-macOS-universal.dmg` | 9,741,645 字节 | `be3116aa331fdb76b4a54a11281845e73b9ab15d800ad48a9849c111755dda75` |

每个 `.dmg` 都有同名的 `.sha256` 校验文件，可在 Release 资产中一并下载。不知道自己的 Mac 是什么芯片：点屏幕左上角苹果菜单 →「关于本机」，看到「芯片 Apple M…」选 arm64；看到「处理器 Intel」选 x86_64。

### macOS 安装步骤

1. 下载对应架构的 `.dmg`，双击打开磁盘映像。
2. 将 `SkydiveRE.app` 拖入「应用程序（Applications）」文件夹，然后推出磁盘映像。
3. **首次打开**：本发布包使用 ad-hoc 签名，**未经 Apple 公证**。请在 Finder 中右键（或按住 Control 点击）`SkydiveRE.app`，选择「打开」，再在弹窗中确认「打开」。若仍被系统阻止，可到 **系统设置 → 隐私与安全性** 点击「仍要打开」。
4. 首次使用相关功能时，按系统提示授予所需权限。

> 也可以把 `SkydiveRE.app` 放在其他目录直接运行；放到「应用程序」只是更方便管理。

### 系统要求

- **最低系统版本：macOS 14.0**（`LSMinimumSystemVersion = 14.0`）
- **架构**：Apple Silicon（arm64）与 Intel（x86_64）均提供独立安装包，另提供 universal 通用包
- **实际验证环境**：macOS 15.6.1、arm64（Apple Silicon）原生运行；当前 v0.5.0 离线自测 4884 项通过 / 0 失败（arm64 原生）；x86_64 安装包与 universal 包的 x86_64 切片也在本机通过 Rosetta 2 运行离线自测（4884 项通过 / 0 失败），但**未在真实 Intel 硬件上运行验证**；macOS 14.x 未实测
- 本表的 macOS 发布版不支持 Windows 与 Linux。

> 说明：源码仓库保留了 Windows 适配的开发代码与开发记录（见 [docs/WINDOWS_PORT.md](docs/WINDOWS_PORT.md)），但 Windows 版已下架，暂不提供安装包，也不作为可用发布平台。

### 校验下载文件（可选）

将 `.dmg` 与同名 `.sha256` 放在同一目录，执行（以 arm64 为例）：

```bash
shasum -a 256 -c SkydiveRE-0.5.0-macOS-arm64.dmg.sha256
```

输出 `OK` 即表示文件完整。也可以直接运行 `shasum -a 256 SkydiveRE-0.5.0-macOS-arm64.dmg`，与上表或 Release 页面公布的校验值比对。

## 首次配置

Skydive RE 不内置任何模型账号或密钥。安装后打开应用，进入 **设置** 完成配置。

### 模型配置（设置 → 模型配置）

| 配置项 | 说明 |
|---|---|
| Base URL | OpenAI 兼容接口地址，例如 `http://127.0.0.1:3000/v1` 或你自己的 HTTPS 服务；不接受 OpenAI/ChatGPT 官方端点 |
| 模型名称 | 你的服务实际提供的模型名 |
| API Key | 仅保存在本机设置文件中，界面不回显已保存的 Key；留空保存保持原值，也可显式清除 |
| 请求超时 | 1–600 秒，默认 60 |
| 最大重试次数 | 0–5，默认 2；空 content 重试会改变请求形态，普通重试耗尽后额外执行 1 次「仅任务 + 当前截图 + 最小系统提示」最终兜底；主模型重试与最终兜底仍空时，如配置了兜底模型会自动切换一次（已输出非空 content 后不重发，4xx 不重试，取消不切换）；主/兜底都失败则优雅暂停并保留断点，不再把内部空正文错误作为失败气泡反复弹出 |
| DeepSeek 关闭思考 | 默认开启（`modelDisableThinking` / `SKYDIVE_DISABLE_THINKING`）；仅对 DeepSeek 系列模型发送 `chat_template_kwargs.thinking=false`，避免只输出 reasoning、content 为空，且不与 `reasoning_effort` 同时发送 |
| 兜底端点 / 模型 / Key | 可选设置项 `fallbackBaseURL` / `fallbackModel` / `fallbackAPIKey`（或环境变量 `SKYDIVE_FALLBACK_API_BASE` / `SKYDIVE_FALLBACK_MODEL` / `SKYDIVE_FALLBACK_API_KEY`）；留空端点或 Key 时复用主配置。兜底模型为空表示关闭自动切换 |

填写后可点击「测试连接」发起一次只读连通性检查。配置保存在 `~/.config/skydive-re/settings.json`（文件权限 `0600`），API Key 不会写入日志或错误提示。

### 语音识别（设置 → 语音识别（ASR））

| 模式 | 说明 |
|---|---|
| 关闭（仅文字输入） | 默认状态，不请求麦克风或语音识别权限 |
| macOS 系统语音识别 | 使用系统公开 Speech API，优先本机识别；仅在开始语音输入时请求权限 |
| OpenAI 兼容整段转写 | 录音结束后通过 HTTP 提交到 `{Base URL}/v1/audio/transcriptions` |
| 流式 WebSocket ASR | 录音过程中通过 `ws://` / `wss://` 实时转写，可选择失败时回退整段 HTTP |

按所选模式填写 Base URL / WebSocket URL、ASR 模型名称、API Key、语言与超时等字段。未配置时默认关闭，不影响文字输入与桌面操作。

## 权限说明

Skydive RE 仅通过 macOS 公开 API 与标准授权流程申请权限，不绕过、不修改系统权限设置。

| 权限 | 用途 | 何时需要 |
|---|---|---|
| 屏幕录制 | 截图、连续画面采集、屏幕录制 | 使用屏幕理解或录制时 |
| 辅助功能 | 读取窗口元素、点击、输入、聚焦窗口 | 使用桌面操作时 |
| 麦克风 | 语音输入、录制混音 | 使用语音输入或麦克风录制时 |
| 语音识别 | 仅“macOS 系统语音识别”模式 | 选择系统语音识别并开始语音输入时 |
| 输入监控 | 检测物理键鼠输入并自动暂停任务 | 可选 |
| 通知 / 自动化 | 任务状态提示、用户主动触发的系统设置跳转 | 可选 |

首次触发相关功能时系统会弹出授权提示，也可以在 **系统设置 → 隐私与安全性** 中手动勾选。更多细节见 [docs/PERMISSIONS.md](docs/PERMISSIONS.md)。

## 隐私与安全边界

- **数据不离开本机，除你配置的服务外**：应用本身不上传遥测；屏幕画面、文本与音频只会发送到你配置的模型或 ASR 服务。
- **密钥保护**：模型与 ASR 的 API Key 仅保存在本机，设置文件权限为 `0600`；日志与摘要对 Key 做隐藏处理。
- **系统敏感输入保护**：当前台是登录窗口、钥匙串、密码管理器，或焦点位于密码框、系统处于 Secure Input 状态时，拒绝键鼠注入。
- **人工兜底**：支持 dry-run、Esc 连按紧急停止、物理键鼠输入自动暂停、确认气泡与风险分级。
- **遵守系统边界**：不修改其他应用，不修改系统设置文件，不绕过 TCC / SIP。

## 非官方声明与 clean-room 边界

- 本项目是独立实现的 clean-room 版本，与 Skydive 官方、OpenAI 及任何模型/ASR 服务商均无关联、无合作、无背书。
- 不包含、不复制任何第三方应用的二进制、界面素材、图标、提示音、光标皮肤或反编译代码；应用图标由仓库脚本自绘生成。
- 不使用 OpenAI 官方登录、账号、订阅或私有实时协议；只调用你自行配置的 OpenAI 兼容 HTTP / WebSocket 接口。
- 仓库与应用中不内置任何个人模型、内网地址或密钥；文档里的地址与模型名均为本地占位示例。

## 已知限制与未实测项

- 真实桌面交互依赖 macOS 权限授权；未授权时应用会给出引导，不会自动绕过。
- 真实录制、系统音频、语音播报、真实键鼠注入、系统语音识别与真实 ASR 服务受系统版本、权限与设备影响，离线自测未触发真实 TCC 与硬件流程。
- 模型对推理档位、流式事件、工具调用等扩展字段的支持取决于你配置的服务实现；不支持时回退为基础兼容行为。
- `canvas`/`canvasList`/`angle`/`activate`/`dismiss` 及本地 SQLite/附件/tool 事件/任务队列/本地遥测/历史与记忆同步均为 clean-room 本地等价或推断，不接官方私有登录、WebRTC、云端历史同步；`angle` 按角度批注保守实现，非官方物理指针语义；本地遥测只测“本地模型往返耗时/帧采集耗时/动作耗时”，不冒充官方逐帧 RTT；`memoryUpdate`/`memoryUpdateChunk` 仅做本地缓冲、校验与事务应用，不连接官方记忆服务。
- 官方级标注外观为本地 clean-room 自绘近似：platter 圆角材质（渐变/内阴影/高光/微噪点/投影）、label 多行换行/行距/粗细/阴影/描边/圆角材质背景、line/path/ink 共用二次贝塞尔平滑、按采样间距推导墨迹压力与笔锋、荧光笔/橡皮视觉、克制的出现与回放动画；不复制官方 shader、字体、素材或配色文本，不声称像素级等同官方。
- `canvas` 的 `origin/size` 在本地创建独立透明无边框画布窗口（跨 Space、可缩放/移动/关闭的顶部 HUD，正文区域鼠标穿透不拦截底层点击）；未提供几何的画布仍按全屏覆盖层显示；窗口移动/缩放回写全局 `CanvasGeometry`，默认最多 32 个画布，各自独立批注/墨迹/预览/可见开关。该窗口交互仅用可注入 fake 窗口工厂与纯坐标逻辑做离线自测，真实 GUI 点击/拖拽缩放/多屏负坐标/整屏覆盖行为**未实测**。
- 本次仅实测 macOS 15.6.1 / arm64（当前 v0.5.0 离线自测 4884 项通过 / 0 失败）；x86_64 安装包与 universal 包的 x86_64 切片在本机通过 Rosetta 2 运行离线自测（4884 项通过 / 0 失败），未在真实 Intel 硬件运行；macOS 14.x 未实测；Linux 未支持。

## 从源码构建（可选）

需要 Swift 5.9+（Xcode Command Line Tools）。

```bash
# 构建可执行文件
swift build

# 运行离线自测（不访问网络、不抓屏、不注入）
.build/debug/skydive-re selftest

# 构建 ad-hoc 签名的 .app（产物位于 build/SkydiveRE.app）
./scripts/build_app.sh --adhoc

# 启动应用
open -a "$PWD/build/SkydiveRE.app"
```

其他文档：[架构说明](docs/ARCHITECTURE.md) · [API 兼容性](docs/API_COMPAT.md) · [权限说明](docs/PERMISSIONS.md) · [路线图](docs/ROADMAP.md) · [公开逆向参考资料](docs/REFERENCES.md)

开发前先查 [docs/REFERENCES.md](docs/REFERENCES.md)，主动参考公开逆向资料，不闭门造车。

## 许可证与免责声明

MIT License，版权归 Skydive RE contributors 所有。详见 [LICENSE](LICENSE)。

本项目按“现状”提供，不附带任何明示或默示担保；使用桌面自动化能力产生的风险由使用者自行承担。请遵守你所在地区、组织以及所使用的模型/ASR 服务商的条款。
