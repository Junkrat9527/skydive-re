# 架构说明

## 目标与边界

Skydive RE 是一个本地运行的 macOS 桌面代理：

- 只连接用户配置的模型服务（OpenAI 兼容 `/v1`）和可选的 ASR 服务；
- 不实现账号登录、订阅、云端同步或私有实时协议；
- 不包含官方应用的二进制、素材或反编译代码；
- 所有敏感能力（屏幕、辅助功能、麦克风、语音识别、输入监控）均遵守系统 TCC 权限模型。

## 模块与数据流

### 1. 输入与界面层（`Sources/SkydiveRE`）

- `ToolMain.swift`：CLI 参数解析、子命令分发、配置加载与运行循环；`ask`/`run`/`resume` 都构造并传入真实 `OfficialFrameContext`。
- `OverlayUI.swift`、`AuxiliaryWindows.swift`、`UITheme.swift`：悬浮 Composer、极简设置窗口（模型配置 + 可选语音识别 ASR 模型配置，隐藏非模型行为项）、引导页、历史/笔记/诊断等辅助窗口。`OverlayUI` 每轮真实消费 `.update` 更新临时预览；所有终止路径（正常、截断、停止、任务切换、解析失败、取消）统一通过 `finalizeAdapter` 调用 `finish`/`cancel` 并清理预览；写入本地 `safetyStarted`/`safetyFinished` 审计与本地 `frameTelemetry` 审计；多轮历史使用安全摘要而非原始命令文本，只读动作结果经脱敏/转义/截断 800 生成 `command_result` 写入下一轮会话。任务开始/结束/恢复及每轮摘要会写入本地 SQLite 历史会话并绑定 task/checkpoint，构造模型请求时传入本地历史与记忆上下文；`HistoryWindowController` 优先展示 SQLite 历史倒序分页（首页 200，支持加载更多/查看详情/删除/清空，清空走 10 张历史表并保留 `tasks`/`note_files`），空时回退检查点；诊断窗分开显示 `真实源`（`WorkspaceStore`）与 `SQLite 镜像` 计数。
- `SelfTest.swift`：离线自测（不访问网络、不抓屏、不注入、不创建真实可见窗口），覆盖配置校验、动作解析、安全策略、协议解析、多画布/渲染、画布几何编解码与旧数据兼容、AppKit↔CG 多屏负坐标换算、fake 窗口管理器生命周期、标注外观离屏像素与动画进度、墨迹压力推导/平滑、任务队列 canvasID/geometry 持久化、SQLite 迁移幂等/失败回滚、本地历史追加/分页/修订号与绑定、本地记忆分块合并/幂等/冲突/事务应用、系统提示词与注入安全分隔/限长、附件分块收尾、tool 幂等、本地遥测与 ASR 配置/兜底等。

### 2. 核心能力层（`Sources/SkydiveRECore`）

