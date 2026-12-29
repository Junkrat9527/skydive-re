# 变更日志

## [2026-12-29] plan | v0.5.1 机制差距修复（执行/解析/帧/历史）

- **背景**：2026-12-29 多 harness 三路只读审查（`.agent-tasks/2026-12-29-mechanism-gap-review/SUMMARY.md`）对比开源与逆向参考后确认体验差集中在四类机制问题；用户确认做审查汇总 1–4 项 + 原第 5 项（物理输入打断/释放/等新帧/帧上下文告知），**不做** Freefall 式后台键鼠/三档模式。
- **grill 决策点摘要**：
  1. 版本范围：1–4 + 原第 5 项（不做后台键鼠）
  2. 版本号：v0.5.1（非 v0.6.0）
  3. 物理输入策略：打断本轮剩余动作 + 释放模型按住键鼠 + 等新帧 + 帧上下文告知模型（不整任务暂停、不弹窗，设置可关；关闭方式：编辑 `settings.json` 的 `pauseOnPhysicalInput=false`，设置页不新增行为项，保持极简设置只留模型/ASR）
  4. 技术设计：需要，先 tech-design（命中新模块边界/跨 slice 决策/数据模型变更）
  5. Slice 拆分：4 个（s1 解析与流边界 / s2 执行层重构+人工接管 / s3 帧新鲜度与坐标 / s4 只读结果回传+历史窗与 SQLite 单源）
  6. 验收方式：自测 + 构建签名安装 App + 实机运行效果验收（本地假模型 SSE 服务驱动）
  7. 提交与发布：完整发布（commit + push + tag + Release 资产 + 版本号 0.5.1）
  8. 规划文档落点：docs/ 四件套（`docs/VERSIONS/`、`docs/CONTRACT.md`、`docs/ROADMAP.md`、`docs/CHANGELOG.md`）
- **是否技术设计**：触发 tech-design（规划定稿后、开发前先走）
- **产出**：新建版本文档 `docs/VERSIONS/v0.5.1-mechanism-fixes.md`（4 个 slice 规划）
- **更新页面**：
  - `docs/ROADMAP.md`：当前目标改为 v0.5.1，路线表新增一行
  - `docs/CONTRACT.md`：新建契约库，写入 A1–A10、B1–B3 占位、C1–C2、D1–D3、E1–E4 与“本版本明确不做”（初审后补 D3 剪贴板写入规则、E3 运行效果验收、E4 发布交付）
  - `docs/CHANGELOG.md`：本条记录
- **用户已过目**：2026-12-29 通过 AskUserQuestion 逐项确认 grill 的 8 个决策点（范围/版本号/物理输入策略/技术设计/4 个 slice/验收方式/完整发布/docs 四件套落点），用户确认摘要即本节“grill 决策点摘要”；用户明确取消 Freefall 式后台键鼠，改回“物理输入默认打断 + 释放按住键鼠 + 等新帧 + 帧上下文告知”方案。
- **执行方式**：规划定稿并过审查循环后，先 tech-design，再按 dev-loop 执行
- **审查循环**：已完成并终裁 **PASS**（终裁日期 2026-12-29；P0=0、P1=0、新增 P2=0、新增 P3=0）。
  - 初审报告：`.review/2026-12-29-v0.5.1-plan/review-round1.md`（P0=0、P1=7、P2=10、P3=1）→ 已按 P1-1..P1-7 修复
  - 复审报告：`.review/2026-12-29-v0.5.1-plan/review-round2.md`（P0=0、P1=2、P2=6、P3=1）→ 已按 P1-R1/P1-R2 修复并补 P2-R1..P2-R6
  - 终裁报告：`.review/2026-12-29-v0.5.1-plan/review-round3.md`（P0=0、P1=0、新增 P2=0、新增 P3=0，**终裁 PASS**）
  - 两轮 P2 共 16 条（round1 P2-1..P2-10、round2 P2-R1..P2-R6）均已写入 `.agent-tasks/PROJECT-MEMORY.md` 并标“已修复（2026-12-29）”
