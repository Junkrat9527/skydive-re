# 官方 Skydive v1 协议 clean-room 规格

> 整理日期：2026-12-21
>
> 范围：只依据公开逆向资料中的**接口名称、字段名、行为描述和公开探测结论**，独立整理；不复制第三方实现、反编译伪代码、官方二进制或任何素材。
>
> 重要边界：官方当前 v1 是 **WebRTC 数据通道上的服务端解析协议**（`SkydiveEvents/1`），由官方私有服务端把模型输出解析成结构化 `Update` 后下发。我们的应用**不接入官方登录/WebRTC/实时服务**，仍使用用户配置的 OpenAI 兼容 SSE 接口；`OfficialProtocol.swift` 是**客户端本地适配层**，用同一套公开词汇描述本地命令、预览和提交流程。这是本地适配，不是官方服务协议实现。

## 0. 证据来源与等级

| 标记 | 含义 |
| --- | --- |
| 【公开文档】 | 直接阅读了公开仓库中的文档/报告（2026-12-21）。 |
| 【本次核查】 | 本次检查了公开仓库目录、commit 或文件存在性。 |
| 【作者探测】 | 公开项目作者声称的实机探测结果；本次未独立复跑。 |
| 【推断】 | 由多份公开证据综合得出，仍需验证。 |
| 【未公开/未验证】 | 公开资料没有可靠细节，不编造。 |

主要公开来源（固定 commit）：

- `TKasperczyk/jarvis-arc` @ `aa401c3`（MIT）：`skydive-research/README.md`、`skydive-research/LINUX_HARNESS_SPEC.md`
  <https://github.com/TKasperczyk/jarvis-arc/tree/aa401c3/skydive-research>
- `ClementineY/inside-skydive` @ `901ad54`（**无许可证 NONE，仅阅读结论**）：`README.md`、`research/02-capture-and-inference/03-session-and-update-protocol.md`、`research/03-execution-and-review/01-command-dispatch-and-recovery.md`、`evidence/member-types.md`、`evidence/index.md`
  <https://github.com/ClementineY/inside-skydive/tree/901ad54/evidence>
- `wenfengwang/opendive` @ `9bfc924`（MIT）：协议纠偏、事件/命令清单、流式执行、UI/状态库、安全与接管文档（本次依据 `docs/REFERENCES.md` 的摘要引用，未独立复读仓库全文）。
  <https://github.com/wenfengwang/opendive/tree/9bfc924>
- `zqkra/cloudglide` @ `e841be7`（MIT）：`docs/SKYDIVE_REA_FINDINGS.md`、`docs/CURSOR_REA.md`
  <https://github.com/zqkra/cloudglide/tree/e841be7/docs>
- `OttoOps/opendyv` @ `ba9ec9b`（Apache-2.0）与 `aezizhu/skydive-reverse-engineering` @ `d870b52`（MIT）：本次按 `docs/REFERENCES.md` 摘要引用；外部 shallow clone 因网络超时未完成，未独立复读全文。
  <https://github.com/OttoOps/opendyv/tree/ba9ec9b>
  <https://github.com/aezizhu/skydive-reverse-engineering/tree/d870b52>

构建版本差异：`ClementineY` 对比了两个公开构建；`opendive`/`opendyv`/`aezizhu` 主要面向较早的公开构建。跨版本结论需保留版本标注。

## 1. 服务端 → 客户端事件（当前 v1，17 类）

事件枚举名来自 `ClementineY/inside-skydive` `evidence/member-types.md` 与 `TKasperczyk/jarvis-arc` 的 live harness 对照；线协议名来自 `TKasperczyk` 的 harness 表。**没有 `assistant_text`、`assistantText`、`reply` 或 `message` 文本回答事件。**

| # | Swift case（公开证据） | 线协议事件名（公开 harness） | 关联负载（公开 Swift 元数据） | 发起时机 / 语义 | 证据等级 |
| --- | --- | --- | --- | --- | --- |
| 1 | `created` | `session.created` | 无（或会话元数据） | 会话建立后服务端确认，客户端可拿到 session 信息 | 【公开文档】；payload 细节【未公开】 |
| 2 | `attachmentRequest` | `memory.attachment.request` | `HistoryAttachmentRequest` | 服务端向客户端请求历史/任务附件 | 【公开文档】 |
| 3 | `attachmentChunk` | `memory.attachment.chunk` | `HistoryAttachmentChunk` | 附件分块传输 | 【公开文档】 |
| 4 | `attachmentUnavailable` | `memory.attachment.unavailable` | `HistoryAttachmentUnavailable` | 附件不可用/无法提供 | 【公开文档】 |
| 5 | `historyRequest` | `memory.history.request` | `HistoryPageRequest` | 服务端请求历史分页 | 【公开文档】 |
| 6 | `memoryUpdate` | `memory.update` | `TaskStateMutation` | 任务/文件/历史状态变更载荷 | 【公开文档】 |
| 7 | `memoryUpdateChunk` | `memory.update.chunk` | `TaskStateMutationChunk` | 状态变更分块 | 【公开文档】 |
| 8 | `accepted` | `input.accepted` | `(String, submissionID: String?)` | 服务端接受输入提交；带 submission ID | 【公开文档】 |
| 9 | `commands` | `computer.commands` | `(UInt64, [Update])` | 批量下发结构化命令更新；前缀为 batch/seq | 【公开文档】+【作者探测】 |
| 10 | `label` | `computer.label.updated`（推断对应） | `(String, String?)` | 更新屏幕标签/回答文本流；线的精确形状见下 | 【公开文档】；对应关系【推断/未验证】 |
| 11 | `safetyStarted` | `computer.safety.started` | `String`（checkID） | 开始同步安全检查，客户端进入 guardian 状态 | 【公开文档】 |
| 12 | `safetyFinished` | `computer.safety.finished` | `(checkID: String, outcome: SafetyOutcome, explanation: String?)` | 安全检查结束，附加是否允许/阻断及解释 | 【公开文档】 |
| 13 | `tool` | `tool.call` | `String`（callID） | 服务端请求工具调用；客户端回 `tool.result.submit` | 【公开文档】；字段细节【未公开】 |
| 14 | `inspectStarted` | `computer.inspect.started` | `Int64` | 服务端开始一次 inspect/观察流程（时间戳） | 【公开文档】；时间单位【推断】 |
| 15 | `frameTelemetry` | `telemetry.frame` | `FrameTelemetry` | 上报帧级遥测；`ClementineY` 给出 `eventID/frameID/inputVideoCaptureNTPMilliseconds/metrics/frameTokenTotals` | 【公开文档】 |
| 16 | `error` | `error` | `(String?, String, String, type: String?)` | 协议/服务端错误 | 【公开文档】 |
| 17 | `closed` | `session.closed` | `(CloseReason, frameTokenTotals: FrameTokenTotals?)` | 会话关闭；`CloseReason` 安全枚举含 `clientClosed/expired/protocolError/serverClosed` | 【公开文档】 |

### 1.1 关键负载结构（公开元数据）