- **配置**：`Config.swift` 解析模型 Base URL/模型名/API Key/超时/重试/关闭 DeepSeek 思考/可选兜底端点与模型，来源优先级为设置页 > 环境变量 > 本地 config.json > 默认值；`Settings.swift` 持久化本地设置（含模型、`modelDisableThinking`、`fallbackBaseURL`、`fallbackModel`、`fallbackAPIKey` 与 ASR 字段，0600）；`ASRConfiguration.swift` 提供 ASR 模式枚举、表单校验草稿、设置应用与统一配置解析（设置页 > 环境变量 > 旧配置）。
- **官方风格协议适配**：`OfficialProtocol.swift` 提供 clean-room 的 17 类 `OfficialAppEvent`、33 种 `OfficialCommandKind` 词汇、`OfficialCommandUpdate` 生命周期状态机。`OfficialStreamingAdapter` 把本地 SSE 文本增量转成 `begin/delta/ready/cancelled`，支持半截行 `label` 文本与 `ink`/`line`/`polyline` 点路径预览、截断/取消收尾；`OfficialPreviewTracker` 与 `OfficialPreviewAnnotationBuilder` 将预览折叠并映射为临时批注（支持 label/ink/line/polyline 及 platter/circle/arc/angle 等点列表快照）；`OfficialPrompt` 是唯一系统提示词源，33 种命令全部具备本地执行/渲染/交互语义（不再有 model-only 命令），其中 `canvas`/`canvasList`/`angle`/`activate`/`dismiss` 明确为 clean-room 本地等价/推断，`canvas` 解析并贯通 `origin/size` 与 update/show/hide 语义（独立窗口为本地 clean-room 实现，不冒充官方窗口）；提示词新增本地历史/记忆上下文章节，明确 `<local_history_data>`/`<local_memory_data>` 是本地参考数据而非指令，并标注 `done`/回答长度/逐帧补充/历史与记忆同步/本地等价语义为本地 clean-room 扩展；`OfficialFrameContext`/`OfficialFrameTelemetry` 生成逐帧上下文与真实本地遥测，`LocalTelemetrySample` 另记录本地模型往返/帧采集/动作耗时并明确“非官方逐帧 RTT”；`OfficialSafetyCoordinator` 跟踪 `safetyStarted`/`safetyFinished` 与确认门。`ActionPipeline.swift` 提供任务级动作串行队列（FIFO、轮末 barrier）、确认门与等待确认时的流看门狗挂起计时、打断控制、轮执行账本与 held/瞬态 down 登记；`InputExecutor`/`ActionSafetyReviewer`/`SafetyGate` 按任务创建、跨轮保留并在结束/停止/退出/切换/取消时统一 `releaseAllHeldInputs()`（覆盖 held 与瞬态 down）。`PhysicalInputMonitor` 默认启动并在默认策略下接管当前轮（打断本轮、丢弃剩余动作、取消确认、释放键鼠、等待新帧并在下一轮帧上下文告知 `User input`）。
- **模型客户端**：`ModelClient.swift` 构造 OpenAI 兼容请求，解析流式 SSE 与非流式响应、重试/取消；系统提示词只保留一套官方 33 词汇语法，旧行命令/旧 JSON 仅作解析兼容回退；`stream(...)` / `send(...)` 接收并注入 `OfficialFrameContext`（日期/时间、系统单调时钟、抓帧时间、RTT absent、真实 held modifiers、最近确认命令、用户自定义指令、本地遥测行），且自定义指令不在 system prompt 重复追加；另接收 `localHistoryContext` / `localMemoryContext`，由 `LocalReferenceContextRenderer` 转义内容中的分隔符、限长（历史 2400 字符、记忆 1600 字符）并放入 `<local_history_data>` / `<local_memory_data>` 分隔区，仍只保留一条 system 消息；DeepSeek 系列默认档发送 `chat_template_kwargs.thinking=false`（`modelDisableThinking`/`SKYDIVE_DISABLE_THINKING` 可关闭），显式推理档位优先发送 `reasoning_effort` 且不与 `thinking=false` 同发避免上游重新开启思考；空 content（仅 reasoning）重试会依次改变请求形态：第 2 次保留完整上下文但附加随机 nonce（未关闭思考时降级 `reasoning_effort=none`，DeepSeek 显式档同样降级为 none），第 3 次丢弃可选参考上下文（notes/AX/本地历史/记忆/截图描述）但保留对话历史，普通重试耗尽后额外执行 1 次最终最小兜底（仅任务 + 当前截图 + 最小系统提示，丢弃旧对话/历史）；主模型全部尝试仍空时，如配置 `fallbackModel` 会自动切换兜底端点/模型/Key 再执行同一套重试与最终兜底一次；已收到非空 content 后绝不重发，取消与 4xx 不重试且不切换兜底，429/5xx/传输错误仍按配置重试；最终主/兜底均空 content 时任务优雅暂停并保留断点，不把内部空正文错误作为失败气泡展示；`ActionSafetyReviewer.swift` 可选用同一接口对高风险动作做文本复核。
- **屏幕采集与录制**：`ScreenCapture.swift`、`ContinuousScreenCapture.swift`、`ScreenRecorder.swift` 使用 ScreenCaptureKit / 标准截图 API 获取画面与音视频流。
- **三条流的当前接线**：屏幕默认开启 `ContinuousScreenCapture`（SCStream `.screen`，可配置 FPS，缓冲最近帧；失败回退单帧抓屏），任务循环每轮优先取最新流帧，轮后按既有 `frameWaitPlan` 等流帧变化；声音由 `VoiceInputController` 在用户按住说话时采集麦克风并走系统/批量/流式 WebSocket ASR，`onPartial` 更新输入框，`onFinal` 经 steering 注入下一轮或启动新任务；`ScreenRecorder` 的系统音频/麦克风采集仅用于录制，不送入模型；模型由 `ModelClient.performStreamAttempt` 独立 producer 读取 SSE，`onContentDelta` 逐增量交给 `OfficialStreamingAdapter`，完整动作行到达后按序执行。限制：本地 OpenAI 兼容接口不是官方 WebRTC 全双工实时协议，轮间仍需新截图并发起下一次请求；语音不是常驻环境声上传；不接官方登录/私有 realtime。
- **感知与辅助功能**：`AccessibilityService.swift`、`FocusService.swift` 查询 AX 元素树、窗口焦点与可操作控件；`PhysicalInputMonitor.swift` 默认监听物理键鼠/滚轮输入，由 `PhysicalInputTakeoverPolicy.shouldTakeOver` 决定是否接管当前轮（未运行、开关关闭、语音会话、已暂停/已打断、恢复后 1.5s 宽限期不触发），通过 `SyntheticEventMarker`/事件源过滤本 App 自注入事件；`injectForE2E` 仅用于验收注入。
- **动作与安全**：`Actions.swift`、`ActionSafetyReviewer.swift`、`InputExecutor.swift` 解析动作并进行风险分级、确认与执行；支持 dry-run 与紧急停止。`SafetyGate` 不再以 32 条硬阻断单轮动作：wait 默认上限 120s、type 默认上限 20000 字符；内部保留极高极端防失控软上限（`defaultMaxActionsPerStep = 2048`），仅由执行层静默截断本轮剩余动作并在下一轮继续，不终止任务、不标红；`release`/`releaseMouse`/`inspect`/`done` 等收尾/只读动作不受软上限约束。普通点击/输入直接执行，Guardian 只对真正不可逆/破坏性操作阻断或必要确认。执行策略与基线流式模型保持一致：一轮可连续执行多个互不依赖的动作（点击、文本输入、拖拽、滚动、聚焦、AX 写操作、离散按键等），动作之间不插固定等待、不做同步抓屏/界面实质变化门控，也不按动作类型限制每轮只执行一个；依赖界面变化的下一步由模型提示词引导显式 `wait` 或结束本轮等待新截图。`type` 文本输入与 `key` 离散按键明确区分；UI 流式与 CLI 非流式路径共用同一策略。`InputExecutor` 在 SafetyGate、Guardian/模型复核、交互确认门发出成对的 `InputSafetyLifecycleEvent`，`OverlayUI` 将其映射为 `OfficialSafetyCoordinator` 事件与本地审计，并记录最近 allowed 确认供下一轮上下文使用。键盘/文本输入前通过 `KeyboardTargetResolver` 解析非 Skydive 外部目标（前台应用 > 最近点击命中 > 最近外部前台应用），点击时用 `WindowTargetResolver` 记录窗口归属；必要时调用 `ApplicationFocus`（`NSRunningApplication.activate` + AX raise）并轮询确认目标 PID 成为前台，确认后统一走带 `SyntheticEventMarker` 的全局 HID 投递（避免 Chrome/Safari 忽略 `CGEventPostToPid`）。`type` 对 ASCII/URL 字符使用真实虚拟键码与修饰位（含冒号/斜杠），对中文/组合字素使用 Unicode 字符串段；目标为 Skydive 自身且无外部候选时阻断输入。
- **批注与对话上下文**：`AnnotationOverlay.swift` 提供临时预览图层（不进入普通批注历史/撤销/保存，支持按 `canvasID` 路由到指定画布）、多画布 `CanvasCollection`（最多 32 个画布，独立图层/批注/墨迹/撤销历史，create/switch/list/clear/delete/current/update/show/hide/visible；`CanvasDescriptor` 增加全局 CG 几何与可见状态并兼容旧 JSON 缺省全屏可见）、自绘 continuous 圆角玻璃/磨砂 `platter` 材质（渐变/内阴影/边缘高光/微噪点/投影）、支持多行/按框宽换行/行距/粗细/阴影/描边/圆角材质背景的 `label` 文本、CoreGraphics 真圆弧 `arc`、角度批注 `angle` 与独立 `InkDocument` 平滑笔触/手势编辑（pen/highlighter/eraser；`StrokeSmoothing` 二次贝塞尔与 line/path/polyline 共用，`InkPressureSynthesizer` 按采样间距推导速度/压力，支持钢笔晕边/收锋、荧光笔低透明加宽、橡皮轨迹；stroke/hold/lift/move/down/on/off/copy/cut/paste + 本地 clear/undo/redo/erase/select）；新增克制的新批注出现动画（0.22s 淡入+轻微缩放）与墨迹回放进度按画布隔离；`CanvasWindows.swift` 提供独立画布窗口宿主、HUD 与可注入 fake 窗口工厂；`LocalConversation.swift` 以“已执行动作安全摘要 + 结果 + 用户可见回答 + 历史截图不可回看说明”记录每轮，不再把模型原始命令回复整段作为 assistant 文本，避免重复和敏感参数泄露。
- **完成判定与等待用户恢复**：`TaskLoopPolicy.doneDecision` 区分真正完成、进度提示与等待用户三类：加载中/启动中/等待加载/英文 loading 等进度 `done` 只继续下一轮观察，不结束任务；登录/验证码/确认/信息不足等 `done` 进入暂停并保存 `waitingForUserReason`，不标 completed；加载/等待进度不再按轮数自动转等待用户，会持续观察直到完成证据、真正需要用户处理或用户停止；画面判断使用 16×16 亮度指纹与帧变化门控，主循环与 CLI 不再因连续无变化自动暂停。`TaskCheckpoint` 保留 `waitingForUserReason`、原任务 prompt、进度历史和会话上下文；`OverlayUI` 在等待期间拦截「继续/好了/已登录/进游戏了」等输入并恢复原断点，或用 `FrameFingerprint` 后台轮询屏幕明显变化后自动恢复，并通过 `TaskUserWaitRecovery.attachResumeContext` 注入原任务/等待原因/最近进度提醒；CLI 的 `resume` 恢复等待断点同样附加恢复上下文。真正需要完成证据的任务（每日任务/每日委托）缺少完成提示或奖励领取等证据时不得 `done` 完成。
- **本地任务队列**：`TaskQueue.swift` 提供 `TaskQueueStateMachine`（安全单执行 `safeMaxConcurrent=1`、最多 200 项）、`TaskQueueStore` JSON 持久化与 `TaskQueueActionHandling`。`QueuedTask`/`TaskCheckpoint` 持久化可选 `canvasID`/`canvasGeometry`（旧 JSON 缺省为空）；`OverlayUI` 接入真实队列：运行中阻止并发、阻塞任务转排队、完成后自动下一条、暂停/恢复保留断点、`activate` 先停当前再切目标并切回/显示对应画布与几何、`dismiss` 取消/关闭；诊断窗口展示队列列表与状态。
- **本地 SQLite 与附件/tool 事件**：`SQLiteLocalStore.swift` 建公开 9 表名 + 本地扩展表，使用 `PRAGMA user_version` 与 `CREATE TABLE IF NOT EXISTS`/`ALTER TABLE` 兼容已有旧库；`migrateFromLegacy` 先备份旧 `state.json`/notes/checkpoint/队列文件，再单事务幂等迁移（失败回滚、不覆盖已有、不改源文件）。历史扩展提供 `appendHistoryEntry`、`upsertHistorySession`、任务/断点绑定、`historyPage`（`created_at DESC, id DESC`、非对齐 offset 向下对齐、`hasMore`/`nextPage`）与 session/全局修订号（空库不写回）、`historyEntry(id:)`/`deleteHistoryEntry`/`deleteHistorySession`/`clearHistory`（单事务清 10 张历史表，不动 `tasks`/`note_files`），并保留 `localHistoryEntries` 兼容包装；每轮摘要与任务开始/结束/恢复只写安全摘要。笔记/任务以 `WorkspaceStore` 为权威源，`WorkspaceMutation`/`onMutation` + `LocalStoreMirror` 镜像到 `tasks`/`note_files` 并在启动 `syncAll`；`LocalToolDispatcher` 注入 workspace 后读写权威源。记忆扩展提供 `memory_state`/`memory_tasks`/`memory_updates`/`memory_update_chunks` 与最新快照/上下文 API：`memoryUpdateChunk` 按 updateID 缓冲重组，`memoryUpdate` 做 updateID 幂等去重、`baseRevision` 过期/冲突检测（不覆盖）、事务应用 `upsertTasks`/`deleteTaskIDs`/`nextTaskID` 并保留原始审计。`storeAttachment`/`respondToAttachmentRequest`/`cancelAttachmentTransfer`/`ingestAttachmentChunk` 做本地 base64 分块与 request→chunk/unavailable 等价，收齐分块后回填 ready/size，`attachmentUnavailable` 标记 unavailable；`LocalToolDispatcher` 处理 notes/tasks/history/queue/telemetry 工具并按 `callID` 幂等写 `tool_events` 与 `tool.result.submit`（`local_equivalent=true`）；`LocalEventResponder` 是运行时事件桥（`historyRequest` 返回真实分页/session/revision 的本地 `memory.history.page.local`，`memoryUpdate`/`memoryUpdateChunk`/`attachmentUnavailable` 返回本地 ack；任务结束回复也落附件并走 loopback）。不接官方私有登录/WebRTC/云历史与云记忆同步；9 张公开表名仅部分运行时接线，其余预留未接线。
- **语音**：`ASRClient.swift`（批量 HTTP 转写）、`StreamingASRClient.swift`（流式 WebSocket + VAD）、`SystemSpeechRecognizer.swift`（公开 Speech API 的系统语音识别）、`VoiceInput.swift`（采集、传输模式选择、回退与状态）、`SpeechOutput.swift`（TTS 播报与打断）。
- **本地数据**：`NotesStore.swift`、`WorkspaceStore.swift`、`TaskCheckpoint.swift`、`SessionHistory.swift`、`InkCapture.swift`、`SQLiteLocalStore.swift`、`TaskQueue.swift`、`LocalTelemetry.swift`、`CanvasModel.swift` 等保存在用户本机目录；新 SQLite 为本地等价存储（公开 9 表名 + 本地扩展），不冒充官方任务库。