- **规划定稿**：审查终裁 PASS，可交接 tech-design（先出设计文档与接口/数据契约写入 `docs/CONTRACT.md` B1–B3 及终态，再进入 dev-loop）
- **当前会话约束**：只做版本规划，不进行开发

## [2026-12-29] design | v0.5.1 机制差距修复 技术设计

- **决策点摘要（ADR-1..11）**：
  1. 动作执行用专用串行 `DispatchQueue` + 线程安全 ledger/control，SSE 消费与动作执行解耦（ADR-1）。
  2. 确认门用 `ConfirmationBroker` + `StreamActivitySuspension` + `streamSeq` 取消屏障，`ConfirmationProviding.confirm(request:)` 带 `commandID`/`streamSeq`，默认 15s，等待不计流超时，放行前重采安全上下文并复核（ADR-2）。
  3. 物理输入默认接管：`pauseOnPhysicalInput` 默认 `true`，用隐藏 `behaviorPolicyVersion=2` 做旧配置一次性迁移，保留 v2 显式 `false` 关闭方式，不改极简设置页（ADR-3）。
  4. 帧结构增加 PTS/处理时刻/显示器世代/显示器 ID/令牌，动作执行前强制 10s 新鲜度校验，动作后取帧用完成时间与最新序号，旧帧/旧世代不返回（ADR-4）。
  5. 无动作无 done 或 done 后尾随文字进入“未执行原文预览”；`doneSeen` 后只缓存不执行，`OfficialReplyParser` 统一流式/非流式结果；一键格式纠错只把原文作为 `format_retry` 观察送入下一轮（ADR-5）。
  6. 笔记/任务以 `WorkspaceStore`/`NotesFileStore` 为权威源，SQLite `tasks`/`note_files` 为镜像，启动对账；`OverlayUI.swift:469` 用同一 workspace 构造 `LocalEventResponder`，工具层读写权威源，诊断窗分列真实源与镜像（ADR-6）。
  7. 只读结果按“凭据脱敏→控制字符转义→截断 800”写成 `command_result` 观察，`safeOutcomeSummary` 保留只读摘要、写动作仅类别（ADR-7）。
  8. `CoordinateMapper.mapActionChecked` 为 canvas 几何映射唯一生产入口，`create/update/move/resize` 的 origin/size 各自成对且可只给一组，非几何 op 带几何拒绝；不可映射/越界/非有限明确失败（ADR-8）。
  9. e2e 用 Python3 标准库假 SSE 服务 + 仅环境变量启用的 App 钩子 + 固定 `ts/scenario/event/data` 的 JSONL 证据，覆盖 7 场景与退出码 0/1/2/3（ADR-9）。
  10. 历史分页改 `created_at DESC, id DESC`，`offset` 向下对齐 `alignedOffset=(offset/limit)*limit` 后再算 `nextPage`；`historyRevision` 无行且条目数为 0 返回 0 不写回；新增单条/按会话删除与单事务 `clearHistory`，会话删除不含无关联列的 `history_blobs`；历史窗清空同时保留 `workspace.clearTasks()` 旧行为（ADR-10）。
  11. `move` 的 `x`/`y` 对象坐标逐轴支持 `absolute`/`relative`，含单轴与混合，使用 `MoveAxis` + `Action.moveAxes` 表示；缺轴执行时保持当前指针该轴坐标，旧数字/`dx/dy`/`relative=` 语义不变（ADR-11）。
- **产出**：新建 `docs/DESIGNS/v0.5.1-mechanism-fixes.md`（完整档：目标与约束、现状盘点、备选方案对比、模块边界、数据模型、接口契约、性能容量、ADR、风险回退、slice 映射、待确认）。
- **更新页面**：
  - `docs/CONTRACT.md`：替换 B1–B3 占位为具体接口/行为契约，新增 B4（canvas 映射）、B5（e2e 假服务/钩子/日志/退出码）与 B6（SSE 事件/统一解析/未执行原文/`move` 单轴与混合对象坐标）；新增 C3（历史倒序分页/删除/清空）、C4（笔记/任务权威源与镜像/诊断计数）、C5（`settings.json` 行为策略默认与迁移）；C1 补齐权威源与镜像定稿，C3 补齐按会话删除表清单，C4 补齐 `OverlayUI.swift:469` workspace 注入；A1–A10/D1–D3/E1–E4 行为语义保持不变。
