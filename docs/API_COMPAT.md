# macOS API 与兼容性说明

本文档总结 ScreenPilot 使用的公开 macOS API 与兼容性处理。

## 1. 平台与构建

- 目标：macOS 14.0+（`Info.plist` 的 `LSMinimumSystemVersion=14.0`、`Package.swift` 的 `.macOS(.v14)`），Swift 5.9+。
- 架构：当前验证环境为 macOS 15.6.1 / arm64；构建脚本按本机架构产出，未生成 universal binary，Intel 未实测。
- 构建：`swift build`；打包：`scripts/build_app.sh`。
- 应用 bundle 使用标准 `Info.plist` 与 `CFBundleIconFile=ScreenPilot.icns`，不自造 Assets.car 图标元数据。

## 2. 采集、录制与感知

| 能力 | 使用的公开 API | 说明 |
|---|---|---|
| 屏幕截图 | ScreenCaptureKit / CGWindowList / CGDisplay | 需要屏幕录制授权；多显示器按配置选择 |
| 连续采集 | ScreenCaptureKit 流或周期截图 | 支持 FPS、最大边长与质量配置 |
| 录制 | ScreenCaptureKit / AVAssetWriter | 支持 H.264/HEVC、分片、系统音频与麦克风混音 |
| 辅助功能 | AXUIElement / AXObserver | 需要辅助功能授权；密码/安全输入框内容不返回 |
| 键鼠注入 | CGEvent | 受辅助功能授权约束；支持 dry-run 与 quiet period |
| 输入监控 | CGEventTap / NSEvent 监听 | 需要输入监控授权，仅用于检测物理输入并暂停任务 |
| 麦克风 | AVAudioEngine / AVRecorder / AVCaptureSession | 需要麦克风授权；仅语音输入与可选录制使用 |
| 系统语音识别 | Speech / SFSpeechRecognizer（SFSpeechURLRecognitionRequest） | 仅“macOS 系统语音识别”模式使用；优先 on-device；需要语音识别授权与 `NSSpeechRecognitionUsageDescription`，仅在用户开始语音时请求 |

## 3. 模型与网络

- 模型接口：OpenAI 兼容 `POST {baseURL}/chat/completions`，支持非流式与 SSE 流式；连接检查使用 `GET {baseURL}/models`。
- Base URL 校验允许任意 `http`/`https` 本地或自建地址，拒绝 `openai.com`/`chatgpt.com` 官方端点。
- ATS：为支持用户自建的本地/局域网 HTTP 模型与 ASR 服务，应用在 `Info.plist` 中允许任意加载（`NSAllowsArbitraryLoads`）。请只在可信网络中使用。
- 默认值均为本地占位地址（`http://127.0.0.1:3000/v1`、`http://127.0.0.1:18300`、`ws://127.0.0.1:18310/v1/streaming-asr`），需用户配置真实服务；未配置 ASR 时默认关闭。

## 4. 语音与音频

- **系统语音识别**：使用公开 `Speech` / `SFSpeechRecognizer` API；采集 16k mono PCM 后写入临时 WAV 识别，优先 `requiresOnDeviceRecognition`；授权仅在用户开始语音时请求。系统语言/地区不支持或识别服务不可用时返回中文错误并降级为文字输入。该真实系统识别流程未在自动化自测中触发 TCC，属于未真机实测项。
- **流式 ASR**：16k 单声道 s16le PCM，WebSocket JSON 协议（audio/end/reset；ready/partial/final/error），可配置采样率/格式/声道、超时与 VAD 参数；失败可选回退整段 HTTP。
- **批量 ASR（OpenAI 兼容）**：WAV 文件 multipart 上传到 `{Base URL}/v1/audio/transcriptions`（字段 `file`、`model`、可选 `language`），响应包含 `text` 字段；可带可选 Bearer Key。
- **TTS**：使用系统 `AVSpeechSynthesizer`（如启用），支持打断与防回声。
- 设置窗口提供所有 ASR 模式与字段配置；配置保存于 `~/.config/screenpilot/settings.json`（0600，Key 不明文回显）。

## 5. 安全与权限

- 所有 TCC 权限均通过系统公开接口触发与检查；不修改系统设置、不伪造授权、不绕过 SIP/TCC。
- 紧急停止、确认气泡、dry-run 与动作分级均在本地执行。
- 具体权限说明见 [PERMISSIONS.md](PERMISSIONS.md)。

## 6. 已知未实测与差异

- 不同 macOS 版本的屏幕录制/辅助功能/输入监控/系统语音识别行为可能变化，需以实际系统授权与测试为准；仅验证 macOS 15.6.1 arm64。
- 与模型服务相关的扩展字段（流式事件、推理档位、工具调用等）取决于服务实现；不支持时回退到基础兼容行为。
- 真实系统语音识别、真实 ASR 服务端点与真实麦克风采集未在自动化自测中验证；自测使用假 HTTP 响应与假 Speech 转写器。
- Intel 架构与 macOS 14.x 未实测。