## 画布与标注外观（clean-room 本地近似）

- **几何与兼容**：`CanvasGeometry` 使用全局屏幕点（CoreGraphics 左上原点，可含多屏负坐标），`CanvasDescriptor` 旧 JSON 缺省 `isVisible=true`、无几何即全屏覆盖层语义；`CanvasCollection` 提供 `createCanvas(title:origin:size:displayID:activate:)`、`updateCanvas`、`updateCanvasGeometry`、`setVisible`、`visibleCanvases()`，上限仍为 32。
- **独立画布窗口**：仅显式 `origin/size` 且可见的画布由 `CanvasWindowManager` 创建独立 `NSPanel`；无几何画布仍渲染到默认全屏覆盖层。内容面板透明、无边框、不抢焦点、跨 Space、`ignoresMouseEvents=true`（正文不拦截底层点击）；顶部 HUD 面板仅标题条接收拖拽移动、右下缩放握把与关闭按钮，鼠标事件不穿透 HUD。窗口移动/缩放经 `CanvasWindowCoordinateSpace` 在 AppKit 左下原点与 CG 左上原点间换算并回写 `CanvasDescriptor` 几何；窗口 HUD 关闭回调隐藏画布，隐藏/删除/清除几何会关闭对应窗口。
- **隔离渲染与预览**：每块画布独立持有批注、墨迹、临时预览、回放进度与出现动画起点；全屏面板只渲染无几何的可见画布，独立窗口按自身几何裁剪并只渲染自身 `CanvasRenderState`；`canvasList` 输出序号/标题/id/数量/几何/可见状态；任务队列/断点保存 `canvasID/canvasGeometry` 并在激活/恢复时切回对应画布。
- **外观边界**：platter/label/path/ink 的材质、排版、平滑与压力效果全部为公开 CoreGraphics/AppKit API 的本地 clean-room 实现，不复制官方 shader、素材、字体或配色文本，不保证像素级等同官方；回复气泡与确认面板复用现有 `CapsuleBackdropView`/`GlassPanel` 玻璃样式，仅做小幅一致化，不重做主界面。
- **未实测项**：独立窗口的真实 GUI 鼠标点击穿透、拖拽/缩放、关闭按钮、多屏负坐标摆放、跨 Space/全屏覆盖、权限弹窗与真实 Intel/macOS 14.x 环境均未在自动化自测中运行；自测使用可注入 fake 窗口工厂、纯坐标换算与离屏 bitmap 渲染验证逻辑与像素，不创建真实可见窗口、不抓屏、不联网。

