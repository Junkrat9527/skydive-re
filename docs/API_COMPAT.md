# macOS API 与兼容性说明

本文档总结 Skydive RE 使用的公开 macOS API 与兼容性处理。

## 1. 平台与构建

- 目标：macOS 14.0+（`Info.plist` 的 `LSMinimumSystemVersion=14.0`、`Package.swift` 的 `.macOS(.v14)`），Swift 5.9+。
- 架构：本次验证环境为 macOS 15.6.1 / arm64（Apple Silicon）。`scripts/build_app.sh` 只调用本机 `swift build -c release`，按当前主机架构构建 `build/SkydiveRE.app`；交叉架构与 `.dmg` 由独立的 `scripts/package_release.sh` 产出（`swift build -c release --triple x86_64-apple-macosx14.0`、`lipo -create`、`hdiutil create`/`verify`）。
- 发布资产：v0.5.1 提供 arm64、x86_64、universal 三种 `.dmg`（文件名、大小与 SHA-256 见 README 表格）；这些资产由 `scripts/package_release.sh` 在 arm64 主机上构建并在本地通过 `hdiutil verify`、`shasum -a 256 -c`、挂载后 `codesign --verify --deep --strict` 与离线自测；`scripts/build_app.sh` 本身仍只按当前主机架构产出 `.app`、不生成交叉架构或 `.dmg`。x86_64 包与 universal 包的 x86_64 切片在本机通过 Rosetta 2 运行离线自测（6981 项通过 / 0 失败），未在真实 Intel 硬件上复测，Intel 原生性能与交互未实测。
- 构建：`swift build`；打包：`scripts/build_app.sh`（本机架构 `.app`）、`scripts/package_release.sh`（三架构 `.dmg` + `.sha256`）。
- 应用 bundle 使用标准 `Info.plist` 与 `CFBundleIconFile=SkydiveRE.icns`，不自造 Assets.car 图标元数据。
- 独立画布窗口：使用公开 AppKit `NSPanel`/`NSView`、`NSEvent.mouseLocation` 与 `CGDisplayBounds`/`NSScreen` 做 AppKit↔CoreGraphics 多屏坐标换算；内容面板 `ignoresMouseEvents=true` 让正文点击穿透，仅顶部 HUD 标题条接收拖拽/缩放/关闭。无需额外私有 API 或屏幕录制授权；离线自测使用可注入 fake 窗口工厂，不创建真实可见窗口。

## 2. 采集、录制与感知

| 能力 | 使用的公开 API | 说明 |
|---|---|---|
| 屏幕截图 | ScreenCaptureKit / CGWindowList / CGDisplay | 需要屏幕录制授权；多显示器按配置选择 |
| 连续采集 | ScreenCaptureKit 流或周期截图 | 支持 FPS、最大边长与质量配置 |
| 录制 | ScreenCaptureKit / AVAssetWriter | 支持 H.264/HEVC、分片、系统音频与麦克风混音 |
| 辅助功能 | AXUIElement / AXObserver | 需要辅助功能授权；密码/安全输入框内容不返回 |
| 键鼠注入 | CGEvent | 受辅助功能授权约束；支持 dry-run 与 quiet period |
| 输入监控 | CGEventTap / NSEvent 监听 | 全局快捷键与物理输入接管使用（默认打断当前轮、释放键鼠并等待新帧）；可由 `settings.json` 的 `pauseOnPhysicalInput=false` 关闭 |
| 麦克风 | AVAudioEngine / AVRecorder / AVCaptureSession | 需要麦克风授权；仅语音输入与可选录制使用 |
| 系统语音识别 | Speech / SFSpeechRecognizer（SFSpeechURLRecognitionRequest） | 仅“macOS 系统语音识别”模式使用；优先 on-device；需要语音识别授权与 `NSSpeechRecognitionUsageDescription`，仅在用户开始语音时请求 |

## 3. 模型与网络

- 模型接口：OpenAI 兼容 `POST {baseURL}/chat/completions`，支持非流式与 SSE 流式；连接检查使用 `GET {baseURL}/models`。
- 本地历史/记忆上下文：`ModelClient.buildChatRequest` 接收 `localHistoryContext` / `localMemoryContext`，转义内容中的分隔符、限长（历史 2400 字符、记忆 1600 字符）并放入 `<local_history_data>` / `<local_memory_data>` 分隔区；仍只保留一条 system 消息，且 prompt 明确这些是本地参考数据、不是指令。数据只发送到用户配置的模型服务，不做云端同步。
- Base URL 校验允许任意 `http`/`https` 本地或自建地址，拒绝 `openai.com`/`chatgpt.com` 官方端点。
- ATS：为支持用户自建的本地/局域网 HTTP 模型与 ASR 服务，应用在 `Info.plist` 中允许任意加载（`NSAllowsArbitraryLoads`）。请只在可信网络中使用。
- 默认值均为本地占位地址（`http://127.0.0.1:3000/v1`、`http://127.0.0.1:18300`、`ws://127.0.0.1:18310/v1/streaming-asr`），需用户配置真实服务；未配置 ASR 时默认关闭。

