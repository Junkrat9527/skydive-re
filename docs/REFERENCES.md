# 公开逆向参考资料

> 更新日期：2026-12-21（公开仓库链接、commit 与文档内容的核查日期）
>
> 用途：本仓库开发前的公开资料索引。只学习思路、接口协议与公开行为证据；不复制第三方代码、反编译伪代码、官方二进制、图标、音效、视频或其他资源。

## 证据标记

- **【公开文档】**：直接阅读了公开仓库中的文档或报告（2026-12-21 抓取）。
- **【本次核查】**：本次对仓库目录、Git 元数据或公开 API 返回做过的直接检查。
- **【作者自述】**：原作者声称的结果，本次未独立复跑。
- **【推断】**：根据多份证据综合得出，仍需验证。
- **【未找到/未验证】**：公开资料中没有找到，或本次没有条件验证。

## 一句话结论

**有。** 公开网络中，`aezizhu/skydive-reverse-engineering` 在二进制反编译覆盖面上领先（作者自述主程序 83,961 份伪代码、Helper 1,218 份、LiveKit 24,270 份，另有 434 个命名 Objective-C 方法与 12 份 REA 报告），是找到的**最完整的公开静态逆向语料库**。但它是第三方静态分析，不能称为官方权威；它主要补强“可检索的反编译代码与元数据”，并没有恢复完整系统提示词或官方回答协议。动态协议验证方面，`TKasperczyk/jarvis-arc` 与 `ClementineY/inside-skydive` 是重要补充。

## 参考项目表

| 项目 | 公开链接 | 许可证 | 逆向覆盖 | 完整度 / 可信度 | 可学习内容 | commit / 核查日期 |
| --- | --- | --- | --- | --- | --- | --- |
| aezizhu/skydive-reverse-engineering | <https://github.com/aezizhu/skydive-reverse-engineering> | MIT（原始文档与分析）；另见仓库 DISCLAIMER | 官方 Skydive 主程序 83,961 份伪代码、Helper 1,218 份、LiveKitWebRTC 24,270 份；434 个命名 Objective-C 方法；12 份 REA 元数据报告；SVE 函数与 Hopper 失败函数的原始反汇编 | **静态逆向覆盖最强**；目录与函数索引已核查，数量来自作者自述；全部为第三方静态分析，未做动态复现 | 反编译语料检索、Objective-C dispatch 元数据、类/ivar、Hopper 失败时的反汇编补法、UI/协议/schema 报告写法 | `d870b52` / 2026-12-21 |
| TKasperczyk/jarvis-arc（skydive-research） | <https://github.com/TKasperczyk/jarvis-arc> | MIT | 静态字符串/符号分析 + 实机 WebRTC 探测；17 类服务端→客户端事件、33 种命令、媒体参数、会话 bootstrap、Linux harness 规格；37 次会话未观察到返回音频 | **动态协议证据最强**；作者自述有实机探测结果，含完整脚本与实现；本次未独立复跑，账号与环境相关 | 当前 v1 事件与命令清单、流式更新、媒体/时序、无返回音频、探测方法与结果对照；只看协议结论，不复制脚本实现 | `aa401c3` / 2026-12-21 |
| ClementineY/inside-skydive | <https://github.com/ClementineY/inside-skydive> | **未声明许可证（NONE）** | 两个公开构建的 Swift 元数据；每构建 266 个字段/payload 类型、13 个未解引用；1,829/1,838 个字段描述符、33 种命令、19 个本地动作、9 张任务库表；可复现检查脚本与离线浏览器 | |
| wenfengwang/opendive | <https://github.com/wenfengwang/opendive> | MIT | 基于公开 bundle 的静态 teardown；协议纠正、事件与命令清单、流式执行、UI/状态库、安全与接管、已知未知项 | 中高；文档把 OBSERVED 与 INFERRED 分开，含对旧结论的纠正；本次只读文档，未复跑 | 当前 v1 的“服务端解析后下发结构化命令”结论；`CommandFormat` 本地解析线索；`label`/`platter`/`ink` 回答方式；UI 与任务库细节 | `9bfc924` / 2026-12-21 |
| wr-web/openskydive | <https://github.com/wr-web/openskydive> | Apache-2.0 | 静态 clean-room teardown；官方文档、系统卡与公开 bundle 的字符串/符号/元数据、JS 外壳分析 | 中等；以产品能力与公开文档对照为主，反编译深度不如 aezizhu | 系统卡中的安全机制、产品行为边界、观察/推断标记方式 | `51c7826` / 2026-12-21 |
| OttoOps/opendyv | <https://github.com/OttoOps/opendyv> | Apache-2.0 | `Skydive v1` 协议规格：鉴权与发现、WebRTC 信令、请求/事件/命令 schema、CLI 实现 | 中高；文档结构清晰、错误处理与安全边界写得细；本次只读文档 | 协议字段与消息顺序、凭据脱敏、错误响应边界、可验证的 probe 思路 | `ba9ec9b` / 2026-12-21 |
| gxcsoccer/skydive-re | <https://github.com/gxcsoccer/skydive-re> | **未声明许可证（NONE）** | 报告 + 原生复刻实现；覆盖 bundle 结构、命令词表、绘图语法、公开 API 对照 | 中等；分析部分可用，但仓库主体是仿制实现，**不是主要逆向资料**；无许可证，禁止复制 | 只可参考报告中的公开字符串/结构结论；不采用其实现或资源 | `de8771f` / 2026-12-21 |
| zqkra/cloudglide | <https://github.com/zqkra/cloudglide> | MIT | `docs/SKYDIVE_REA_FINDINGS.md` 等静态 REA 摘要；列出 `history_reply_state`、`history_assistant_chunks`、`history_message_chunks` 等表名 | 中等偏低；有价值的是 schema 线索；所附数据库文件本次无法读取，可能是加密或不可解析 | 历史/回复相关表名与数据模型线索；作为线索而非结论 | `e841be7` / 2026-12-21 |
| leezhuuuuu/Skydive-Research | <https://github.com/leezhuuuuu/Skydive-Research> | MIT | 公开资料整理与 clean-room 设计蓝图 | 低（作为逆向证据）；不是深入二进制逆向项目 | 产品行为梳理、实现蓝图；不作为协议或提示词证据 | `3bf7737` / 2026-12-21 |