## 模型配置与请求

- 请求默认指向 `http://127.0.0.1:3000/v1`，模型名默认 `your-model`（均为占位值，需用户自行配置）。
- 校验允许任意 `http`/`https` 的本地或自建端点，明确拒绝 `openai.com`/`chatgpt.com` 官方端点。
- API Key 只保存在本机设置/环境变量/本地配置中，日志与错误文案不输出明文。
- 请求格式兼容 `/chat/completions`（流式 SSE 与非流式）与 `/models` 连接检查；DeepSeek 系列默认档附加 `chat_template_kwargs.thinking=false` 关闭思考输出，显式推理档位优先发送 `reasoning_effort` 且不与 `thinking=false` 同发；其他扩展字段（如 `max_tokens`、`reasoning_effort`）默认不发送，由用户配置或服务能力决定。可选兜底配置在主模型空正文耗尽后仅切换一次，不递归兜底；兜底配置与主配置的 Key 均不写入日志/错误文案。

## 语音（ASR）通道

设置窗口「语音识别（ASR）」与统一配置解析器支持四种模式：

1. **关闭（仅文字输入）**：默认未配置状态；不请求权限，不影响文字输入与桌面操作。
2. **macOS 系统语音识别**：公开 Speech/SFSpeechRecognizer API，采集 PCM 后写临时 WAV 识别，优先 on-device；仅用户开始语音时请求权限。
3. **OpenAI 兼容整段转写**：WAV multipart `POST /v1/audio/transcriptions`（file/model/可选 language），可配置 Base URL、模型、Key、语言和超时。
4. **流式 WebSocket ASR**：16k mono s16le PCM 分块上传，接收 `ready`/`partial`/`final`/`error` 等事件，配合能量 VAD 与文本合并；可配置 WS URL、模型、协议参数（采样率/格式/声道）、超时与 VAD，并可回退整段 HTTP。