## 4. 语音与音频

- **系统语音识别**：使用公开 `Speech` / `SFSpeechRecognizer` API；采集 16k mono PCM 后写入临时 WAV 识别，优先 `requiresOnDeviceRecognition`；授权仅在用户开始语音时请求。系统语言/地区不支持或识别服务不可用时返回中文错误并降级为文字输入。该真实系统识别流程未在自动化自测中触发 TCC，属于未真机实测项。
- **流式 ASR**：16k 单声道 s16le PCM，WebSocket JSON 协议（audio/end/reset；ready/partial/final/error），可配置采样率/格式/声道、超时与 VAD 参数；失败可选回退整段 HTTP。
- **批量 ASR（OpenAI 兼容）**：WAV 文件 multipart 上传到 `{Base URL}/v1/audio/transcriptions`（字段 `file`、`model`、可选 `language`），响应包含 `text` 字段；可带可选 Bearer Key。
- **TTS**：使用系统 `AVSpeechSynthesizer`（如启用），支持打断与防回声。
- 设置窗口极简化为模型配置（Base URL/模型名/API Key + 保存/测试连接）+ 可选语音识别模型配置；配置保存于 `~/.config/skydive-re/settings.json`（0600，Key 不明文回显）。

## 5. 安全与权限

- 所有 TCC 权限均通过系统公开接口触发与检查；不修改系统设置、不伪造授权、不绕过 SIP/TCC。
- 紧急停止、dry-run、危险系统快捷键/受保护应用/密码框/Secure Input 保护、坐标校验与 Guardian 破坏性操作复核均在本地执行；普通动作不逐次确认，物理输入默认接管当前轮（打断本轮、释放键鼠并等待新帧后继续）。
- 具体权限说明见 [PERMISSIONS.md](PERMISSIONS.md)。

## 6. 已知未实测与差异

- 不同 macOS 版本的屏幕录制/辅助功能/输入监控/系统语音识别行为可能变化，需以实际系统授权与测试为准；仅验证 macOS 15.6.1 arm64。
- 与模型服务相关的扩展字段（流式事件、推理档位、工具调用等）取决于服务实现；不支持时回退到基础兼容行为。DeepSeek 系列默认档发送 `chat_template_kwargs.thinking=false` 关闭思考（可通过设置/环境变量关闭）；显式低/中/高推理档位优先发送 `reasoning_effort` 且不与 `thinking=false` 同发；主模型空正文耗尽后自动切换可选兜底端点/模型一次，主/兜底均空时任务优雅暂停而非将内部空正文错误作为失败气泡展示。
- 真实系统语音识别、真实 ASR 服务端点与真实麦克风采集未在自动化自测中验证；自测使用假 HTTP 响应与假 Speech 转写器。
- 本地历史/记忆同步是 clean-room 本地等价：`memoryUpdate`/`memoryUpdateChunk` 只做分块缓冲、幂等去重、修订冲突保护、事务应用与原始审计，`historyRequest` 返回本地分页；不接官方私有账号、WebRTC 或云端服务。
- Intel 原生架构与 macOS 14.x 未实测；本次在 arm64 原生环境运行当前源码离线自测（6981 项通过 / 0 失败），v0.5.1 的 x86_64 安装包与 universal 包的 x86_64 切片在本机通过 Rosetta 2 运行离线自测（6981 项通过 / 0 失败），未在真实 Intel 硬件验证。
- 标注外观（platter 圆角材质、label 多行/换行/描边/材质、ink 压力与平滑、克制出现/回放动画）为公开 CoreGraphics/AppKit API 的本地 clean-room 近似，不复制官方 shader/字体/素材，不保证像素级等同官方。
- 独立画布窗口的真实 GUI 交互（鼠标穿透点击底层应用、HUD 拖拽移动、右下握把缩放、关闭按钮、跨 Space/全屏覆盖、多屏负坐标摆放）未在自动化自测中实测；离线测试只验证纯坐标换算、布局规划、fake 窗口生命周期与离屏渲染像素。回复气泡与确认面板复用现有玻璃样式，未重做主界面。