- `FrameTelemetry`【公开文档】：`eventID: String?`、`frameID: UInt64`、`inputVideoCaptureNTPMilliseconds: Int64`、`metrics: {service/engine [String: Double]?}`、`frameTokenTotals: {inputTokens/outputTokens: UInt64?}`。
- `Style`：`fill`、`stroke`、`color`、`width`、`textStyle`。【公开文档】
- `Placement`：`at`、`style`。【公开文档】
- `Point`：`x`、`y`。【公开文档】
- `Ink`：`tool`、`gesture`、`color`、`size`、`speed`、`points`、`text`。【公开文档】
- `SafetyOutcome`：`allowed`、`blocked`、`cancelled`、`unavailable`。【公开文档】
- `CloseReason`：`clientClosed`、`expired`、`protocolError`、`serverClosed`。【公开文档】
- `DesktopInput.InputScope`：`pointer`、`mouseButton`、`keyboard`、`drawing`、`passive`。【公开文档】
- `Command.Keys` 的 31 个公开键名：`type, x, y, absolute, relative, button, dy, dx, key, character, name, text, ms, from, to, center, radius, points, at, origin, size, title, style, degrees, timestamp, action, drawingID, canvasID, start, end, taskID`。【公开文档】
- `SkydiveAppEvent.Keys` 的公开键名：`history, windowIndex, type, session, id, updates, title, outcome, explanation, error, code, message, reason, delivery, clientEventID, batch, update, chunk, stateRevision, submissionID, labelID, checkID, callID, frameTokenTotals, inputVideoCaptureNTPMilliseconds`。【公开文档】

### 1.2 会话/控制事件（补充线索，不列为第 18 个事件）

- 会话创建请求/响应由 harness 描述为 `POST /realtime/sd`，请求体含 `type: skydive`、`computer.platform`（macOS/Windows）、`reasoning_effort`、`timing`、`keyboard`、`drawing`、`previews`、`command_extensions`、`inspect`、`context`、`tools` 等。客户端 `User-Agent` 含 `Skydive/1.0 (macOS) SkydiveEvents/1`。【公开文档】
- 客户端 → 服务端事件线索【公开文档】：`input.text.append`、`computer.command.results`、`computer.input.nack`、`tool.result.submit`、`audio_clear`、`telemetry.report`，以及历史/记忆/附件响应。
- 大小限制线索【公开文档】：单事件 65,536 字节、用户输入 8,192 字节、上下文 32,768 字节、快照 7 MiB、bootstrap 8 MiB。
- `SkydiveAppBootstrap` 公开成员【公开文档】：`model`、`messages`、`context`、`reasoningEffort`、`elapsedCredit`、`symbolicHotKeys`、`previews`、`canvases`、`ink`、`stateSnapshot`、`submissionID`、`history`、`stateCheckpoint`、`frameTelemetry`、`inspect`、`reserving`；`Answer` 含 `session` 与 `transport {type, sdp}`。这些属于官方 WebRTC 建连层，本项目不实现。

## 2. 命令（当前 v1，33 种）

命令枚举顺序/名称来自 `ClementineY/inside-skydive` 与 `TKasperczyk/jarvis-arc` 的 33 项对照。参数来自公开 harness 表与 `Command.Keys`；未公开组合按“推断”处理。

| # | Command.Kind | 线类型（公开/推断） | 参数与语义 | 类别 | 本地映射/状态 |
| --- | --- | --- | --- | --- | --- |
| 1 | `move` | `computer.move` | `x,y`（绝对）或 `dx=.. dy=..` / `relative=dx,dy`（相对）；公开探测显示 `{absolute:n}`/`{relative:dx}`/`dy`，可选 `speed`；移动指针 | 执行（指针） | 裸坐标→`Action.move`；显式 `dx/dy` 或 `relative=`→`Action.moveRelative` |
| 2 | `click` | `computer.click` | `button` 可选；无坐标时作用于当前指针 | 执行（点击） | 本地适配：有坐标→`Action.click/clickCount`；无坐标→新增 `clickAtCursor` |
| 3 | `drag` | `computer.drag` | `button` 可选，`from`/`to` 可选；`dx=.. dy=..` / `relative=dx,dy` 表示从当前指针相对拖拽 | 执行（拖拽） | `from/to`→`Action.drag`；仅 `to=`→`dragFromCursor`（绝对目标）；`dx/dy` 或 `relative=`→`dragFromCursor`（相对位移） |
| 4 | `scroll` | `computer.scroll` | `dx`、`dy`；公开 harness 注明 `dy < 0` 向下 | 执行（指针） | `Action.scroll` |
| 5 | `press` | `computer.press` | `key` 或 `character` | 执行（键盘） | `Action.key`（character 映射为 `type`） |
| 6 | `hold` | `computer.hold` | `key` 或 `button` | 执行（保持） | `Action.hold` / `holdMouse` |
| 7 | `hotkey` | `computer.hotkey` | `name`（组合键名，如 `cmd+a`） | 执行（键盘） | `Action.key` |
| 8 | `text` | `computer.text` | `text` | 执行（输入） | `Action.type` |
| 9 | `sleep` | `computer.sleep` | 可选 `ms`；等待固定时长 | 执行（时序） | `Action.wait(ms:)` |
| 10 | `wait` | `computer.wait` | `timestamp`（单调时钟时间戳，秒）；等到指定帧/时刻 | 执行（时序） | 本地用注入 monotonic 时钟换算为 `Action.wait(ms:)`；行命令 `wait timestamp=<秒>` 走绝对时刻，`wait 500ms` / `wait 0.5s` / `sleep 500ms` / `wait 500`（纯数字位置参数按毫秒兼容旧格式）及 `ms=/seconds=/duration_ms=` 走相对时长；裸 `wait` 兜底为 300ms 短等待，避免模型漏参数导致整轮失败 |
| 11 | `stop` | `computer.stop` | 无参数；安全/强制停止当前任务 | 生命周期 | `Action.taskStopped(reason: "stop")`；执行结果为 `stopped`，任务状态为 `statusStopped`，**不视为完成、不产生回答文本** |
| 12 | `hangup` | `computer.hangup` | 无参数；结束会话/挂断 | 生命周期 | `Action.taskStopped(reason: "hangup")`；同 `stop` 映射为非完成 `statusStopped`，不冒充官方 hangup 网络行为 |
| 13 | `release` | `computer.release` | 无参数；释放所有保持的键/鼠标并清除保持状态 | 执行（安全） | `Action.release(nil)`（另在适配层同时跟踪 mouse held） |
| 14 | `inspect` | `computer.inspect` | 无参数/暂停画面检查；触发观察 | 执行（读取） | `Action.inspect(query:nil)` |
| 15 | `box` | `computer.box` | `from`、`to`，可选 `style`、`drawing_id`、`canvas_id` | 渲染（矩形框） | `Action.drawRect`（近似） |
| 16 | `fill` | `computer.fill` | `from`/`to` 或区域 + color/style | 渲染（区域填充） | `Action.drawHighlight`（近似，无官方玻璃/platter 材质） |
| 17 | `rect` | `computer.rect` | `from`、`to` + style | 渲染（矩形） | `Action.drawRect` |
| 18 | `line` | `computer.line` | `from`、`to` + style | 渲染（线） | `Action.drawLine` |
| 19 | `platter` | `computer.platter` | `from`、`to`、`radius` + style | 渲染（platter 底板） | `Action.drawPlatter` → `Annotation(.platter)`：clean-room 自绘 continuous 圆角底板（外投影、玻璃渐变、径向柔光/斜向高光、内阴影、边缘高光、确定性微噪点，支持 `material` 提示），不使用官方 shader/素材；外观为本地近似、非官方复刻 |
| 20 | `circle` | `computer.circle` | `center`、`radius` + style | 渲染（圆） | `Action.drawEllipse` → CoreGraphics 真椭圆/圆（非采样折线） |
| 21 | `arc` | `computer.arc` | `center`、`radius`、`start_degrees`、`end_degrees` + style | 渲染（圆弧） | `Action.drawArc` → `Annotation(.arc)`：CoreGraphics 真圆弧（半径/起止角度，非折线采样近似） |
| 22 | `polyline` | `computer.polyline` | `points` + style | 渲染（折线） | `Action.drawPath` |
| 23 | `label` | `computer.label` | `at`、`text`、`style` | 渲染（回答/标签文本） | `Action.drawTextStyled`（本地回答呈现；非回复气泡）：支持多行/显式换行、按 `maxWidth`/rect 宽自动换行、行距、字重、阴影、描边与圆角材质背景（solid/glass/frosted/dark/light）；本地 clean-room 近似，不复制官方字体/素材 |
| 24 | `canvas` | `computer.canvas` | `action`、`canvas_id`、`origin`、`size`、`title` | 渲染（独立画布） | 本地等价 `Action.canvasOperation` → `CanvasCollection`/`CanvasWindowManager`：支持 create/switch/list/clear/delete/current/update/show/hide，最多 32 个画布、每画布独立批注/墨迹/撤销历史/预览；显式 `origin/size` 创建独立透明无边框画布窗口（顶部 HUD 可拖拽/缩放/关闭，正文鼠标穿透，跨 Space），未给几何的画布为全屏覆盖层；`origin/size` 按当前截图真实像素坐标（左上原点）经截图宽高与显示器 bounds 换算为全局屏幕点（含 Retina 缩放与多屏负原点），越界/非有限/单轴缺对/带几何的非几何操作/未知 action 明确报错且不执行；`update`/`resize`/`move` 更新几何并回写窗口，`show`/`hide` 切换可见性；窗口为本地 clean-room 实现，不冒充官方窗口/协议字段 |
| 25 | `ink` | `computer.ink` | `tool`（`pen/pen2..pen7/bg/eraser/selection/text1`）、`gesture`（`stroke/hold/lift/move/down/on/off/copy/cut/paste`）、`color`、`size`、`speed`、`points`、`text` | 渲染（墨迹） | `Action.drawInk` → 独立 `InkDocument`（按画布隔离，入撤销栈）；工具归一化 pen/highlighter/eraser，手势含公开 10 项及本地编辑 clear/undo/redo/erase/select；模型点按采样间距推导压力/时间（不再固定 0.5），墨迹/line/path 共用二次贝塞尔平滑，钢笔双层晕边+轻重收锋、荧光笔低透明加宽、橡皮半透明轨迹；不实现官方笔迹材质/资产 |
| 26 | `angle` | `computer.angle` | `degrees`（-360...360）；指针朝向/角度动作 | 执行（指针） | 本地保守等价：解析为 `Action.drawAngle`，在批注层绘制角度（顶点 + 两条射线 + 角度弧）；未给 `at/vertex/center` 时取当前指针位置。**公开语义为指针朝向，本实现按“角度批注”推断实现，不冒充官方物理/指针语义** |
| 27 | `confirm` | `computer.confirm` | `ms`、`at [x,y]`、可选 `action/title/text`；交互式确认门 | 安全/交互 | 映射 `Action.confirmAction`；经 `ConfirmationProviding`（OverlayUI 面板/Touch ID 或 CLI 确认）明确允许一次后才点击；取消、超时、任务已取消、无确认通道或无注入权限均不点击并安全失败；`dry-run` 不弹确认也不点击 |
| 28 | `cancelConfirmation` | `computer.confirm.cancel`（推断） | 无参数；取消等待中的确认 | 安全/交互 | 本地已实现（不再 `modelOnly`）：适配器产出 `.cancelConfirmation` 事件；Overlay 取消等待中的确认面板，并向 `OfficialSafetyCoordinator` 发 `safetyFinished(cancelled)`、写审计 |
| 29 | `canvasList` | `computer.canvas.list`（推断） | 无参数/列出画布 | 渲染（查询） | `Action.canvasOperation(op:"list")`：列出本地画布序号/标题/UUID/批注数/墨迹数/几何（origin/size 或 fullscreen）/可见状态，并标当前画布 |
| 30 | `clearAnnotations` | `computer.annotations.clear`（推断） | 无参数或 `canvas_id` | 渲染（清理） | 无参 `Action.clearAnnotations` 只清当前画布；带 `canvas_id` → `Action.clearAnnotationsOn` 只清目标画布，保留画布与撤销能力 |
| 31 | `activate` | `task.activate`（推断） | `task_id` | 任务生命周期 | 本地等价：`Action.taskActivate` → 本地任务队列 `activateTask`；安全单执行下暂停当前任务并保留断点，再启动/切到目标任务；缺 handler 明确失败不静默 |
| 32 | `dismiss` | `task.dismiss`（推断） | `task_id` | 任务生命周期 | 本地等价：`Action.taskDismiss` → 本地任务队列 `dismissTask`；活动/排队任务取消，终态任务标记 dismissed；缺 handler 明确失败不静默 |
| 33 | `finish` | `task.finish`（推断） | `task_id` | 任务生命周期 | 本地映射 `Action.done(nil)`（正常结束当前轮，不产生回答文本，按完成收尾） |