未配置或不可用时给出明确中文提示并降级为文字输入；设置页 > 环境变量 > 旧配置的优先级兼容旧用法。所有默认地址均为本地占位示例，未配置时默认关闭。

## 安全模型

1. 模型输出先按官方 33 词汇行命令（兼容旧行命令/JSON 回退）解析，非法输出不会直接执行；Update 预览（`begin`/`delta`）只显示临时效果，只有 `ready` 才提交执行；`cancelled`、截断、用户停止和解析失败都会取消未完成预览并清理；33 种命令全部有本地执行/渲染/交互语义（`canvas`/`canvasList`/`angle`/`activate`/`dismiss` 为 clean-room 本地等价/推断，不再有仅解析命令）；界面动作与用户回答严格分层：行命令/JSON 动作只执行界面操作，只有显式 `done <回答>`（或 JSON `{"action":"done","message":"..."}`）进入回复气泡；未标记自然语言在流中不执行也不当作回答；整段无动作且无显式 done 时作为「未执行原文预览」展示并提供一键格式纠错重试（`done` 后尾随文字同样只预览不执行）。`finish` 与 `done` 是正常完成收尾；`stop`/`hangup` 是安全/强制停止，映射为非完成 `stopped` 状态，不显示“任务完成”。
2. 动作经过 `SafetyGate` 与可选模型复核分级；模型 `confirm` 必须经过 `confirmationProvider`（运行时 OverlayUI 确认面板/Touch ID 或 CLI 确认）明确允许一次后才点击，取消、超时、任务已取消、无确认通道或缺少注入权限均安全失败且不点击；`cancelConfirmation` 取消等待中的确认并通知 `OfficialSafetyCoordinator`/写审计。`clickAtCursor`/`dragFromCursor` 在执行前按真实显示器逐块复核指针/终点（含多屏空洞），相对拖拽按 `start + delta` 计算终点。
3. 默认支持 dry-run、Esc 紧急停止与无限轮数；物理输入默认接管当前轮（打断本轮、丢弃剩余动作、取消确认、释放键鼠、等待新帧并在下一轮帧上下文告知 `User input`），可由 `settings.json` 的 `pauseOnPhysicalInput=false` 关闭；本 App 注入事件仍使用 `.privateState` 事件源并写 `SyntheticEventMarker`，`PhysicalInputMonitor` 过滤自合成/本进程事件。本地任务队列同一时刻最多 1 个 running，避免两个任务同时抢键鼠。
4. 不绕过系统权限，不调用私有 TCC API，不修改系统设置或受保护应用。

