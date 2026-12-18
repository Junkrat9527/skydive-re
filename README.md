# Skydive RE

> 开源、可自托管的桌面 AI 操作助手（macOS 原生 + Windows x64 安装包）。用屏幕理解、辅助功能树和语音输入，驱动你自行配置的 OpenAI 兼容模型，在安全边界内完成桌面任务。

[![GitHub Release](https://img.shields.io/github/v/release/Junkrat9527/skydive-re)](https://github.com/Junkrat9527/skydive-re/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

![Skydive RE 界面演示：顶部输入任务、自动写入并批注文档、配置模型与语音识别、展开更多面板](docs/assets/demo.gif)

> **合成界面演示动画（示例数据，非实机录屏）**：按应用真实界面布局与文案复刻渲染，实际界面与行为以当前版本为准。也可[下载高清 MP4](docs/assets/demo.mp4)。

当前提供 macOS 14+（arm64 / x86_64 / universal）与 Windows 10 2004+ / 11 x64 两个平台；Windows 版为同仓库 clean-room 独立实现，安装包已发布但尚未在真实 Windows 实机验证。Linux 未支持。

**立即下载：** [最新版本（GitHub Releases）](https://github.com/Junkrat9527/skydive-re/releases/latest) — macOS 安装包（.dmg，支持 Apple Silicon 与 Intel）与 Windows x64 安装包（.exe，未签名），当前版本 `v0.4.0`

> Skydive RE 是一个 **clean-room、独立实现、非官方** 的桌面代理应用。与 Skydive 官方、OpenAI 及任何模型/ASR 服务商均无关联、无合作、无背书；不包含、不复制任何第三方应用的二进制、界面素材或私有协议。

## 这是什么

Skydive RE 是一个原生桌面 AI 操作助手：macOS 版基于 Swift/AppKit，Windows x64 版基于 clean-room 独立实现的 C#/.NET 8 (WPF)。它能“看着屏幕、听懂人话、直接帮你操作电脑”。它把屏幕截图、辅助功能元素树和可选的语音输入交给你自己配置的 OpenAI 兼容模型，由模型以流式命令驱动点击、输入、窗口聚焦、剪贴板、打开 URL 等桌面操作，并在本机保存任务上下文与笔记。

应用不内置账号体系、模型或 API Key，也不使用任何官方端点；你提供模型服务（以及可选的语音识别服务），Skydive RE 负责把任务循环、权限与安全边界跑起来。

## 核心功能

- **实时流式任务循环**：截图 → 模型流式输出 → 解析动作 → 执行 → 观察新画面，持续多轮直到任务完成。
- **边接收边执行**：模型输出按行解析，收到一条动作即可推进，不必等待整段回答结束。
- **本地上下文**：任务历史、检查点恢复、Markdown 笔记库和工作区状态保存在本机，并支持把笔记注入模型上下文。
- **连续画面理解**：按需截图、连续采集、多显示器选择、画面变化指纹与门控。
- **桌面操作**：点击、拖拽、滚轮、键盘输入、快捷键、窗口聚焦、剪贴板、辅助功能元素查询与操作、打开 URL。
- **原生桌面界面**：macOS 为 AppKit 悬浮 Composer、菜单栏、设置窗口、首次引导、历史/笔记/诊断窗口；Windows 为 WPF 中文界面（尚未在真实 Windows 实机验证）。
- **模型配置**：在设置里填写 OpenAI 兼容接口的 Base URL、模型名称、API Key、请求超时与重试次数，并支持「测试连接」。
- **语音识别（ASR）**：支持关闭、macOS 系统语音识别、OpenAI 兼容整段转写、流式 WebSocket 四种模式，可按住快捷键说话。
- **桌面手绘**：批注覆盖层与笔迹回放库，支持边看边画、边画边讲。
- **录制**：屏幕、麦克风与系统音频录制（H.264 / HEVC）。
- **安全护栏**：dry-run、紧急停止、物理键鼠输入自动暂停、确认气泡、风险分级与密码框保护。

## 下载与安装

前往 **[GitHub Releases](https://github.com/Junkrat9527/skydive-re/releases/latest)** 下载对应平台的安装包（当前版本 `v0.4.0`）。

### macOS 安装包（arm64 / x86_64 / universal）

| 你的 Mac | 下载文件 | 大小 | SHA-256 |
|---|---|---|---|
| Apple Silicon（M1 / M2 / M3 / M4 等） | `SkydiveRE-0.4.0-macOS-arm64.dmg` | 4,169,676 字节 | `5b5a43f7eab0592551494d249fc8f35c115543390f0f22506e41c53ac709386c` |
| Intel（x86_64） | `SkydiveRE-0.4.0-macOS-x86_64.dmg` | 4,396,795 字节 | `e2893633ac57c9d8ed6a47e2084dea1c729c95ed773bd40b08dd7ae15ed2d792` |
| 不确定架构，或希望一个包通用 | `SkydiveRE-0.4.0-macOS-universal.dmg` | 7,101,219 字节 | `ba57683f3bab7bcade45f6dc062f735ec47e7f32b94a771dd387e1c87c3a14f4` |

每个 `.dmg` 都有同名的 `.sha256` 校验文件，可在 Release 资产中一并下载。不知道自己的 Mac 是什么芯片：点屏幕左上角苹果菜单 →「关于本机」，看到「芯片 Apple M…」选 arm64；看到「处理器 Intel」选 x86_64。

### macOS 安装步骤

1. 下载对应架构的 `.dmg`，双击打开磁盘映像。
2. 将 `SkydiveRE.app` 拖入「应用程序（Applications）」文件夹，然后推出磁盘映像。
3. **首次打开**：本发布包使用 ad-hoc 签名，**未经 Apple 公证**。请在 Finder 中右键（或按住 Control 点击）`SkydiveRE.app`，选择「打开」，再在弹窗中确认「打开」。若仍被系统阻止，可到 **系统设置 → 隐私与安全性** 点击「仍要打开」。
4. 首次使用相关功能时，按系统提示授予所需权限。

> 也可以把 `SkydiveRE.app` 放在其他目录直接运行；放到「应用程序」只是更方便管理。

### Windows 安装包（x64）

Windows 版与 macOS 版同仓库、同版本号（当前 `v0.4.0`），是 clean-room 独立实现的 C#/.NET 8 (WPF) 桌面应用。下载入口：[GitHub Releases 最新版本](https://github.com/Junkrat9527/skydive-re/releases/latest)。

| 你的 Windows | 下载文件 | 大小 | SHA-256 |
|---|---|---|---|
| Windows 10 2004+ / 11 x64（推荐安装器） | `SkydiveRE-0.4.0-Windows-x64-Setup.exe` | 55,470,151 字节 | `eeefbe00772ee01ccaff2ce0539e06d0faa3f50ac05658927cbcd7c2fea7bdde` |
| 不想安装、解压即用 | `SkydiveRE-0.4.0-Windows-x64-Portable.zip` | 79,896,230 字节 | `9dc7b4ff0523adfb445cfa9f006cc72c6911df0c9b28aa2d27e45e00cc1c02de` |

每个文件都有同名 `.sha256` 校验文件，可在 Release 资产中一并下载。

**安装步骤：**

1. 下载并双击 `SkydiveRE-0.4.0-Windows-x64-Setup.exe`。它是 Inno Setup 生成的**图形化安装向导**（默认弹出向导窗口，可选择安装目录、是否创建桌面快捷方式与安装后启动；不是命令行/静默安装器），默认安装到 Program Files，也可选择仅当前用户安装。
2. **安装包未签名**（无 Authenticode 证书），Windows SmartScreen 可能提示「Windows 已保护你的电脑」。点击「更多信息」→「仍要运行」即可；建议先用 `.sha256` 核对文件完整。
3. 卸载可在「设置 → 应用」或开始菜单中执行；**卸载不会删除**你的设置、历史与笔记（保存在 `%APPDATA%\SkydiveRE` 与 `%LOCALAPPDATA%\SkydiveRE`）。
4. 便携版解压后直接运行目录中的 `SkydiveRE.exe`。

**系统要求：** Windows 10 版本 2004（build 19041）及以上 / Windows 11，x64。

> **验证状态**：本安装包由 GitHub Actions `windows-latest` 构建，CI 完成了 Release 编译、58 项 Core 单元测试、self-contained 发布、CLI 自检与 Inno Setup 编译；**未在真实 Windows 实机上验证 GUI、抓屏、键鼠注入、录屏、语音硬件与多屏 DPI**。详见 [docs/WINDOWS_PORT.md](docs/WINDOWS_PORT.md)。

### 系统要求

- **最低系统版本：macOS 14.0**（`LSMinimumSystemVersion = 14.0`）
- **架构**：Apple Silicon（arm64）与 Intel（x86_64）均提供独立安装包，另提供 universal 通用包
- **实际验证环境**：macOS 15.6.1、arm64（Apple Silicon）原生运行；x86_64 二进制及 universal 包的 x86_64 切片已在本机通过 Rosetta 2 运行离线自测（3169 项通过 / 0 失败），**但未在真实 Intel 硬件上运行验证**；macOS 14.x 未实测
- 本表的 macOS 发布版不支持 Windows / Linux。Windows x64 使用仓库 `main` 分支中的 clean-room C#/.NET 8 实现，提供独立安装包（见上文「Windows 安装包」），尚未做真实 Windows 实机验证，详见 [docs/WINDOWS_PORT.md](docs/WINDOWS_PORT.md)。

### Windows 版实现说明（已合并到 main）

`windows-port` 分支已合并进 `main`，Windows 代码、CI 工作流与文档都在主分支中：

- `windows/src/SkydiveRE.Core`：跨平台 `net8.0` 核心（动作解析、流式模型客户端、安全门/复核、工作区、ASR 协议、任务引擎）。
- `windows/src/SkydiveRE.Windows`：WPF Windows 应用（中文界面、抓屏、SendInput、UIA、托盘、批注覆盖层、语音/录制等原生层）。
- `windows/installer/SkydiveRE.iss`：Inno Setup 安装器配置（生成 `SkydiveRE-0.4.0-Windows-x64-Setup.exe`；另生成便携 zip）。
- `windows/tests/SkydiveRE.Core.Tests`：58 项 xUnit 离线测试。
- `.github/workflows/windows-ci.yml`：`windows-latest` 上执行 Release 构建、测试、self-contained win-x64 发布、CLI 自检、安装器与便携 zip 构建，并上传 `skydive-windows-installer` 制品；推送 `v*` tag 时自动把安装器附加到对应 GitHub Release。

Windows 版已补齐 WGC 抓屏 + GDI 回退、Media Foundation MP4（H.264/HEVC + AAC，失败回退 MJPEG AVI + 并排 WAV）、WinRT 系统语音优先（SAPI 回退）、Windows Hello 可选确认、全形状桌面批注、托盘/热键/单实例/开机启动与权限引导；**仍未在真实 Windows 桌面做 GUI、键鼠、录屏、语音硬件与多屏 DPI 实机验证，不能称为全功能已验证**；详情、对齐审计、构建命令与已知限制见 [docs/WINDOWS_PORT.md](docs/WINDOWS_PORT.md)。

### 校验下载文件（可选）

将 `.dmg` 与同名 `.sha256` 放在同一目录，执行（以 arm64 为例）：

```bash
shasum -a 256 -c SkydiveRE-0.4.0-macOS-arm64.dmg.sha256
```

输出 `OK` 即表示文件完整。也可以直接运行 `shasum -a 256 SkydiveRE-0.4.0-macOS-arm64.dmg`，与上表或 Release 页面公布的校验值比对。

Windows 安装包（PowerShell，以 Setup 为例）：

```powershell
$line = Get-Content .\SkydiveRE-0.4.0-Windows-x64-Setup.exe.sha256
$hash = (Get-FileHash .\SkydiveRE-0.4.0-Windows-x64-Setup.exe -Algorithm SHA256).Hash.ToLower()
$line -eq "$hash  SkydiveRE-0.4.0-Windows-x64-Setup.exe"
```

输出 `True` 即表示文件完整。

## 首次配置

Skydive RE 不内置任何模型账号或密钥。安装后打开应用，进入 **设置** 完成配置。

### 模型配置（设置 → 模型配置）

| 配置项 | 说明 |
|---|---|
| Base URL | OpenAI 兼容接口地址，例如 `http://127.0.0.1:3000/v1` 或你自己的 HTTPS 服务；不接受 OpenAI/ChatGPT 官方端点 |
| 模型名称 | 你的服务实际提供的模型名 |
| API Key | 仅保存在本机设置文件中，界面不回显已保存的 Key；留空保存保持原值，也可显式清除 |
| 请求超时 | 1–600 秒，默认 60 |
| 最大重试次数 | 0–5，默认 2 |

填写后可点击「测试连接」发起一次只读连通性检查。macOS 版配置保存在 `~/.config/skydive-re/settings.json`（文件权限 `0600`）；Windows 版保存在 `%APPDATA%\SkydiveRE\settings.json`（API Key 经 Windows DPAPI 加密），API Key 不会写入日志或错误提示。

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
- 仅实测 macOS 15.6.1 / arm64；x86_64 切片通过 Rosetta 2 自测但未在真实 Intel 硬件运行；macOS 14.x 未实测；Windows x64 安装包已发布但仅经 CI 编译/单测/CLI 自检，未做真实 Windows GUI、抓屏、键鼠、录屏、语音与多屏实机验证；Linux 未支持。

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

其他文档：[架构说明](docs/ARCHITECTURE.md) · [API 兼容性](docs/API_COMPAT.md) · [权限说明](docs/PERMISSIONS.md) · [路线图](docs/ROADMAP.md)

## 许可证与免责声明

MIT License，版权归 Skydive RE contributors 所有。详见 [LICENSE](LICENSE)。

本项目按“现状”提供，不附带任何明示或默示担保；使用桌面自动化能力产生的风险由使用者自行承担。请遵守你所在地区、组织以及所使用的模型/ASR 服务商的条款。