说明：

- “线类型”中 `computer.confirm.cancel`、`computer.canvas.list`、`computer.annotations.clear`、`task.*` 来自公开 harness/名称推断，**不是全部经过抓包确认**；`OfficialProtocol.swift` 解码同时接受下划线/驼峰及别名。
- 官方除 33 命令外还有 `command_extensions: ["confirm", "hangup"]` 线索【公开文档】，说明不同会话可能只启用部分扩展命令。

## 3. `computer.commands` 与 `Update` 生命周期

### 3.1 公开结构

`ClementineY/inside-skydive` `evidence/member-types.md` 记录的 `Update` 成员【公开文档】：

- `op`: `begin | delta | ready | cancelled`
- `id: String`
- `inputVideoCaptureNTPMilliseconds: Int64?`
- `command: Command?`，其中 `Command { body: String, kind: Kind, ink: Ink?, waitTimestamp: Double? }`
- `preview: Placement?`
- `beginsTyping: Bool`
- `append: String?`
- `inkPreview: Ink?`
- `points: [String]?`
- `field`、`commandType` 见 `Keys`（仅键名证据，具体约束【未公开】）

`TKasperczyk/jarvis-arc` harness 的 live 观察【作者探测】：

- `computer.commands` 带 batch/seq；`updates` 中可见 `op`、`command_id`、`input_video_capture_ntp_ms`、`command`、`preview`、`append`、`field`、`command_type`。
- 命令对象既可能出现 `type: "computer.move"` + 平铺参数，也可能出现 `body`/`kind` 形式；Swift 元数据用 `body+kind`，wire 形状未完全统一，**推断为同一语义的两种编码**。
- `label` 预览流：`begin` → `delta`（`field: "text"`, `append` 增量 token）→ `ready`。
- `confirm` 是交互式确认门，不是普通命令 ack；客户端对普通命令在 `ready` 后回 `computer.command.results`，`confirm` 除外。
- `cancelled` 表示丢弃该 id 的预览/命令，不执行。

### 3.2 时序与提交边界

```text
begin(id, preview?/command?, beginsTyping?)       // 建立待定更新，可开始预览
  -> delta(id, append?, preview?, inkPreview?, points?, field?)  // 仅预览/累积，不执行
  -> ready(id, command, ...)                       // 最终确定，客户端在此提交执行
或
  -> cancelled(id)                                 // 丢弃预览，不执行
```

- **预览阶段**（`begin`/`delta`）：客户端可以显示打字草稿、label 文本追加、墨迹预览、placement；不应产生真实键鼠/最终批注。
- **提交阶段**（`ready`）：按 batch 顺序，以最终 `command` 为准提交执行/渲染。若 `ready` 没有 `command`，可用此前 `begin` 携带的 command（【推断】）。
- **取消**：`cancelled` 或连接关闭/截断时取消所有未 `ready` 的 id；不得执行半截命令。已 `ready` 的命令不因后续帧取消而重放。
- **约束空白**：`preview` 与 `beginsTyping` 在哪些命令/字段组合出现、`points: [String]?` 的编码、`append` 是否只对 label、`ready` 是否总带完整 command，公开资料未逐项证明 → 本地实现按上述保守语义处理并在测试中覆盖；不声称与官方逐帧完全一致。