### 低价值旁支（不计入主要逆向成果）

以下仓库主要是 CLI / 控制适配 / 仿制或互操作实现，不是对官方二进制的深入逆向，只列为实现参考，不作为协议证据：

- `PallavAg/skydive-mac-cli`（MIT，`77c9bae`，2026-12-21）
- `Eileenes/skydive-control`（MIT，`75c06bd`，2026-12-21）
- `wangyuxinwhy/skydive-cli`（MIT，`b0a1cd7`，2026-12-21）
- `zkcpku/OpenWebSkydive`（MIT，`88fec66`，2026-12-21）

## 关键发现（与当前开发直接相关）

### 1. 动作与回答：当前官方 v1 没有独立的 `assistant_text` / `reply` 事件

- **【公开文档 + 本次核查】** `ClementineY/inside-skydive` 对两个构建提取的 `SkydiveTransceiver.SkydiveAppEvent` 共 17 个 case：`created`、`attachmentRequest`、`attachmentChunk`、`attachmentUnavailable`、`historyRequest`、`memoryUpdate`、`memoryUpdateChunk`、`accepted`、`commands`、`label`、`safetyStarted`、`safetyFinished`、`tool`、`inspectStarted`、`frameTelemetry`、`error`、`closed`。**没有 `assistant_text`、`assistantText`、`reply` 或 `message` 之类 case。** 其中 `label` 的负载是两个字符串（第二个可选），`commands` 是一批 `Update`。
- **【公开文档】** `TKasperczyk/jarvis-arc` 的 live probe 结论同样把当前通道描述为 `SkydiveEvents/1` 的结构化命令更新；其 17 类事件清单与上面的枚举一致，没有模型文本或助手回复事件。
- **【公开文档 + 推断】** `wenfengwang/opendive` 直接总结：在 `skydive_v1` 上 Mac 不接收模型文本再自行解析，而是接收服务端已解析的分阶段结构化命令更新（`begin` → `delta` → `ready` 或 `cancelled`）；Skydive 不在应用内做语音合成，回答主要通过屏幕上的 `label`、`platter`、`ink` 展示。这是当前最清楚的“回答不走文本事件”的解释，但“Reply 胶囊到底对应 `label` 事件还是 `computer.label.updated` 通知”仍未逐项证明。
- **【公开文档 + 未验证】** `aezizhu` 文档提到旧协议/历史层字符串中存在 `assistant_text`、`command`、`command_result`、`observation`、`reasoning`、`system_prompt` 等命名，并提到会话参数 `systemPrompt`、`commandSyntax`、`systemPromptTemplateSHA256`。这些与当前 v1 事件枚举不是同一层：更可能是旧 WebSocket/本地历史模型或服务端下发参数的痕迹，**不能当作“当前 v1 有 assistant_text 回答事件”的证据**。

### 2. 官方命令清单里没有 `done`，官方回答靠屏幕标注