- **审查循环**：初审报告 `.review/2026-12-29-v0.5.1-design/review-round1.md`（2026-12-29，P0=0、P1=4、P2=6、P3=1）；已按 P1-1..P1-4 与 P2-1..P2-6 修复（见下），待复审。
- **初审修复摘要（P1-1..P1-4、P2-1..P2-6 已闭环）**：① 解析链定为 `OfficialLineParser.parseLine` → 官方 `OfficialCommandResolver.resolve(_ OfficialCommand)` / 本地扩展 `resolve(_ OfficialLocalExtensionCommand)`，新增 `OfficialLocalExtension`/`OfficialLocalExtensionCommand`/`OfficialParsedLine`，17 个规范本地扩展词（`clipboard_clear` 为 `clipboard_release` 别名）；旧 `LineCommandParser` 仅对 `legacyFallbackCommandNames`、旧 `fill <文本>`、旧 JSON 行白名单回退，官方映射别名（`double_click` 等）不在白名单；`buildChatRequest` 去除 JSON-only 提示（P1-1）。② e2e `s2_hold` 使用 `hold button=left`，`holdMouse` 仅为动作类别名（P1-2）。③ `PhysicalInputTakeoverPolicy.shouldTakeOver` 保留 `running`/开关/`!voiceActive`/`!alreadyPausedOrInterrupted`/`graceUntil` 全部守卫并写入 §5.1（P1-3）。④ `historyRevision` 无行且条目数为 0 返回 0 不写回，清空后先 `historyPage`/reload 仍 10 张历史表为 0（P1-4）。⑤ `nextPage` 基于 `alignedOffset` 并给非对齐示例、`clearTasks`/`deleteTask` 同步 `note_files.task_id=NULL`、`StreamActivitySuspension` 原子 `suspendedTotal` + `activeElapsed`/`idleSeconds` + `timeoutSuspension`/`nowProvider` 假时钟、`processSSEPayload` 签名不变且 `.error` 在 stream 分支拦截、SelfTest 补 `:14316`/`:14327`/`:14374` 与迁移边界、README 补升级后关闭说明（P2-1..P2-6）。
- **复审与终裁**：复审报告 `.review/2026-12-29-v0.5.1-design/review-round2.md`（2026-12-29，P0=0、P1=0、P2=1、P3=1）**终裁 PASS**；已按原设计撰写子 agent 回交修订（解析链 `OfficialLineParser.parseLine` → `resolve(_ OfficialCommand)` / `resolve(_ OfficialLocalExtensionCommand)` 分流、17 个规范本地扩展词与 `clipboard_clear` 别名、`legacyFallbackCommandNames` 白名单对齐旧解析器 case、契约判定补齐）。剩余 P2-R2-1（`SelfTest.swift:14311` 首页首条断言 `task_start`→`round_summary` 未列入设计 L180 受影响清单）记入 `.agent-tasks/PROJECT-MEMORY.md`；P3 行号引用（`OfficialProtocol.swift:2216/2882`、`processLine` `:3667-3740`、`StreamingCommands.swift` 9 处行号）按停止条件不处理不记录。
- **设计定稿**：状态 `reviewed`（终裁 PASS），可交接 dev-loop（本回合仍不开始业务代码）。
- **当前会话约束**：只做技术设计，不进行开发；不改业务代码、不跑构建/测试、不 `git commit`。

## [2026-12-30] release | v0.5.1 机制差距修复（执行/解析/帧/历史）落地与收尾