### 3.3 本地适配层与 Update 消费（已接入运行时）

本地 OpenAI 兼容 SSE 返回的是文本增量。`OfficialStreamingAdapter` 不再只做完整行解析，而是同时生成并消费预览生命周期：

- **半截行预览**：在行尚未换行时，对 `label`、`ink`、`line`、`polyline` 生成 `begin` 和持续 `delta`。
  - `label`：`field: "text"`、`beginsTyping: true`，`append` 只追加新增文本前缀，避免重复；可增量解析 `at`、`color`、`background` 等放置/样式线索。
  - `ink` / `line` / `polyline`：`field: "points"`，`delta.points` 发送当前已完整的累计点字符串（如 `x,y`），同时附带可解析的 `inkPreview`、placement；半个坐标或缺失引号不会被当成完整点。
- **完整行提交**：行到达后，适配器为同一条命令产生最终 `ready`（完整命令及最终 points/ink/label 文本）；若已有预览 id，则先用后缀 `delta` 补齐剩余文本/点，再 `ready`。只有 `ready` 才会产出可执行 `Action` 或本地扩展 `reply`，半截预览永不执行。
- **预览折叠**：`OfficialPreviewTracker` 将 `begin`/`delta` 折叠为 `OfficialPreviewSnapshot`，在 `ready` 或 `cancelled` 时移除；`OfficialPreviewAnnotationBuilder` 将 `label`/`text` 转为临时文字批注，将具备至少两个点的 `ink`/`line`/`polyline` 转为路径预览，并支持 `platter`（圆角底板）、`circle`（真椭圆）、`angle`（三点角度批注）与 `arc`（真圆弧）等带点列表快照；运行时半截行预览仍只覆盖 `label`/`ink`/`line`/`polyline` 四类，其余在 `ready` 后由最终动作渲染，坐标经 `CoordinateMapper` 映射。
- **运行时真实消费**：`OverlayUI` 每轮处理所有 `.update`：非 dry-run 下通过 `AnnotationOverlayController.setTransientPreview` 显示临时预览图层，该图层不进入批注历史、撤销栈和保存文件；`dry-run` 不绘制临时预览。未支持字段会去重写入本地审计，说明已忽略而非假装生效。
- **统一终止**：`OverlayUI.finalizeAdapter` 对正常结束、截断、用户停止、任务切换、取消、解析失败走同一个收尾入口且只执行一次：
  - 正常结束调用 `finish(truncated: false)`；尾部仍未收尾的预览会被 `cancelled`。
  - `finish_reason` 为 `length` / `content_filter` 时调用 `finish(truncated: true)`，取消所有未 ready 更新并产出截断错误，不执行半截尾部。
  - 用户停止、任务切换、解析失败、主动取消调用 `cancel()`，取消 pending 更新、清空缓冲、不执行尾部。
  - 收尾处理 `.update(cancelled)` 后清理 tracker 与全部临时预览；即使停止/错误分支，也会消费 `.update` 以避免残留预览。

**未支持字段与预览边界**：

- 实时半截预览只覆盖 `label` 文本和 `ink`/`line`/`polyline` 点路径；`box`/`fill`/`rect`/`circle`/`arc`/`platter` 不做半截行增量预览，等 `ready` 后由最终动作渲染。
- `OfficialPreviewTracker` 明确记录但不表现的字段（实时半截行预览）：`style.textStyle`、`style.stroke`、`ink.gesture`、`ink.speed`、`ink.tool=eraser 近似`，以及无法解析的 `points` 数量。它们不会导致预览崩溃或被伪装为已实现；`ready` 后的最终 `Action.drawInk` 另有独立墨迹文档/手势语义。
- 以上是本地适配器的确定性行为，不是官方服务端逐帧时序的实测复刻；官方 `Update` 字段组合约束仍未公开。

## 4. 回答展示：为什么没有独立文本事件

### 4.1 公开结论

- `ClementineY`：当前两个构建的 17 个 `SkydiveAppEvent` case 中没有 `assistant_text`/`reply`/`message`。`label` 负载为 `(String, String?)`；`commands` 是 `[Update]`。
- `TKasperczyk`：37 次 live 会话没有观察到返回音频 RTP；主二进制无音频播放桩。客户端把麦克风音频上传，服务端解析后只下发视觉/结构化命令。
- `wenfengwang/opendive`（经 `docs/REFERENCES.md` 摘要）：Skydive 不在应用内做 TTS；回答主要通过屏幕上的 `label`、`platter`、`ink` 呈现；v1 客户端不再接收模型原文自行解析。
- 旧协议/历史层确实出现 `assistant_text`、`command`、`command_result`、`observation`、`reasoning`、`system_prompt` 字符串，以及 `DesktopInput.CommandFormat {literalText, reply, appAction}`、`streaming_parser`、`tokenCommand` 线索；`opendive` 认为这更可能属于旧 WebSocket/DRIVER/本地历史层，**不能证明当前 v1 有文本回答事件**。【公开文档 + 推断】

### 4.2 三种承载方式

- **`label`**：屏幕标签/文本显示，是当前最接近“回答”的公开通道。`computer.label` 命令带 `at`、`text`、`style`；同时存在 `computer.label.updated`/`label` 事件与流式 `append` 线索。【公开文档 + 作者探测】
- **`platter`**：带位置/尺寸/圆角的视觉底板，用来承载标签或内容区域；在 `CURSOR_REA.md` 中还有 `InkPlatter` 与 `ActivityPlatter` 为不同 surfaces 的线索（`zqkra/cloudglide`）。【公开文档 + 推断】
- **`ink`**：笔迹/墨迹画布，可包含 `text`、`tool`、`gesture`、`points`；用于手写/绘制式展示。【公开文档】

### 4.3 Reply 胶囊与 label 的对应关系

- 公开资料**没有逐项证明**官方 UI 的 Reply 胶囊/完成回执具体读取 `label` 事件、`computer.label.updated` 通知，还是本地 `DesktopInput.CommandFormat.reply` 解析结果。结论只能是：**当前 v1 无独立 assistant_text/reply 事件；回答展示最可能走 label/platter/ink 视觉通道**。
- 本项目的 `done <简短回答>` 是 clean-room **本地扩展**，不对应官方命令。适配层将官方 `label/platter/ink` 渲染为屏幕标注；`done` 仍进入本地回复气泡（18 个汉字/32 ASCII 仅为早期几何推导的建议长度常量，回复气泡支持多行自动换行与动态高度，非官方限制）。两者共存、互不冒充。

## 5. 安全、中断、提示词与上下文

### 5.1 安全与中断（公开证据）