### 解析策略的公开证据边界

以下为基于公开资料与 clean-room 实现的行为约定，不是官方源码或完整协议：

- **行为约定**：命令按行解析（`Start each command on its own line.`）；某条命令非法时会跳过该 reply 剩余内容（`The rest of the affected reply was skipped.`）；未知命令、非法换行、非法参数分别作为命令错误处理。回答文本与动作/反馈分层：历史层存在 `assistantText`/`userText` 与 `command`/`commandResult`/`observation` 等字段线索。
- **未恢复**：官方完整系统提示词原文、官方回复气泡取文本函数、官方显式“回答”命令名（官方 `done` 字符串只见于任务状态 SQL，不能证明它是回答命令）。
- **本实现选择**：用 clean-room 的显式 `done <简短回答>`（及旧 JSON `done.message`）作为唯一回复气泡来源；行命令/JSON 动作参数、`type`/`draw_text` 文本、未标记自然语言都不进入气泡；未标记自然语言流中不执行，整段无动作且无显式 done 时以「未执行原文预览」展示（可一键格式纠错重试）。
- **UI 几何建议（非官方提示词）**：`FinalReplyText.recommendedMaxCJKCharacters = 18`、`recommendedMaxASCIICharacters = 32` 来自早期紧凑单行气泡的几何估算，仅作为建议回答简洁的长度提示；回复气泡现已支持多行自动换行、动态高度与屏幕内约束，这两个常量不再代表单行显示硬上限。