- **版本状态**：已实现并已打包，待用户确认后对外发布（D-06：push/tag/GitHub Release 未执行）。
- **开发记录（s1–s4，均已提交）**：
  - s1 `89dab6f`：`SSEParser` 增 `.error` + `finish()` EOF flush；`ModelClient` 消费 `finish`/呈现 `event: error`、去 JSON-only 提示、统一走 `OfficialReplyParser`；`OfficialProtocol` 统一 `parseLine`（17 本地扩展词、`clipboard_clear` 别名、能力表生成提示词、白名单旧回退、`MoveAxis`/`.moveAxes`、`confirm` 缺 `at` 返回 `.invalidArgument`、未执行原文预览+`format_retry`）；e2e 骨架（`fake_sse_server.py`/`e2e_run.sh`/`E2EScenarioDriver`，`s1_sse`）。selftest 6266/0。
  - s2 `49df50a`：新建 `ActionPipeline.swift`（`TaskActionQueue` 串行 FIFO、`ConfirmationBroker` 单 pending + 取消屏障 + 15s 默认、`StreamActivitySuspension`、`TaskRunControl`、`RoundExecutionLedger`、`HeldInputRegistry`/`ReleaseReport`）；任务级 `InputExecutor`/`ActionSafetyReviewer` 跨轮保留；`releaseAllHeldInputs` 覆盖 stop/Esc/退出/切换/取消/接管；`dragPath`/`typeText` 取消成对；`clipboardWrite` 入文本规则；物理输入默认接管（打断本轮、丢弃剩余、释放 held、等新帧、`OfficialFrameContext.userInputMonotonic`/`User input` 行），`pauseOnPhysicalInput` 默认 true + `behaviorPolicyVersion=2` 一次迁移；`s2_confirm`/`s2_hold`/`s2_physical` 场景；文档口径同步。selftest 6446/0。
  - s3 `dabace6`：`StreamFrame`/`AcquiredFrame` 增 `displayGeneration`/`displayID`/`processedAt`/`presentationTimeSeconds`/`FrameToken`，`capturedAt` 由 PTS 换算；世代递增与清缓冲；单串行采样；`nextFrame` 仅返回 `sequence>after && capturedAt>=minTimestamp && 当前世代/显示器` 的帧；`FrameFreshnessPolicy(maxAgeSeconds:10.0)` 执行前强制；`CoordinateMapper.mapActionChecked` + `CoordinateMappingError`（origin/size 分组、Retina/多屏负坐标、非几何带几何拒绝）为唯一映射入口；`OverlayUI` 注入 `captureIdentityProvider` + `requiresFreshFrameToken=true`；提示词 canvas 口径同步；`s3_canvas` 场景；闭合 s2 P2-5 与 P2-3 残余。selftest 6606/0。
  - s4 `1e44d0c`：`ReadOnlyResultFormatter`/`command_result`（脱敏→转义→800 截断）进下一轮 conversation，`safeOutcomeSummary` 只读保留摘要、写动作仅类别，`inspect` 复用 `contextPayload(maxChars:600)`；`OverlayUI` 审计/历史/断点反馈走脱敏 `ReadOnlyPersistenceFormatter`，`E2EConversationHook` 读已移除断点的内存会话；`SQLiteLocalStore.historyPage` 改 `created_at DESC, id DESC` + 对齐 offset + `hasMore`/`nextPage`，`historyEntry`/`deleteHistoryEntry`/`deleteHistorySession`/`clearHistory`（10 表单事务回滚）、`historyRevision` 空库返回 0 不写回；`WorkspaceStore.onMutation` + `LocalStoreMirror` + 工具层 workspace 注入 + 诊断双来源；历史窗倒序 200 分页/加载更多/详情/删除/清空/reload；`s4_readonly`/`s4_history` 场景；`OFFICIAL_PROTOCOL_SPEC.md`/`ARCHITECTURE.md` 口径修正。selftest 6981/0。