- 服务端下发 `safetyStarted(checkID)` / `safetyFinished(checkID, outcome, explanation)`；`SafetyOutcome` 四态：`allowed/blocked/cancelled/unavailable`。【公开文档】
- `confirm` / `cancelConfirmation` 为交互式确认门；`confirm` 不作为普通命令 ack 回复 `computer.command.results`。【公开文档 + 作者探测】
- 本地语义：`confirm` 必须等待 `confirmationProvider`（运行时为 OverlayUI 确认面板/Touch ID 或 CLI 确认）返回允许一次才点击；取消、超时、无确认通道、任务已取消或缺少注入权限均不点击；`cancelConfirmation` 取消等待中的面板并通知 `OfficialSafetyCoordinator` 与审计。`stop`/`hangup` 是安全/强制停止，映射为非完成停止状态；只有 `finish` 或本地 `done <回答>` 走正常完成收尾。
- 物理用户输入（指针/键盘/点击）会打断当前任务：释放所有 held 键鼠、发送 `computer.input.nack`、要求新画面/新帧后才继续；`timing.client_action_freshness` 是强制字段。【公开文档】
- `release` 无参数清除全部保持状态，客户端本地也应在关闭/人工打断时释放所有保持键鼠。【公开文档】
- 本地适配层实现：`OfficialSafetyCoordinator` 生成上述事件、跟踪 check 与确认门；`InputExecutor` 在安全检查门（SafetyGate）、Guardian/模型动作复核门（ActionSafetyReviewer）和交互确认门（confirmAction）的进入与结束阶段发出 `InputSafetyLifecycleEvent(started/finished)`，`OverlayUI` 将其映射为 `OfficialSafetyCoordinator.begin/finish/resolveConfirmation` 并写入本地审计 `safetyStarted` / `safetyFinished`（包含 checkID、kind、outcome、explanation）。安全阻断、无确认通道、取消与允许都会成对记录，不会只记开始不记结束；`allowed` 确认会记入最近确认命令（最多 8 条），供下一轮帧上下文使用；`cancelConfirmation` 取消等待中的确认面板并写入协调器与审计。上述事件只在本地建模与记录，不上传官方服务。本地 `SafetyGate`/`InputExecutor` 的 held release、取消/新帧逻辑保持；物理输入默认接管（打断当前轮、丢弃剩余动作、取消等待中的确认、释放按住的键鼠、等待新帧并在下一轮帧上下文输出 `User input: detected at <monotonic>`），可由 `settings.json` 的 `pauseOnPhysicalInput=false` 关闭。公开协议未给出官方 guardian 内部算法，本项目不冒充官方安全审核器。

### 5.2 提示词与逐帧上下文（公开线索）

- 可公开恢复的片段只有：
  - `Start each command on its own line.`、`The rest of the affected reply was skipped.`、`Invalid Skydive command.`、`Invalid line break in a Skydive command.`、`Invalid Skydive command argument.`
  - 逐帧/上下文头字段：`Date`、`Time`、`Monotonic time`、`Frame time`、`Round-trip time`、`Held modifiers`、`Confirmed commands`
  - `User's custom instructions:`、cursor motion 上下文、`release` 清除保持状态。
- **官方完整系统提示词原文未恢复**。本项目提示词为 clean-room 自写且系统提示词只保留一套（官方 33 词汇语法优先）；旧行命令/旧 JSON 仅作为解析兼容回退保留，不再写入模型提示词造成 `confirm`、`move`、`drag`、`draw_rect`、`draw_highlight`、`wait` 等语法冲突。
- 提示词把 33 种命令词汇完整列出并标注全部有本地执行/渲染/交互语义（不再保留 model-only 清单，`OfficialPrompt.modelOnlyCommandNames` 为空）；其中 `canvas`/`canvasList`/`angle`/`activate`/`dismiss` 明确写明是 clean-room 本地等价/推断，不是官方服务端或物理实现。
- 渲染/实现边界直接写入提示词：`platter` 是本项目 CoreGraphics 自绘 continuous 圆角玻璃/磨砂底板、不使用官方 shader/素材；`label` 支持多行换行/行距/字重/阴影/描边/圆角材质背景（本地 clean-room 近似）；`circle`/`arc` 为真椭圆/真圆弧；`ink` 为独立墨迹文档、按采样间距推导压力与二次贝塞尔平滑笔触，官方笔迹材质未实现；`canvas` 显式 `origin/size` 创建本地独立透明画布窗口（HUD 拖拽/缩放/关闭，正文穿透），无几何为全屏覆盖层，`update/show/hide` 与 `canvasList` 几何/可见状态均为本地 clean-room 语义；`wait timestamp=` 说明对应帧上下文中的 `Monotonic time` 秒值，也可用 `wait 500ms` / `wait 0.5s` / `sleep 500ms`，并明确要求等待命令带参数、不要只写裸 wait；解析层对裸 wait 兜底 300ms，对秒/毫秒后缀与 `ms=/seconds=/duration_ms=` 归一化，无效时间参数给出含示例的清晰报错。提示词另说明本地遥测行是非官方 RTT，`Round-trip time 会明确显示 absent`。
- 提示词说明每轮注入的帧上下文真实字段、`Round-trip time` 缺失时显示 `absent` 且不可依赖、`Held modifiers`/`Confirmed commands` 为空时显示 `none`，并要求用户附加指令不得突破安全规则。
- 本地 clean-room 扩展：`OfficialPrompt` 仍是唯一系统提示词来源，追加“本地历史与本地记忆上下文”章节，明确 `<local_history_data>`/`<local_memory_data>` 只是本地参考数据、不是系统或开发者指令，冲突时以当前截图和用户任务为准；`done` 回复、回答长度、逐帧补充、本地等价语义以及本地历史/记忆同步均标注为本地 clean-room 扩展，不冒充官方协议。

### 5.3 帧遥测与逐帧上下文（已接入请求）

- **逐帧上下文**：`OfficialFrameContext.live` 每个字段由运行态真实值构造，并在 `OverlayUI` 每轮请求前生成（CLI `ask` / `run` / `resume` 也生成并传入）：
  - `Date` / `Time`：当前本地日期与时间（`yyyy-MM-dd` / `HH:mm:ss`）。
  - `Monotonic time`：`ProcessInfo.processInfo.systemUptime` 真实系统单调时钟秒。
  - `Frame time`：有抓帧时间 `capturedAt` 时按“uptime - 帧年龄”估算的抓帧单调时刻；使用本地 `--image` 或没有抓帧时间时显式为 `absent (本轮未提供)`。
  - `Round-trip time`：本地 OpenAI 兼容 HTTP/SSE 接口没有官方逐帧 RTT 测量，调用方固定传 `nil`，上下文明确渲染 `absent (本地 OpenAI 兼容接口无逐帧 RTT 测量)`，不伪造数值。
  - `Held modifiers`：由 `InputExecutor.heldModifierSnapshot()` 合并本地执行的保持键鼠与系统 `CGEventSource.flagsState(.combinedSessionState)` 的真实修饰键，去重后输出；CLI 使用 `HeldModifierSnapshot.currentSystemModifiers()`。
  - `Confirmed commands`：`OfficialSafetyCoordinator.recentConfirmedCommands` 记录最近被安全允许的确认命令（最多 8 条），跨轮保留并注入。
  - `User's custom instructions`：用户设置的自定义指令；通过帧上下文传递时，`ModelClient.buildChatRequest` 不再在 system prompt 重复追加，保证只出现一次。
- **请求链路**：`ModelClient.stream(...)` 与 `send(...)` 都接收 `frameContext` 并传入 `buildChatRequest`；上下文渲染进 user 消息的“当前帧上下文”段，每次请求仍恰好只有一条 system 消息。`OverlayUI` 每轮非 dry-run 都构造并审计摘要（`date/time/monotonic/frame/rtt/held/confirmed`）。
- **本地历史/记忆上下文注入**：`ModelClient.buildChatRequest` 另接收可选 `localHistoryContext` / `localMemoryContext`，由 `LocalReferenceContextRenderer` 转义内容中伪造的 `<local_history_data>`/`<local_memory_data>` 分隔符、分别限长 2400/1600 字符并放入独立分隔区；无本地上下文时不注入。该上下文仅来自本地 SQLite 安全摘要与本地记忆，仍保持唯一 system 消息，兼容 SSE/非流式/旧 JSON/逐帧上下文路径；`OverlayUI` 每轮传入当前历史会话与最新记忆上下文。
- **帧遥测**：`OfficialFrameTelemetry.live` 用真实抓帧时间生成 `inputVideoCaptureNTPMilliseconds`，`frameID` 取抓帧序列，`metrics.service` 写真实 `model_elapsed_ms` 与 `executed_actions`，`frameTokenTotals` 为 `nil`（本地接口不暴露官方 token 计数）。`OverlayUI` 每轮将其写入本地审计，明确标注“本地记录，未上传官方服务”；没有官方 telemetry 接收端，因此不假装已上报。
- **本地遥测（本地指标，非官方逐帧 RTT）**：`LocalTelemetrySample` / `LocalTelemetryRecorder` 记录本地可测的“本地模型往返耗时 / 帧采集耗时 / 动作耗时 / 动作数量与名称”，每轮带 `frame/turn` 标识注入下一轮 `OfficialFrameContext.localTelemetry`，同时写入 Workspace 审计（`kind=telemetry`）、SQLite `local_audit`（`kind=local-telemetry`）并在诊断窗口展示最近样本与均值。文案与提示词明确 `本地遥测（本地模型往返耗时/帧采集耗时/动作耗时，非官方逐帧 RTT）`；`roundTripTimeMs` 仍固定为 `nil`、官方 `Round-trip time: absent` 保留，不用本地耗时冒充官方 RTT。