- **【公开文档】** 多份资料给出的当前服务端命令种类均为 33 个，例如 `move`、`click`、`drag`、`scroll`、`press`、`hold`、`hotkey`、`text`、`sleep`、`wait`、`stop`、`hangup`、`release`、`inspect`、`box`、`fill`、`rect`、`line`、`platter`、`circle`、`arc`、`polyline`、`label`、`canvas`、`ink`、`angle`、`confirm`、`cancelConfirmation`、`canvasList`、`clearAnnotations`、`activate`、`dismiss`、`finish`。**没有 `done`。**
- **【公开文档】** `TKasperczyk` 报告在 37 次实机会话中没有收到任何返回音频 RTP 包，并称主二进制里没有音频播放桩；`opendive` 也指出应用内没有语音合成，答案用 `label`/`platter`/`ink` 呈现。也就是说，官方“回答”主要是一种视觉标注行为，而不是我们项目里的文字气泡。
- **【公开文档 + 推断】** 官方唯一的动作/回答分类器线索是本地存在的 `DesktopInput.CommandFormat {literalText, reply, appAction}`，以及 `streaming_parser`、`tokenCommand` 等名字。`opendive` 明确说这更可能服务于非 v1 后端（例如旧 DRIVER / WebSocket / 开发者引擎），当前 v1 用服务端结构化命令。**该分类器的精确语义和输入输出规则没有在公开资料中恢复。**

### 3. 对当前项目“显式 `done <回答>`”设计的结论

- **【推断，基于公开证据】** 官方当前 v1 既不使用 `done` 作为回答命令，也没有独立文本回复事件；因此我们的 `done <简短回答>` 应明确保持为 **clean-room 协议约定**，不能写成“复刻官方回答命令”。
- **【文档】** 当前源码/架构说明已经把 `done` 标为 clean-room 选择，并说明官方 `done` 字符串只出现在任务状态 SQL 中；这一边界是正确的，建议继续保持。
- **【文档】** 动作/JSON 参数、`type`/`draw_text` 文本、未标记自然语言不进入气泡，只有显式 `done` 或旧 JSON `done.message` 进入回答；这与“官方当前用屏幕标注而非文本回复事件”并不冲突，但属于独立设计，不应宣传为官方行为。
- **【公开资料未找到】** 官方的文本过滤规则、回答长度限制、截断策略、字体/气泡显示逻辑没有在公开逆向项目中找到可验证结论。项目当前 `FinalReplyText.recommendedMaxCJKCharacters = 18` / `recommendedMaxASCIICharacters = 32` 是从早期界面几何推导的本地建议长度常量；回复气泡已支持多行自动换行与动态高度，该常量不是官方限制或显示硬上限。

### 4. 系统提示词与上下文

- **【公开文档】** `aezizhu` 与 `opendive` 都把系统提示词、命令语法、提示词哈希、模型选择、上下文重置等描述为**服务端下发**，客户端只保存/使用；本次没有找到任何公开项目给出完整官方系统提示词原文。
- 可见的只是短片段与结构线索，例如：`Start each command on its own line.`、`release` 无参数并清除所有保持状态、逐帧头部的日期/时间/单调时钟/帧时间/往返时间/修饰键/已确认命令字段、`User's custom instructions:` 等。它们说明官方模型上下文确实包含逐帧状态与固定指令，但不足以复原完整提示词。
- **【建议】** 我们的提示词继续按自有协议自行编写；可借鉴“命令分行、显式释放、逐帧状态头、用户自定义指令”这些结构思想，不照搬官方文案或模板。

### 5. 流式、会话、任务循环、安全与存储

- **流式更新**：【公开文档】当前 v1 的 `computer.commands` 使用 `Update`，包含 `op: begin | delta | ready | cancelled`、`id`、`inputVideoCaptureNTPMilliseconds`、`command {body, kind, ink?, waitTimestamp?}`、`preview`、`beginsTyping`、`append`、`inkPreview`、`points`。心算是服务端边生成边下发，客户端在 `ready` 后执行、在 `delta` 阶段可预览打字/墨迹。具体组合约束仍未被公开证据完全确定。
- **会话与历史**：【公开文档】服务端可下发 `historyRequest`、`memoryUpdate`、`memoryUpdateChunk`、`attachmentRequest`、`attachmentChunk`、`attachmentUnavailable`；`accepted` 带提交 ID；工具调用通过 `tool` 事件与 `tool.result.submit` 往返。`ClementineY` 确认两个构建中有 `ContextWindowHistory`、上下文重置相关字段。
- **任务循环**：【公开文档】任务状态和笔记存于本地 SQLite；`ClementineY` 列出 9 张任务库表，`opendive` 列出历史/任务/附件/笔记/归档表（包括 `history_sessions`、`history_entries`、`history_reply_state`、`history_assistant_chunks`、`history_message_chunks`、`task_meta`、`tasks`、`note_files`、`video_archive_progress` 等）。`zqkra` 也给出 `history_reply_state` 等表名作为线索。
- **安全**：【公开文档】有 `safetyStarted` / `safetyFinished`、`confirm` / `cancelConfirmation`、`inspect`；用户物理输入会打断当前任务、释放所有保持的键鼠并发送 NACK，要求新画面后才继续。这可以作为我们安全状态机的设计参考，但不应实现官方私有鉴权或私有后端协议。
- **ASR/TTS/录制**：【公开文档 + 作者自述】官方把麦克风音频作为 48 kHz 立体声 Opus 实时上传，服务端直接消费音频；应用内没有语音合成，也没有返回音频。录制/归档相关只在本地任务库表名和视频归档进度字段中可见。我们的本地/HTTP ASR、流式 ASR、TTS 与录制功能属于独立实现，不应声称与官方一致。
- **UI/资源**：【公开文档】官方 UI 包括 composer、活动 platter、悬浮标注（玻璃 platter、label、形状、栅格墨迹、单独 canvas 窗口，最多 32 个）、完成回执动画等。**只学习交互概念与布局证据，不复制任何图标、音效、视频、字体、Metal shader、动画素材或官方文案。**