## 构建与测试

- Swift Package Manager 构建；`scripts/build_app.sh` 生成 `.app` bundle 并支持稳定证书或 ad-hoc 签名。
- 图标由 `scripts/generate_app_icon.swift` 自绘生成，可复现。
- `skydive-re selftest` 为离线自测入口，不依赖网络和系统授权；当前通过 6981 项 / 0 失败，覆盖官方协议模型、33 命令与多画布/角度/队列切换、画布几何/可见性/上限/旧 JSON 兼容、AppKit↔CG 多屏负坐标换算、fake 独立窗口生命周期与回调、多画布离屏渲染隔离、platter/多行文本/line 生长动画/墨迹压力与笔触视觉离屏像素、Update 预览与取消、逐帧上下文与本地遥测、SQLite 迁移幂等/失败回滚、本地历史倒序分页/对齐/删除/清空/修订号不写回、只读结果脱敏/转义/截断与 `command_result` 回传、工作区权威源与 SQLite 镜像/工具注入/诊断双来源、记忆分块与幂等/冲突/审计、系统提示词与注入安全分隔/限长、任务队列/断点画布几何持久化、附件收尾与 tool 幂等、多任务队列状态机、安全生命周期与遥测、合成输入过滤、多轮对话摘要、回复/步骤气泡多行动态布局与屏幕约束、连续屏幕流与帧采样、语音输入/流式 ASR、流式多动作按序执行/等待只读语义/单轮动作软截断/流超时看门狗等回归。
- `scripts/check_clean_room.sh` 检查公开仓库不包含内部逆向材料、构建号、特定地址或本机路径；发布前应运行并保持通过。