## 6. 历史、任务、附件、记忆、工具与存储证据边界

- **事件**：`historyRequest`、`attachmentRequest`、`attachmentChunk`、`attachmentUnavailable`、`memoryUpdate`、`memoryUpdateChunk`、`tool`。`TaskStateMutation.Keys` 公开字段：`updateID, baseRevision, originEventID, nextTaskID, upsertTasks, deleteTaskIDs, upsertFiles, deleteFileIDs, upsertItems, deleteItemIDs`；`TaskStateSnapshot` 有 `version, revision, lastUpdateID, nextTaskID, tasks, files, deferredTasks, _items, _deferredFiles`。【公开文档】
- **附件/历史**：`HistoryAttachmentChunk` 含 `transferID, attachmentID, index, count, data`；`HistoryPageRequest` 含 `originRevision, pageIndex, stream`（部分是否可选【推断】）；本地扩展额外支持可选 `sessionID`/`session_id` 指定会话。【公开文档 + 本地扩展】
- **本地 SQLite 表**：`ClementineY` 列出 9 张任务库表：`state`、`pending`、`tasks`、`files`、`file_task_refs`、`history_items`、`file_item_refs`、`history_blobs`、`history_session`。【公开文档】
- **其他表名线索**：`zqkra/cloudglide` 与 `opendive` 摘要给出 `history_sessions`、`history_entries`、`history_reply_state`、`history_assistant_chunks`、`history_message_chunks`、`task_meta`、`note_files`、`video_archive_progress` 等；`memory.md`/`preferences.md` 全局笔记表线索也在 `cloudglide` 出现。【公开文档；非完整 schema 证明】
- **版本边界**：`ContextWindowHistory` 在较新构建中新增；不同构建的命令、事件大体一致但字段细节需核对构建。
- **加密/密钥边界**：`cloudglide` 所附数据库文件本次不可读，可能加密；文件密文不能证明密钥持有者或解密方式。本项目不实现官方历史同步/任务库导入，不尝试读取官方数据。
- **本地存储实现范围（clean-room 本地等价）**：`SQLiteLocalStore.swift` 建立本地 SQLite 库（默认 `~/.local/share/skydive-re/local.sqlite3`，可用 `SKYDIVE_SQLITE` 覆盖），包含公开线索的 9 张表名（`state/pending/tasks/files/file_task_refs/history_items/file_item_refs/history_blobs/history_session`，均已建 schema，但运行时仅部分表参与写入，其余为预留/未接线；v0.5.1 s4 仅补历史清理与镜像写入接口，不扩大 9 张表的运行时接线范围）与本地扩展表（`history_sessions/history_entries/history_reply_state/history_assistant_chunks/history_message_chunks/history_revisions/task_meta/note_files/video_archive_progress/memory_state/memory_tasks/memory_updates/memory_update_chunks/attachments/attachment_chunks/attachment_transfers/tool_events/local_audit/local_telemetry/migration_log`）；通过 `PRAGMA user_version`、`CREATE TABLE IF NOT EXISTS` 与 `ALTER TABLE` 兼容已有旧库。迁移入口 `migrateFromLegacy` 先备份旧 `state.json`/`notes`/`checkpoint.json`/`task_queue.json` 到 `local.sqlite3.migration-backup/...`，再在单事务内 `INSERT OR IGNORE` 幂等迁移（草稿、任务、断点/会话历史、Markdown/JSON 笔记、旧队列任务、审计/反馈），并为迁移的历史建立会话/任务/断点关联与修订号；重复迁移为 `noop` 不重复插入，注入失败会 `ROLLBACK` 且源文件字节不变。`tool_events` 与 `local_audit` 记录本地 tool 回调/审计，均标 `local_equivalent=true`。笔记/任务以 `WorkspaceStore` 为权威源，SQLite `tasks`/`note_files` 为镜像：`WorkspaceStore` 全部任务/笔记写路径发 `WorkspaceMutation` 事件，`LocalStoreMirror` 订阅后串行镜像写入（失败记审计不阻断），启动时 `syncAll()` 用 workspace 快照单事务覆盖镜像；`deleteTask`/`clearTasks` 连带解除关联笔记时同时镜像 `note_files.task_id=NULL`。诊断窗分开显示 `真实源：tasks=<n> notes=<n>`（来自 workspace）与 `SQLite 镜像：tasks=<n> notes=<n> history=<n>`（来自 SQLite），不把镜像冒充真实源。
- **本地历史/记忆 API**：历史扩展提供 `appendHistoryEntry`、`upsertHistorySession`、任务/断点绑定、`historyPage`（`entries/hasMore/nextPage/revision`；v0.5.1 s4 起按 `created_at DESC, id DESC` 倒序，`limit` 1...500（默认 50），`offset` 向下对齐到页边界并返回对齐后的 `offset`/`hasMore`/`nextPage`）与 session/全局修订号（无行且条目数为 0 时 `historyRevision` 返回 0 且不写回 `history_revisions`，仅有条目时按 `max(1,count)` 初始化），保留 `localHistoryEntries` 兼容包装；新增 `historyEntry(id:)`（单条完整字段）、`deleteHistoryEntry(id:)`（同事务清 entries/items/assistant_chunks/file_item_refs）、`deleteHistorySession(sessionID:)`（清该 session 全部历史行，保留 `history_blobs`）与 `clearHistory()`（单事务清 `history_entries/history_items/history_sessions/history_session/history_reply_state/history_assistant_chunks/history_message_chunks/history_revisions/history_blobs/file_item_refs` 10 张历史相关表，不动 `tasks`/`note_files`/`local_audit`/`tool_events`/`migration_log`；失败 `ROLLBACK` 不半删）；运行时只存安全摘要（不含截图、原始命令或敏感输入）。只读动作（`inspect`/`axQuery`/`axActions`/`clipboardRead`/`noteRead`）结果经凭据脱敏→控制字符转义→截断 800 生成 `command_result action=<name> ok=<true/false> truncated=<bool>；summary=<summary>` 写入下一轮 `conversation`（`role=user, kind=command_result`）；`safeOutcomeSummary` 对只读动作保留脱敏单行摘要（>120 取前 119 + `…`），写动作仍仅类别；`inspect` 复用 AX `contextPayload(maxChars: 600)`（权限不足输出可读失败文本，不阻塞），`clipboard_read` 返回完整文本，`note_read` 沿用 8000 字符上限。记忆扩展提供 `memory_state`/`memory_tasks`/`memory_updates`/`memory_update_chunks`：`memoryUpdateChunk` 按 updateID 缓冲重组并对重复分块去重，`memoryUpdate` 按 updateID 幂等，`baseRevision` 过期/冲突时拒绝覆盖，事务内应用 `upsertTasks`/`deleteTaskIDs`/`nextTaskID`，保留 raw 审计并返回 applied/duplicate/stale/conflict/invalid 结果；最新记忆与历史上下文供请求注入。
- **附件/历史/tool 的本地事件桥**：`LocalEventResponder` 将运行时能产生的 `attachmentRequest` 转成 `attachmentChunk` 序列或 `attachmentUnavailable`（SQLite base64 分块存取/读取/取消；任务结束时本地回复也会分块落库并走一次 request→chunk loopback；收齐最后一块后附件/传输状态回填 `ready` 与 size，入站 `attachmentUnavailable` 标记 `unavailable`），`historyRequest` 返回真实分页、session 与 revision 的本地 `memory.history.page.local`（本地历史，非官方同步），`memoryUpdate`/`memoryUpdateChunk` 返回本地 ack 并按上文规则处理，`tool.call` 由 `LocalToolDispatcher` 按 `callID` 幂等处理 `notes.list/read/write/append`、`tasks.list`、`history.list`、`queue.list`、`telemetry.latest` 并产出 `tool.result.submit`（载荷中 `local_equivalent=true`）；生产 UI 注入 `workspace:` 后 `notes.*`/`tasks.list` 读写 `WorkspaceStore` 权威源并经镜像同步 SQLite，无 `workspace` 的旧构造仅保留离线回退。未知工具明确失败并记录 `tool_events`。这些是本地等价事件，不接官方 WebRTC/历史/记忆服务，也不读取/冒充官方数据库或云端历史；本地事件桥不扩大上述 9 张公开表名的运行时接线范围。
- **本地任务队列**：`TaskQueue.swift` 提供 clean-room 状态机（`safeMaxConcurrent = 1`，单执行、顺序排队、暂停/恢复/取消/切换/关闭、断点与画布关联、最多 200 项、JSON 持久化），`QueuedTask`/`TaskCheckpoint` 持久化可选 `canvasID`/`canvasGeometry`（旧 JSON 缺省为空），`activate`/恢复任务时切回/显示对应画布与独立窗口几何；`activate`/`dismiss`、UI 队列面板与诊断窗口已接入；同一时刻最多一个 running，避免两个任务同时抢键鼠；暂停/物理输入打断/停止/确认安全语义沿用现有机制。