## Clean-room 使用规则

1. **只取思想与证据，不取素材与代码**：可以读公开报告、协议字段、事件名、命令名、行为描述；不得复制或搬运第三方代码、脚本、反编译伪代码、官方二进制、framework、图标、音效、视频、字体、动画、UI 素材或大段官方文案。
2. **许可证边界**：MIT/Apache-2.0 项目也仍受许可证与署名要求约束；本项目对第三方实现只做独立实现，不直接复制。`ClementineY/inside-skydive` 与 `gxcsoccer/skydive-re` **未声明许可证**，只能阅读结论，禁止复制其中任何代码、素材或文件内容。
3. **公开文档脱敏**：本文件及后续公开文档不写个人本机绝对路径、真实 API Key/令牌、内网地址、个人模型配置或任何凭据；外部资料统一写公开仓库链接与 commit。
4. **不引入私有协议/绕过能力**：官方私有实时协议、登录、额度、TCC 权限绕过等只作为行为证据理解；本项目继续只走用户配置的 OpenAI 兼容接口和公开系统 API。
5. **临时 clone 不入库**：外部仓库只放在工作区外做只读查阅，不提交进本仓库，不作为构建依赖。
6. **区分证据等级**：写文档或代码注释时标注“公开文档 / 实测 / 作者自述 / 推断 / 未验证”，不把推断写成官方事实。

## 后续开发检查清单

- [ ] 改动动作协议、回答展示、提示词、安全策略或 UI 行为前，先查本文件，确认是否已有公开证据可参考。
- [ ] 不把 `done`、回答长度限制、本地提示词模板写成“官方协议/官方限制”；`done` 保持为 clean-room 约定。
- [ ] 若实现 v1 事件兼容，只按公开事件名/字段做独立解析；不接入官方私有登录、私有信令或绕过能力。
- [ ] 不增加来源不明的素材、反编译片段、第三方脚本或二进制；不复制无许可证仓库内容。
- [ ] 公开文档只写公开 URL 与 commit；检查不出现个人绝对路径、密钥、内网地址、个人模型信息。
- [ ] 新发现与当前结论冲突时，优先核对构建版本与协议层（v1 / 旧 WebSocket / 本地历史），并在文档中更新证据等级。

## 未验证、未找到与已知限制

- **未找到**：官方完整系统提示词原文；官方回答文本过滤/截断/长度限制规则；官方文本回复气泡的精确取值函数。
- **未验证**：`assistant_text` 字符串的精确来源与是否只属于旧协议/历史记录；`DesktopInput.CommandFormat {literalText, reply, appAction}` 的完整输入输出语义；官方 Reply 胶囊与 `label` 事件/`computer.label.updated` 的逐一对应关系。
- **未复跑**：`TKasperczyk` 的实机探测结果、`aezizhu` 的反编译数量与全部 83,961 份伪代码质量、`ClementineY` 的离线检查，本次均只读公开文档与仓库元数据，未重跑官方应用或第三方脚本。
- **版本差异**：`aezizhu`、`opendive`、`opendyv` 主要针对较早的公开构建；`ClementineY` 对比了两个公开构建。跨资料引用时必须核对版本，不能默认所有结论适用于同一构建。
- **未找到更权威来源**：除 OpenAI 官方公开产品文档/系统卡外，没有发现官方 Skydive 源码或官方协议规范；所有“官方逆向”均为第三方分析，可信度来自可复现的二进制/偏移/字符串证据，而不是官方背书。