- **关键决策（`.agent-tasks/v0.5.1/decisions.md` D-01..D-19）**：D-01 串行 4 slice；D-06 对外发布前用户确认；D-09 `.review/` 排除 clean-room 守卫；D-11 s1 遗留（`processSSEPayload` public 保留、CLI `run` 未执行原文退出码 0 记 deferred）；D-16① `deleteHistorySession` 只删 session 行；D-17 返回值口径 / `clearHistory` 抛错仍 `clearTasks` / `frameStale` 不发 `command_result` / `failAfterTables` 接受；D-19 版本收尾范围、版本号、打包结果、实机阻塞与复测清单、对外发布待确认。
- **版本号与统计口径**：`scripts/build_app.sh` `CFBundleShortVersionString=0.5.1`、`CFBundleVersion=6`；`Sources/SkydiveRE/ToolMain.swift --version` → `skydive-re 0.5.1 (macOS 15.6.1 clean-room, swiftc build)`；README 版本/资产表/自测 6981 项/校验示例/打包说明；`docs/API_COMPAT.md`/`docs/ARCHITECTURE.md`/`docs/OFFICIAL_PROTOCOL_SPEC.md`/`docs/ROADMAP.md`/`docs/CONTRACT.md`/`docs/VERSIONS/v0.5.1-mechanism-fixes.md` 同步；设计文档 `docs/DESIGNS/v0.5.1-mechanism-fixes.md` 仅第 3 行状态注释改为「已实现」。
- **构建与安装**：`./scripts/build_app.sh` 通过（stable 签名 `ScreenPilot Local Signing`），安装 `/Applications/SkydiveRE.app`；安装版 `--version` 0.5.1；源码与安装版 selftest 均 `通过 6981 项，失败 0 项`，二进制 sha256 一致（`4f08f8ef670814777d5b4505d76fd28049206b7f80db38c561790ed81fc114a4`）。
- **打包（新增 `scripts/package_release.sh`，可重复执行、无第三方依赖）**：三架构 `.dmg` + `.sha256` 全部 `hdiutil verify`、`shasum -a 256 -c`、`codesign --verify --deep --strict` 通过；dmg 内为 `SkydiveRE.app` + `Applications` 软链：
  - `dist/SkydiveRE-0.5.1-macOS-arm64.dmg` 6,097,343 字节 `21edae48f900969095f2e91427d29392fab3e83bdf15754e6fcc49e910960243`
  - `dist/SkydiveRE-0.5.1-macOS-x86_64.dmg` 6,503,451 字节 `b49b565fc12ceb1f4bf3ffb7b7ac65b7d086e3b4935f0b9064522daa41d38497`
  - `dist/SkydiveRE-0.5.1-macOS-universal.dmg` 11,130,959 字节 `60af1598ec2035fa777f8e647bb9613c60093de0059112c983a991e854106067`
  - x86_64 与 universal 的 x86_64 切片经 Rosetta 2 跑 selftest 6981/0；未在真实 Intel 硬件验证；`dist/` 被 `.gitignore` 忽略不进 git。
- **集成验证与设计兑现**：`.agent-tasks/v0.5.1/integration-check.md`（接口定稿 12 项各唯一一份、跨 slice 消费一致、共享文件串行无覆盖、缝隙任务 5 条全部落地；e2e 7 场景脚本/驱动/断言全部就位无占位；`s4_history` 实机 PASS；`s4_readonly` 复测 FAIL 退出码 1=屏幕录制未授权；s1/s2/s3 共 5 场景同因权限未确认，均如实标 ⚠️；设计兑现三态：绝大多数被采用，5 处矛盾/未落地记录在案，以终态实现为准）。
- **遗留/递延**：`.agent-tasks/v0.5.1/deferred.md`（25 条版本级：D-11 CLI 退出码、9 张表运行时接线、`failAfterTables`、`processSSEPayload` public、各 slice P2、bug-001 `inspect` 权限不足 `ok=true`、bug-002 覆盖缺口等 + 7 场景权限复测清单）。
- **CONTRACT 终态**：A1–A10、B1–B6、C1–C5、D1–D3、E1–E4 共 28 条（✅ 18 / ⚠️ 10 / ❌ 0）；B1–B6 正文未改；更新时间 2026-12-30。
- **待主会话**：提交本版本文档/脚本改动（见最终汇报的待提交清单）；按用户确认执行 `git tag v0.5.1`、push 与 GitHub Release 资产上传（`dist/*.dmg` + `*.dmg.sha256`）。