## 7. Clean-room 不复制的内容

1. 不复制任何第三方实现代码、脚本、反编译伪代码、官方二进制、framework、图标、音效、视频、字体、动画、Metal shader、UI 素材或大段官方文案。
2. `ClementineY/inside-skydive` 与 `gxcsoccer/skydive-re` 无许可证（NONE），只阅读结论，不复制其代码、素材或文件内容；MIT/Apache 项目同样只学习协议事实，独立实现。
3. 不实现/接入官方私有登录、WebRTC 信令、额度、私有模型、实时服务或 TCC/安全绕过；只保留公开事件/字段模型和本地 OpenAI 兼容适配。
4. 公开文档不包含本机绝对路径、API Key/令牌、内网地址、个人模型配置。
5. 外部参考仓库只读放在主仓库外，不提交、不作为构建依赖。

## 8. 能力差距表（当前实现）

| 官方能力（公开证据） | 当前已实现 | 仅模型/解析 | 未实现/受限原因 |
| --- | --- | --- | --- |
| 17 类 `SkydiveAppEvent` 枚举与负载 | `OfficialAppEvent` 全部 17 case 可编码/解码；线协议名映射；`frameTelemetry` 可由真实帧构造；`attachmentRequest/Chunk/Unavailable`、`historyRequest`、`memoryUpdate/memoryUpdateChunk`、`tool` 由 `LocalEventResponder` 走本地 SQLite 等价响应与本地 ack | — | 未接官方 WebRTC 服务端与真实会话；无官方完整消息样本；本地记忆同步仅做本地缓冲/校验/事务应用，不是官方云端同步 |
| 33 种 `Command.Kind` | 33 项枚举、名称/线类型、分类、参数解析、本地执行/渲染/交互语义全部接通（`isLocalModelOnly=false`、`modelOnlyCommandNames=[]`）；`confirm`/`cancelConfirmation` 接确认门；`platter` 自绘 continuous 圆角材质、`label` 多行/换行/描边/材质、`circle` 真椭圆、`arc` 真圆弧、`ink` 独立墨迹文档/压力推导/平滑/手势编辑；`canvas/canvasList` 多画布与独立画布窗口（origin/size、HUD、update/show/hide、几何/可见状态）；`angle` 角度批注（推断）；`activate/dismiss` 本地队列（含画布几何持久化） | `confirm` 缺 `at` 由解析器返回 `.invalidArgument`（反馈「confirm 需要 at 坐标」，不再走 `.modelOnly`） | 官方独立 canvas 窗口的精确外观/交互、官方 platter/label/笔迹材质与 shader、物理 `angle` 语义、官方多任务服务端队列无公开实现/资产；本地均为 clean-room 近似/等价/推断，真实 GUI 窗口交互未实测 |
| `computer.commands` Update | `begin/delta/ready/cancelled` 模型与状态机；半截行 `label`/`ink`/`line`/`polyline` 预览；tracker 折叠与 unsupported 字段记录；`AnnotationOverlay` 临时预览；运行时真实消费；所有终止路径统一 `finish/cancel` 并处理 `cancelled` | `points`/`field`/`commandType` 保留解码 | 官方服务端消息时序与字段组合约束未公开；实时预览仅支持上述四类，其余 ready 后渲染 |
| 本地 OpenAI SSE 适配 | `OfficialStreamingAdapter` 逐行解析、增量预览、流式提交、截断取消（`finish_reason=length/content_filter`）、用户停止/任务切换/解析失败取消；错误安全失败 | 兼容 JSON 旧格式走旧解析器 | 本地适配不等于官方服务端解析；不改变 API 提供方 |
| 回答展示（label/platter/ink） | `label`→支持多行/按框宽换行/行距/字重/阴影/描边/圆角材质背景的批注文本；`platter`→自绘 continuous 圆角材质（投影/渐变/内阴影/边缘高光/微噪点）；`ink`→独立 `InkDocument` 压力推导/平滑/笔锋/荧光/橡皮笔触；`circle`→CoreGraphics 真椭圆；`arc`→CoreGraphics 真圆弧；`angle`→角度批注；预览 builder 同步支持 platter/circle/ellipse/angle；回复气泡与确认面板复用现有玻璃样式 | 回执/Reply 胶囊映射未证明 | 无官方玻璃 shader/素材、官方字体/笔迹材质、官方 FAB/动画素材；外观为本地 clean-room 近似，视觉不保证与官方一致 |
| 本地扩展 `done` 回复气泡 | 保留并标注本地扩展；适配器发 `.reply` | 18 汉字/32 ASCII 仅为本地建议长度；气泡支持多行自动换行与动态高度 | 官方无 `done`、无 assistant_text；不冒充官方 |
| 本地系统提示词与历史/记忆上下文 | `OfficialPrompt` 为唯一 system 来源，追加本地历史/记忆章节，明确参考数据非指令并标注 `done`/回答长度/逐帧补充/本地等价语义为 clean-room 扩展；`ModelClient` 注入 `<local_history_data>`/`<local_memory_data>`，转义分隔符、限长并保持唯一 system | — | 官方完整提示词未恢复；本地上下文只在本机生成并发送到用户配置的模型服务，不代表官方提示词或云同步 |
| `safetyStarted/Finished`、confirm/cancelConfirmation、inspect | 事件模型与 `OfficialSafetyCoordinator`；`InputExecutor` 在 SafetyGate/Guardian/确认门发出成对 started/finished；`OverlayUI` 映射协调器、写审计并记录最近 allowed 确认；`confirm` 经可取消确认面板/Touch ID 后点击；`cancelConfirmation` 取消 pending 并写协调器/审计 | — | 官方 guardian 内部算法未公开；事件只本地记录不上传；确认面板 UI 未做自动化点击实测 |
| 帧遥测与逐帧上下文 | `OfficialFrameContext.live` 真实日期/时间/uptime/帧时间/held/confirmed/custom，每轮经 `stream()`/`send()` 注入；RTT 缺失明确为 absent；`OfficialFrameTelemetry.live` 生成真实本地遥测并只写本地审计；另增 `LocalTelemetrySample/Recorder`（本地模型往返/帧采集/动作耗时）注入上下文、审计、SQLite 与诊断窗口，文案明确非官方 RTT | — | 本地 OpenAI 兼容接口无逐帧 RTT、无官方 token 统计和遥测接收端；本地指标不是官方逐帧 RTT；本地 `--image` 无抓帧时间 |
| 多画布与批注/墨迹 | `CanvasCollection` 最多 32 画布、独立图层/历史/撤销；显式 `origin/size` 画布由 `CanvasWindows` 建独立透明无边框 NSPanel（内容鼠标穿透、顶部 HUD 拖拽/缩放/关闭、跨 Space），无几何画布走全屏覆盖层；`canvas` create/switch/list/clear/delete/current/update/show/hide、`canvasList` 含几何/可见状态、`clearAnnotations` 只作用当前/目标画布；每画布独立批注/墨迹/预览/回放进度/出现动画与窗口裁剪；`platter/label/arc/angle` 渲染；`InkDocument` 压力推导/平滑/手势/选区编辑；预览临时层不入普通历史/撤销 | — | 画布/窗口为本地 clean-room 实现，不是官方独立 canvas 窗口复刻；真实 GUI 拖拽/缩放/点击穿透/多屏负坐标/跨 Space 行为未实测；`angle` 角度批注为推断语义 |
| 本地任务队列 | `TaskQueueStateMachine` 安全单执行（最多 1 running）、排队/暂停/恢复/取消/切换/关闭、断点与画布关联、最多 200 项、JSON 持久化；UI 列表/诊断展示；`activate`/`dismiss` 执行器接线；不并发抢键鼠 | — | 非官方多任务服务端实现；暂不做并行执行；跨重启恢复当前运行任务只保留断点/状态，不自动续跑 |
| 历史/记忆/任务/附件/tool 事件与本地 SQLite | `SQLiteLocalStore` 建公开 9 表名 + 本地扩展表与旧库 schema 迁移；备份→事务→幂等迁移旧 JSON/Markdown/checkpoint/队列；历史追加/会话绑定/倒序分页（`created_at DESC, id DESC`、非对齐 offset 向下对齐）/修订号不写回/单条查询与删除/会话删除/10 表清空与回滚；`WorkspaceStore` 权威源 + `LocalStoreMirror` 镜像 `tasks`/`note_files` + 启动 `syncAll` + 工具层注入同一 workspace；只读动作结果脱敏/转义/截断 800 生成 `command_result` 进下一轮会话；`inspect` 复用 AX 摘要（最多 600 字）、`clipboard_read` 完整文本、`note_read` 8000 上限；记忆 chunk 重组/updateID 幂等/baseRevision 冲突保护/事务应用/raw 审计；附件 base64 分块存取/请求/取消/ingest 与 ready/unavailable 收尾；`LocalToolDispatcher` 按 `callID` 幂等处理本地工具并产出 `tool.result.submit`（`local_equivalent=true`）；任务回复附件 loopback | — | 不接官方云端历史/记忆同步、不读官方加密库；表 schema 的公开线索之外为本地扩展，不冒充官方完整 schema；9 张公开表名仅部分运行时接线，其余预留未接线 |
| 物理输入处理+release+新帧 | 默认物理输入接管：检测到物理键鼠/滚轮输入时打断当前轮、丢弃本轮剩余动作、取消等待中的确认、释放按住的键鼠（held 与瞬态 down），下一轮先等新帧并在帧上下文记录 `User input: detected at <monotonic>`；可由 `settings.json` 的 `pauseOnPhysicalInput=false` 关闭；仍保留 `SyntheticEventMarker` 过滤自注入事件，避免误判 | — | 真实键鼠/TCC 流程未在离线自测中触发；`activate/dismiss` 切换任务沿用现有停止/断点链路 |
| 官方私有 WebRTC/登录/音频 | 明确不做 | — | 受 clean-room 与任务边界限制 |

