# 架构说明

## 目标与边界

ScreenPilot 是一个本地运行的 macOS 桌面代理：

- 只连接用户配置的模型服务（OpenAI 兼容 `/v1`）和可选的 ASR 服务；
- 不实现账号登录、订阅、云端同步或私有实时协议；
- 不包含官方应用的二进制、素材或反编译代码；
- 所有敏感能力（屏幕、辅助功能、麦克风、语音识别、输入监控）均遵守系统 TCC 权限模型。

## 模块与数据流

### 1. 输入与界面层（`Sources/screenpilot`）

- `ToolMain.swift`：CLI 参数解析、子命令分发、配置加载与运行循环。
- `OverlayUI.swift`、`AuxiliaryWindows.swift`、`UITheme.swift`：悬浮 Composer、设置窗口（模型配置 + 语音识别 ASR 配置）、引导页、历史/笔记/诊断等辅助窗口。
- `SelfTest.swift`：离线自测（不访问网络、不抓屏、不注入），覆盖配置校验、动作解析、安全策略、协议解析与 ASR 配置/兜底等。

### 2. 核心能力层（`Sources/ScreenPilotCore`）

- **配置**：`Config.swift` 解析模型 Base URL/模型名/API Key/超时/重试，来源优先级为设置页 > 环境变量 > 本地 config.json > 默认值；`Settings.swift` 持久化本地设置（含模型与 ASR 字段，0600）；`ASRConfiguration.swift` 提供 ASR 模式枚举、表单校验草稿、设置应用与统一配置解析（设置页 > 环境变量 > 旧配置）。
- **模型客户端**：`ModelClient.swift` 构造 OpenAI 兼容请求，解析流式 SSE 与非流式响应、动作 JSON 与重试/取消；`ActionSafetyReviewer.swift` 可选用同一接口对高风险动作做文本复核。
- **屏幕采集与录制**：`ScreenCapture.swift`、`ContinuousScreenCapture.swift`、`ScreenRecorder.swift` 使用 ScreenCaptureKit / 标准截图 API 获取画面与音视频流。
- **感知与辅助功能**：`AccessibilityService.swift`、`FocusService.swift` 查询 AX 元素树、窗口焦点与可操作控件；`PhysicalInputMonitor.swift` 检测物理键鼠输入以自动暂停任务。
- **动作与安全**：`Actions.swift`、`ActionSafetyReviewer.swift`、`InputExecutor.swift` 解析动作并进行风险分级、确认与执行；支持 dry-run 与紧急停止。
- **语音**：`ASRClient.swift`（批量 HTTP 转写）、`StreamingASRClient.swift`（流式 WebSocket + VAD）、`SystemSpeechRecognizer.swift`（公开 Speech API 的系统语音识别）、`VoiceInput.swift`（采集、传输模式选择、回退与状态）、`SpeechOutput.swift`（TTS 播报与打断）。
- **本地数据**：`NotesStore.swift`、`WorkspaceStore.swift`、`TaskCheckpoint.swift`、`SessionHistory.swift`、`InkCapture.swift` 等保存在用户本机目录。

## 模型配置与请求

- 请求默认指向 `http://127.0.0.1:3000/v1`，模型名默认 `your-model`（均为占位值，需用户自行配置）。
- 校验允许任意 `http`/`https` 的本地或自建端点，明确拒绝 `openai.com`/`chatgpt.com` 官方端点。
- API Key 只保存在本机设置/环境变量/本地配置中，日志与错误文案不输出明文。
- 请求格式兼容 `/chat/completions`（流式 SSE 与非流式）与 `/models` 连接检查；扩展字段（如 `max_tokens`、`reasoning_effort`）默认不发送，由用户配置或服务能力决定。

## 语音（ASR）通道

设置窗口「语音识别（ASR）」与统一配置解析器支持四种模式：

1. **关闭（仅文字输入）**：默认未配置状态；不请求权限，不影响文字输入与桌面操作。
2. **macOS 系统语音识别**：公开 Speech/SFSpeechRecognizer API，采集 PCM 后写临时 WAV 识别，优先 on-device；仅用户开始语音时请求权限。
3. **OpenAI 兼容整段转写**：WAV multipart `POST /v1/audio/transcriptions`（file/model/可选 language），可配置 Base URL、模型、Key、语言和超时。
4. **流式 WebSocket ASR**：16k mono s16le PCM 分块上传，接收 `ready`/`partial`/`final`/`error` 等事件，配合能量 VAD 与文本合并；可配置 WS URL、模型、协议参数（采样率/格式/声道）、超时与 VAD，并可回退整段 HTTP。

未配置或不可用时给出明确中文提示并降级为文字输入；设置页 > 环境变量 > 旧配置的优先级兼容旧用法。所有默认地址均为本地占位示例，未配置时默认关闭。

## 安全模型

1. 模型输出先按严格 JSON/动作协议解析，非法输出不会直接执行。
2. 动作经过确定性规则和可选模型复核分级；高风险动作需要确认。
3. 默认支持 dry-run、Esc 紧急停止、物理输入自动暂停。
4. 不绕过系统权限，不调用私有 TCC API，不修改系统设置或受保护应用。

## 构建与测试

- Swift Package Manager 构建；`scripts/build_app.sh` 生成 `.app` bundle 并支持稳定证书或 ad-hoc 签名。
- 图标由 `scripts/generate_app_icon.swift` 自绘生成，可复现。
- `screenpilot selftest` 为离线自测入口，不依赖网络和系统授权。