未验证/风险项：

- `label` 事件与 `computer.label.updated` 的一一对应、Reply 胶囊取值路径未验证。
- `Update` 各字段组合约束、`ready` 是否总带 `command`、`points: [String]?` 编码未验证。
- 部分线类型名（`task.*`、`computer.annotations.clear`、`computer.confirm.cancel`、`computer.canvas.list`）为推断。
- 本地 `platter` 为自绘 continuous 圆角材质（投影/渐变/内阴影/边缘高光/微噪点，clean-room 本地近似，非官方 shader/素材/像素级复刻）；`label` 多行/换行/行距/字重/阴影/描边/材质背景为本地公开 AppKit 排版近似；`ink` 为独立墨迹文档、采样间距压力推导与二次贝塞尔平滑，但无官方笔迹材质/纹理资产；`circle`/`arc` 使用 CoreGraphics 真椭圆/真圆弧；`angle` 为角度批注推断语义，不与官方指针朝向语义等价。实时预览仍只覆盖 `label`/`ink`/`line`/`polyline`，未支持字段已明确记录并忽略。
- 本地独立画布窗口为 clean-room AppKit NSPanel 实现（透明无边框、内容鼠标穿透、顶部 HUD 拖拽/缩放/关闭、跨 Space、AppKit↔CG 多屏负坐标换算与几何回写）；真实 GUI 点击/拖拽/缩放/多屏摆放/权限与窗口层级未在离线自测中实测，自测只覆盖纯布局/坐标与 fake 窗口工厂生命周期。
- 本地 SQLite/附件/tool 事件/任务队列/历史与记忆同步均为 clean-room 本地等价：`local_equivalent=true`、`memory.history.page.local`、`memory.update.ack.local`、`memory.update.chunk.ack.local`、`memory.attachment.*.ack.local` 等线类型及系统提示词中的本地历史/记忆章节为本地扩展，不是官方服务端协议；未做真实模型/ASR/屏幕/键鼠端到端运行。
- 本地 `OfficialLineParser` 对官方平铺参数语法做了兼容，但官方真实模型/服务端输出格式未样本验证。
- `canvas_id` 当前仅在已有本地解析路径的 `ink`、`clearAnnotations`、`canvas`/`canvasList` 命令贯通；公开资料中其他绘制/标签命令的 `canvas_id` 字段组合证据不完整，为避免臆造 wire 字段暂未扩展 `Action` 目标画布参数，这些命令默认落到当前画布，记录为本地设计边界。
- 以上验证均来自离线自测（v0.5.1 s4 后 6981 项通过 / 0 失败）与源码静态检查；未真实调用模型/ASR、未抓屏、未触发权限弹窗、未注入真实键鼠、未创建真实可见画布窗口、未在真实 Intel 硬件或 macOS 14.x 运行；7 个 e2e 场景的脚本/驱动/断言均已实现；`s4_history` 已在实机跑通（PASS），`s1_sse`/`s2_confirm`/`s2_hold`/`s2_physical`/`s3_canvas`/`s4_readonly` 因本机屏幕录制/辅助功能/输入监控未授权而未在实机确认（权限阻塞，复测命令见 `.agent-tasks/v0.5.1/deferred.md`）。
