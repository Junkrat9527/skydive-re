import Foundation
import AppKit
import CoreGraphics
import SkydiveRECore

/// 实机验收驱动：仅在 `SKYDIVE_E2E_SCENARIO` 非空时由主线程创建。
/// s1/s2/s3/s4 场景均已实现。
final class E2EScenarioDriver {
    private enum Stage {
        case boot
        case s1WaitingFirstError
        case s1WaitingPreview
        case s1WaitingFinalDone
        case s2ConfirmWaiting
        case s2HoldCrossRoundHeld
        case s2HoldStopHeld
        case s2HoldStopDone
        case s2HoldConfirmPending
        case s2HoldConfirmDone
        case s2HoldSwitchHeld
        case s2HoldSwitchDone
        case s2HoldExitHeld
        case s2HoldExitCheck
        case s2PhysicalHold
        case s2PhysicalDone
        case s3CanvasWaiting
        case s4ReadonlyWaiting
        case s4HistoryWaiting
        case finished
    }

    private static let knownScenarios: Set<String> = [
        "s1_sse", "s2_confirm", "s2_hold", "s2_physical",
        "s3_canvas", "s4_readonly", "s4_history"
    ]
    private static let expectedProse = "这是 s1 固定任务的无标记纯文字，不应被执行或当作回答。"
    private static let finalAnswer = "s1_sse 通过"
    private static let s4FakeKey = "sk-s4FakeKey1234567890ABCD"
    private static let s4FakePassword = "s4FakePass987654321"
    private static let s4HistorySessionID = "s4-history"

    private weak var controller: OverlayController?
    private let scenario: String
    private let logPath: String
    private let isoFormatter = ISO8601DateFormatter()
    private var logHandle: FileHandle?
    private var timer: Timer?
    private var stage: Stage = .boot
    private var pass = true
    private var confirmTaskStartedAt: Date?
    private var holdCrossRoundObserved = false
    private var physicalTaskStartedAt: Date?
    private var physicalInjectedAt: Date?
    private var exitReleaseDeadline: Date?
    private var s4HistoryLatestEntryID = ""
    private var s4HistoryLatestText = ""

    init(controller: OverlayController, scenario: String) {
        self.controller = controller
        self.scenario = scenario
        self.logPath = (ProcessInfo.processInfo.environment["SKYDIVE_E2E_LOG"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func start() {
        guard !logPath.isEmpty else {
            fputs("E2E_DRIVER_ERROR missing SKYDIVE_E2E_LOG\n", stderr)
            exit(2)
        }
        let url = URL(fileURLWithPath: logPath)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: logPath, contents: nil)
            logHandle = try FileHandle(forWritingTo: url)
        } catch {
            fputs("E2E_DRIVER_ERROR open log: \(error.localizedDescription)\n", stderr)
            exit(2)
        }
        emit("scenario_start", data: ["scenario": scenario])

        guard Self.knownScenarios.contains(scenario) else {
            recordAssertion(id: "scenario_registered", pass: false, detail: "未知场景：\(scenario)")
            finish(exitCode: 2)
            return
        }
        let implementedScenarios: Set<String> = [
            "s1_sse", "s2_confirm", "s2_hold", "s2_physical",
            "s3_canvas", "s4_readonly", "s4_history"
        ]
        guard implementedScenarios.contains(scenario) else {
            emitStateSnapshot(extra: [
                "implementation": "pending",
                "reason": "该场景骨架已注册，尚待后续 slice 实现"
            ])
            recordAssertion(id: "scenario_implemented", pass: false, detail: "\(scenario) 尚未实现")
            finish(exitCode: 1)
            return
        }

        let interval: TimeInterval = scenario == "s1_sse" ? 0.15 : (scenario == "s2_hold" ? 0.04 : 0.05)
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.tick()
        }
    }

    private func tick() {
        guard stage != .finished, let controller else { return }
        switch stage {
        case .boot:
            guard !controller.running else { return }
            switch scenario {
            case "s1_sse":
                emitStateSnapshot(extra: [
                    "phase": "submitting_first_task"
                ])
                stage = .s1WaitingFirstError
                controller.runE2ETask(prompt: "s1_sse：验证尾事件与流式错误分支")
            case "s2_confirm":
                confirmTaskStartedAt = Date()
                emitStateSnapshot(extra: [
                    "phase": "submitting_confirm_task"
                ])
                stage = .s2ConfirmWaiting
                controller.runE2ETask(prompt: "s2_confirm：验证同流模型取消确认")
            case "s2_hold":
                holdCrossRoundObserved = false
                emitStateSnapshot(extra: [
                    "phase": "submitting_hold_cross_round"
                ])
                stage = .s2HoldCrossRoundHeld
                controller.runE2ETask(prompt: "s2_hold：跨轮按住与释放")
            case "s2_physical":
                physicalInjectedAt = nil
                physicalTaskStartedAt = Date()
                emitStateSnapshot(extra: [
                    "phase": "submitting_physical_task"
                ])
                stage = .s2PhysicalHold
                controller.runE2ETask(prompt: "s2_physical：物理输入接管并等新帧")
            case "s3_canvas":
                emitStateSnapshot(extra: [
                    "phase": "submitting_canvas_task"
                ])
                stage = .s3CanvasWaiting
                controller.runE2ETask(prompt: "s3_canvas：验证 canvas 几何映射")
            case "s4_readonly":
                _ = ClipboardService.write("token=\(Self.s4FakeKey) password=\(Self.s4FakePassword)")
                emitStateSnapshot(extra: [
                    "phase": "submitting_readonly_task",
                    "clipboard_seeded": true
                ])
                stage = .s4ReadonlyWaiting
                controller.runE2ETask(prompt: "s4_readonly：验证只读结果脱敏回传")
            case "s4_history":
                guard let store = controller.localStore else {
                    recordAssertion(id: "s4_history_store_ready", pass: false, detail: "SQLiteLocalStore 不可用")
                    emitStateSnapshot(extra: ["phase": "s4_history_store_missing"])
                    finish(exitCode: 1)
                    return
                }
                let base = Date().timeIntervalSince1970 - 600.0
                var seedFailure: String?
                for index in 0..<450 {
                    let text = "历史条目 \(index)"
                    do {
                        let entry = try store.appendHistoryEntry(
                            sessionID: Self.s4HistorySessionID,
                            role: index % 2 == 0 ? "user" : "assistant",
                            kind: "round_summary",
                            text: text,
                            createdAt: Date(timeIntervalSince1970: base + Double(index))
                        )
                        if index == 449 {
                            s4HistoryLatestEntryID = entry.id
                            s4HistoryLatestText = text
                        }
                    } catch {
                        seedFailure = error.localizedDescription
                        break
                    }
                }
                if let seedFailure {
                    recordAssertion(id: "s4_history_seed_450", pass: false, detail: "写入 450 条历史失败：\(seedFailure)")
                    emitStateSnapshot(extra: ["phase": "s4_history_seed_failed"])
                    finish(exitCode: 1)
                    return
                }
                recordAssertion(id: "s4_history_seed_450", pass: true, detail: "经 SQLiteLocalStore.appendHistoryEntry 写入 450 条历史（createdAt 单调递增）")
                emitStateSnapshot(extra: [
                    "phase": "s4_history_seeded",
                    "seeded": 450,
                    "latest_id": s4HistoryLatestEntryID
                ])
                stage = .s4HistoryWaiting
            default:
                break
            }
        case .s1WaitingFirstError:
            let audit = controller.workspace.audit()
            let waitObserved = audit.contains { record in
                record.kind == "action" && record.message.contains("wait(ms: 50)")
            }
            guard !controller.running else { return }
            let finalMessage = controller.lastTaskFinalMessage
            let errorObserved = finalMessage.contains("s1_fake_error_401")
            recordAssertion(
                id: "s1_tail_event_wait",
                pass: waitObserved,
                detail: waitObserved
                    ? "尾事件缺空行仍执行 wait(ms: 50)，并进入下一请求"
                    : "未在审计日志观察到 wait(ms: 50) 执行"
            )
            recordAssertion(
                id: "s1_stream_error_reason",
                pass: errorObserved,
                detail: errorObserved
                    ? "第 2 请求 event: error 已呈现原因 s1_fake_error_401"
                    : "未在任务结果观察到 s1_fake_error_401，实际：\(finalMessage)"
            )
            emitStateSnapshot(extra: [
                "phase": "first_task_finished",
                "wait_observed": waitObserved,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_task_final_message": finalMessage
            ])
            guard waitObserved, errorObserved else {
                finish(exitCode: 1)
                return
            }
            stage = .s1WaitingPreview
            controller.runE2ETask(prompt: "s1_sse：请只输出一段固定说明文字，不要加 done")
        case .s1WaitingPreview:
            guard !controller.running else { return }
            let preview = controller.roundUnexecutedPreview
            let previewObserved = preview?.reason == .proseWithoutDone
                && preview?.text.trimmingCharacters(in: .whitespacesAndNewlines) == Self.expectedProse
            let notUsedAsAnswer = controller.lastVisibleAnswer == nil
                && controller.lastTaskFinalMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && controller.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let pausedWithCheckpoint = controller.lastTaskStatus == TaskCheckpoint.statusPaused
                && controller.recoveryCheckpoint != nil
            let previewPass = previewObserved && notUsedAsAnswer && pausedWithCheckpoint
            recordAssertion(
                id: "s1_unexecuted_preview",
                pass: previewPass,
                detail: previewPass
                    ? "无 done 纯文字进入未执行原文预览，未执行、未当作回答，并暂停保留断点"
                    : "预览断言失败：reason=\(preview?.reason.rawValue ?? "nil") status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
            )
            emitStateSnapshot(extra: [
                "phase": "unexecuted_preview",
                "unexecuted_preview_reason": preview?.reason.rawValue ?? "",
                "unexecuted_preview_text": preview?.text ?? "",
                "unexecuted_preview_lines": preview?.rawLineCount ?? 0,
                "last_task_status": controller.lastTaskStatus,
                "last_task_final_message": controller.lastTaskFinalMessage,
                "last_visible_answer": controller.lastVisibleAnswer ?? "",
                "retry_available": controller.roundUnexecutedPreviewRetryAvailable
            ])
            guard previewPass else {
                finish(exitCode: 1)
                return
            }
            stage = .s1WaitingFinalDone
            controller.triggerFormatRetryForE2E()
        case .s1WaitingFinalDone:
            guard !controller.running else { return }
            let audit = controller.workspace.audit()
            let retryObserved = audit.contains { $0.kind == "format-retry" }
                && (controller.lastFormatRetryObservation?.contains(Self.expectedProse) ?? false)
            let visibleAnswer = controller.lastVisibleAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let completed = controller.lastTaskStatus == TaskCheckpoint.statusCompleted
                && visibleAnswer == Self.finalAnswer
                && controller.replyText.trimmingCharacters(in: .whitespacesAndNewlines) == Self.finalAnswer
            let pass = completed && retryObserved
            recordAssertion(
                id: "s1_format_retry_done",
                pass: pass,
                detail: pass
                    ? "格式纠错写入 format_retry 观察并恢复下一轮，第 4 请求返回 done s1_sse 通过"
                    : "格式纠错结果不符：status=\(controller.lastTaskStatus) visible=\(visibleAnswer) retry=\(retryObserved)"
            )
            emitStateSnapshot(extra: [
                "phase": "format_retry_done",
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_visible_answer": visibleAnswer,
                "last_task_final_message": controller.lastTaskFinalMessage,
                "format_retry_observed": retryObserved
            ])
            finish(exitCode: pass ? 0 : 1)
        case .s2ConfirmWaiting:
            guard !controller.running else { return }
            let audit = controller.workspace.audit()
            let messages = audit.map(\.message)
            let safetyCancelled = audit.contains { record in
                record.kind == "safety"
                    && record.message.contains("safetyFinished")
                    && record.message.contains("checkID=confirm-")
                    && record.message.contains("outcome=cancelled")
            }
            let executorCancelled = audit.contains { record in
                record.kind == "safety"
                    && record.message.contains("[confirm] confirm 未确认（模型请求 cancelConfirmation），未点击")
            }
            let sourceAudit = messages.contains { $0.contains("模型请求 cancelConfirmation") }
            let clickAudit = messages.contains { message in
                message.contains("[confirm] 已允许一次")
                    || message.contains("confirm 用户已确认")
                    || message.contains("已允许一次: confirm")
            }
            let streamTimeoutAudit = messages.contains { message in
                message.contains("流式响应超时")
                    || message.contains("streamTimeout")
                    || message.contains("模型流式响应超过时长上限")
            }
            let duration = confirmTaskStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            let confirmationResult = (safetyCancelled && executorCancelled && sourceAudit) ? "cancelled" : "unknown"
            let confirmationSource = sourceAudit ? "model_cancel" : "unknown"
            let modelCancelPass = confirmationResult == "cancelled" && sourceAudit
            let noClickPass = !clickAudit && controller.confirmCompletion == nil
            let noTimeoutPass = !streamTimeoutAudit && duration < 20
            recordAssertion(
                id: "s2_confirm_model_cancel",
                pass: modelCancelPass,
                detail: modelCancelPass
                    ? "同流 800ms 后 cancelConfirmation 取消确认，safetyFinished outcome=cancelled 且来源为模型请求"
                    : "模型取消确认证据不足：confirmation_result=\(confirmationResult) source=\(confirmationSource)"
            )
            recordAssertion(
                id: "s2_confirm_no_click",
                pass: noClickPass,
                detail: noClickPass
                    ? "确认被取消且未点击、未留下确认面板"
                    : "不应点击但出现点击审计或确认面板仍占用：clickAudit=\(clickAudit) confirmCompletion=\(controller.confirmCompletion != nil)"
            )
            recordAssertion(
                id: "s2_confirm_no_stream_timeout",
                pass: noTimeoutPass,
                detail: noTimeoutPass
                    ? String(format: "确认等待期间流计时挂起，无流超时（耗时 %.2fs）", duration)
                    : String(format: "出现流超时或耗时异常（耗时 %.2fs）", duration)
            )
            emitStateSnapshot(extra: [
                "phase": "s2_confirm_finished",
                "confirmation_result": confirmationResult,
                "confirmation_source": confirmationSource,
                "clicked": clickAudit,
                "stream_timeout": streamTimeoutAudit,
                "duration_seconds": duration,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_task_final_message": controller.lastTaskFinalMessage
            ])
            finish(exitCode: (modelCancelPass && noClickPass && noTimeoutPass) ? 0 : 1)
        case .s2HoldCrossRoundHeld:
            let snapshot = controller.heldInputSnapshotForE2E()
            if !holdCrossRoundObserved, heldHasShiftAndLeft(snapshot) {
                holdCrossRoundObserved = true
                emitStateSnapshot(extra: [
                    "phase": "s2_hold_cross_round_held",
                    "held_phase": "cross_round"
                ])
                recordAssertion(
                    id: "s2_hold_cross_round_held",
                    pass: true,
                    detail: "跨轮 hold key=shift 与 hold button=left 在 heldKeys/heldMouseButtons 中可观察"
                )
            }
            guard !controller.running else { return }
            guard holdCrossRoundObserved else {
                recordAssertion(
                    id: "s2_hold_cross_round_held",
                    pass: false,
                    detail: "跨轮任务结束前未观察到同时按住的 shift 与 left 鼠标键"
                )
                emitStateSnapshot(extra: ["phase": "s2_hold_cross_round_ended_without_held"])
                finish(exitCode: 1)
                return
            }
            let audit = controller.workspace.audit()
            let releaseAudit = audit.contains { record in
                record.kind == "action" && record.message.contains("release(\"all\")")
            }
            let completed = controller.lastTaskStatus == TaskCheckpoint.statusCompleted
                && controller.lastTaskFinalMessage == "s2_hold 通过"
            let finalSnapshot = controller.heldInputSnapshotForE2E()
            let released = heldSnapshotIsEmpty(finalSnapshot) && systemInputStateClean()
            let pass = releaseAudit && completed && released
            recordAssertion(
                id: "s2_hold_cross_round_release",
                pass: pass,
                detail: pass
                    ? "req2 release 释放跨轮 held，任务完成且登记表与 CGEventSource 无残留"
                    : "跨轮释放不符：releaseAudit=\(releaseAudit) completed=\(completed) status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
            )
            emitStateSnapshot(extra: [
                "phase": "s2_hold_cross_round_released",
                "release_audit": releaseAudit,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_task_final_message": controller.lastTaskFinalMessage
            ])
            guard pass else {
                finish(exitCode: 1)
                return
            }
            emitStateSnapshot(extra: ["phase": "s2_hold_submitting_stop"])
            stage = .s2HoldStopHeld
            controller.runE2ETask(prompt: "s2_hold：停止时释放")
        case .s2HoldStopHeld:
            let snapshot = controller.heldInputSnapshotForE2E()
            if heldHasShiftAndLeft(snapshot) {
                emitStateSnapshot(extra: [
                    "phase": "s2_hold_stop_held",
                    "held_phase": "before_stop"
                ])
                recordAssertion(
                    id: "s2_hold_stop_held",
                    pass: true,
                    detail: "停止前观察到 hold key=shift + hold button=left"
                )
                controller.stopTaskForE2E()
                stage = .s2HoldStopDone
                return
            }
            if !controller.running {
                recordAssertion(
                    id: "s2_hold_stop_held",
                    pass: false,
                    detail: "任务在观察到 held 前结束：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
                )
                emitStateSnapshot(extra: ["phase": "s2_hold_stop_ended_without_held"])
                finish(exitCode: 1)
            }
        case .s2HoldStopDone:
            guard !controller.running else { return }
            let audit = controller.workspace.audit()
            let snapshot = controller.heldInputSnapshotForE2E()
            let stopAudit = audit.contains { $0.message.contains("停止请求") || $0.message.contains("任务停止") }
            let stopped = controller.lastTaskStatus == TaskCheckpoint.statusStopped
            let released = heldSnapshotIsEmpty(snapshot) && systemInputStateClean()
            let pass = stopAudit && stopped && released
            recordAssertion(
                id: "s2_hold_stop_release",
                pass: pass,
                detail: pass
                    ? "stop 后任务为 stopped，held 四数组与 CGEventSource 均无残留"
                    : "stop 释放不符：stopAudit=\(stopAudit) status=\(controller.lastTaskStatus)"
            )
            emitStateSnapshot(extra: [
                "phase": "s2_hold_stop_released",
                "stop_audit": stopAudit,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason
            ])
            guard pass else {
                finish(exitCode: 1)
                return
            }
            emitStateSnapshot(extra: ["phase": "s2_hold_submitting_confirm"])
            stage = .s2HoldConfirmPending
            controller.runE2ETask(prompt: "s2_hold：Esc 取消确认时释放")
        case .s2HoldConfirmPending:
            let pending = controller.activeTaskScope?.confirmationBroker.pendingCount ?? 0
            let snapshot = controller.heldInputSnapshotForE2E()
            if pending > 0, heldHasShiftAndLeft(snapshot) {
                emitStateSnapshot(extra: [
                    "phase": "s2_hold_confirm_held",
                    "held_phase": "confirmation_pending",
                    "pending_confirmation_count": pending
                ])
                recordAssertion(
                    id: "s2_hold_confirm_held",
                    pass: true,
                    detail: "确认面板等待期间 heldKeys/heldMouseButtons 仍非空"
                )
                controller.cancelConfirmationForE2E()
                stage = .s2HoldConfirmDone
                return
            }
            if !controller.running {
                recordAssertion(
                    id: "s2_hold_confirm_held",
                    pass: false,
                    detail: "任务在确认面板等待状态前结束：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
                )
                emitStateSnapshot(extra: ["phase": "s2_hold_confirm_ended_early"])
                finish(exitCode: 1)
            }
        case .s2HoldConfirmDone:
            guard !controller.running else { return }
            let audit = controller.workspace.audit()
            let snapshot = controller.heldInputSnapshotForE2E()
            let escAudit = audit.contains { $0.message.contains("Esc 取消") }
            let safetyCancelled = audit.contains { record in
                record.kind == "safety"
                    && record.message.contains("safetyFinished")
                    && record.message.contains("checkID=confirm-")
                    && record.message.contains("outcome=cancelled")
            }
            let blocked = controller.lastTaskStatus == TaskCheckpoint.statusBlocked
            let released = heldSnapshotIsEmpty(snapshot) && systemInputStateClean()
            let pass = escAudit && safetyCancelled && blocked && released
            recordAssertion(
                id: "s2_hold_esc_release",
                pass: pass,
                detail: pass
                    ? "Esc 取消确认后 safetyFinished outcome=cancelled，held 四数组与 CGEventSource 无残留"
                    : "Esc 释放不符：escAudit=\(escAudit) safetyCancelled=\(safetyCancelled) status=\(controller.lastTaskStatus)"
            )
            emitStateSnapshot(extra: [
                "phase": "s2_hold_confirm_released",
                "esc_audit": escAudit,
                "safety_cancelled": safetyCancelled,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason
            ])
            guard pass else {
                finish(exitCode: 1)
                return
            }
            emitStateSnapshot(extra: ["phase": "s2_hold_submitting_switch"])
            stage = .s2HoldSwitchHeld
            controller.runE2ETask(prompt: "s2_hold：切换任务前按住")
        case .s2HoldSwitchHeld:
            let snapshot = controller.heldInputSnapshotForE2E()
            if heldHasShiftAndLeft(snapshot) {
                emitStateSnapshot(extra: [
                    "phase": "s2_hold_switch_held",
                    "held_phase": "before_task_switch"
                ])
                recordAssertion(
                    id: "s2_hold_switch_held",
                    pass: true,
                    detail: "切换任务前观察到 hold key=shift + hold button=left"
                )
                controller.switchTaskForE2E(prompt: "s2_hold：切换后的任务")
                let afterSwitch = controller.heldInputSnapshotForE2E()
                let released = heldSnapshotIsEmpty(afterSwitch) && systemInputStateClean()
                recordAssertion(
                    id: "s2_hold_switch_release",
                    pass: released,
                    detail: released
                        ? "切换任务立即释放 held，held 四数组与 CGEventSource 无残留"
                        : "切换任务后仍有 held 或系统输入状态残留"
                )
                emitStateSnapshot(extra: [
                    "phase": "s2_hold_switch_released",
                    "last_task_status": controller.lastTaskStatus,
                    "last_task_final_message": controller.lastTaskFinalMessage
                ])
                guard released else {
                    finish(exitCode: 1)
                    return
                }
                stage = .s2HoldSwitchDone
                return
            }
            if !controller.running {
                recordAssertion(
                    id: "s2_hold_switch_held",
                    pass: false,
                    detail: "任务在切换前结束：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
                )
                emitStateSnapshot(extra: ["phase": "s2_hold_switch_ended_without_held"])
                finish(exitCode: 1)
            }
        case .s2HoldSwitchDone:
            guard !controller.running else { return }
            let audit = controller.workspace.audit()
            let snapshot = controller.heldInputSnapshotForE2E()
            let switchedAudit = audit.contains { $0.message.contains("切换任务") }
            let newTaskDone = controller.lastTaskStatus == TaskCheckpoint.statusCompleted
                && controller.lastTaskFinalMessage == "s2_hold 切换完成"
            let released = heldSnapshotIsEmpty(snapshot) && systemInputStateClean()
            let pass = switchedAudit && newTaskDone && released
            recordAssertion(
                id: "s2_hold_switch_new_task_done",
                pass: pass,
                detail: pass
                    ? "切换后的 dry-run 任务完成（seq6），held 四数组与 CGEventSource 无残留"
                    : "切换后新任务不符：switchedAudit=\(switchedAudit) status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
            )
            emitStateSnapshot(extra: [
                "phase": "s2_hold_switch_done",
                "switched_audit": switchedAudit,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_task_final_message": controller.lastTaskFinalMessage
            ])
            guard pass else {
                finish(exitCode: 1)
                return
            }
            emitStateSnapshot(extra: ["phase": "s2_hold_submitting_exit"])
            stage = .s2HoldExitHeld
            controller.runE2ETask(prompt: "s2_hold：退出前释放")
        case .s2HoldExitHeld:
            let snapshot = controller.heldInputSnapshotForE2E()
            if heldHasShiftAndLeft(snapshot) {
                emitStateSnapshot(extra: [
                    "phase": "s2_hold_exit_held",
                    "held_phase": "before_app_terminate"
                ])
                recordAssertion(
                    id: "s2_hold_exit_held",
                    pass: true,
                    detail: "退出前观察到 hold key=shift + hold button=left"
                )
                controller.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
                exitReleaseDeadline = Date().addingTimeInterval(1.0)
                stage = .s2HoldExitCheck
                return
            }
            if !controller.running {
                recordAssertion(
                    id: "s2_hold_exit_held",
                    pass: false,
                    detail: "任务在退出检查前结束：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
                )
                emitStateSnapshot(extra: ["phase": "s2_hold_exit_ended_without_held"])
                finish(exitCode: 1)
            }
        case .s2HoldExitCheck:
            let snapshot = controller.heldInputSnapshotForE2E()
            let released = heldSnapshotIsEmpty(snapshot) && systemInputStateClean()
            if !released, let deadline = exitReleaseDeadline, Date() < deadline { return }
            let audit = controller.workspace.audit()
            let quitAudit = audit.contains { $0.message.contains("appQuit") }
            recordAssertion(
                id: "s2_hold_exit_release",
                pass: released,
                detail: released
                    ? "applicationWillTerminate 后 held 四数组与 CGEventSource 无残留"
                    : "applicationWillTerminate 后仍有 held 或系统输入状态残留"
            )
            emitStateSnapshot(extra: [
                "phase": "s2_hold_exit_released",
                "quit_audit": quitAudit,
                "last_task_status": controller.lastTaskStatus
            ])
            finish(exitCode: released ? 0 : 1)
        case .s2PhysicalHold:
            let audit = controller.workspace.audit()
            let holdObserved = audit.contains { record in
                record.kind == "action"
                    && (record.message.contains("hold(\"shift\")") || record.message.contains("hold(shift)"))
            }
            let elapsed = physicalTaskStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            if holdObserved, elapsed > 1.7 {
                let injectedAt = Date()
                let injected = controller.injectPhysicalInputForE2E("键盘")
                physicalInjectedAt = injectedAt
                recordAssertion(
                    id: "s2_physical_injected",
                    pass: injected,
                    detail: injected
                        ? String(format: "hold shift 已执行且在宽限期外（%.2fs）注入物理键盘输入", elapsed)
                        : "injectForE2E 返回 false"
                )
                emitStateSnapshot(extra: [
                    "phase": "s2_physical_injected",
                    "hold_observed": holdObserved,
                    "elapsed_since_start": elapsed,
                    "injected_at": isoFormatter.string(from: injectedAt)
                ])
                guard injected else {
                    finish(exitCode: 1)
                    return
                }
                stage = .s2PhysicalDone
                return
            }
            if !controller.running {
                recordAssertion(
                    id: "s2_physical_injected",
                    pass: false,
                    detail: "任务在观察到 hold 动作前结束：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
                )
                emitStateSnapshot(extra: [
                    "phase": "s2_physical_ended_before_injection",
                    "hold_observed": holdObserved,
                    "elapsed_since_start": elapsed
                ])
                finish(exitCode: 1)
            }
        case .s2PhysicalDone:
            guard !controller.running else { return }
            let audit = controller.workspace.audit()
            let snapshot = controller.heldInputSnapshotForE2E()
            let holdObserved = audit.contains { record in
                record.kind == "action"
                    && (record.message.contains("hold(\"shift\")") || record.message.contains("hold(shift)"))
            }
            let waitObserved = audit.contains { record in
                record.kind == "action" && record.message.contains("wait(ms: 3000)")
            }
            let keyAExecuted = audit.contains { record in
                record.kind == "action"
                    && (record.message.contains("key(\"a\")") || record.message.contains("-> key a"))
            }
            let round1DoneExecuted = audit.contains { record in
                record.kind == "action" && record.message.contains("第1轮 done(")
            }
            let takeoverAudit = audit.contains { record in
                (record.kind == "input" || record.kind == "action")
                    && (record.message.contains("物理键盘输入接管")
                        || (record.message.contains("输入接管") && record.message.contains("已打断当前轮")))
            }
            let freshCapture = audit.first { record in
                record.kind == "capture" && record.message.contains("captured_after_interrupt=true")
            }
            let captureAfterInterrupt = freshCapture != nil
                && (physicalInjectedAt == nil || freshCapture!.timestamp >= physicalInjectedAt!)
            let userInputContext = audit.contains { record in
                record.kind == "model"
                    && record.message.contains("逐帧上下文")
                    && record.message.contains("user_input=")
                    && !record.message.contains("user_input=absent")
            }
            let completed = controller.lastTaskStatus == TaskCheckpoint.statusCompleted
                && controller.lastTaskFinalMessage == "s2_physical 通过"
            let released = heldSnapshotIsEmpty(snapshot) && systemInputStateClean()
            let paused = controller.lastTaskStatus == TaskCheckpoint.statusPaused
                || audit.contains { $0.message.contains("物理输入暂停") || $0.message.contains("pauseTask") }
            let remainingDiscarded = holdObserved && waitObserved && !keyAExecuted && !round1DoneExecuted
            recordAssertion(
                id: "s2_physical_remaining_actions_discarded",
                pass: remainingDiscarded,
                detail: remainingDiscarded
                    ? "物理输入接管后剩余 key a / done 未执行，wait 被中断"
                    : "剩余动作断言失败：hold=\(holdObserved) wait=\(waitObserved) keyA=\(keyAExecuted) round1Done=\(round1DoneExecuted)"
            )
            recordAssertion(
                id: "s2_physical_takeover_and_fresh_frame",
                pass: takeoverAudit && captureAfterInterrupt,
                detail: takeoverAudit && captureAfterInterrupt
                    ? "物理输入接管已打断本轮，并获取打断之后的新帧（captured_after_interrupt=true）"
                    : "物理输入接管或新帧证据缺失：takeover=\(takeoverAudit) capture=\(captureAfterInterrupt)"
            )
            recordAssertion(
                id: "s2_physical_user_input_context",
                pass: userInputContext,
                detail: userInputContext
                    ? "下一轮逐帧上下文包含非 absent 的 user_input 单调时钟"
                    : "未观察下一轮 user_input 逐帧上下文"
            )
            recordAssertion(
                id: "s2_physical_held_released",
                pass: released,
                detail: released
                    ? "物理输入接管后 held 四数组与 CGEventSource 无残留"
                    : "物理输入接管后仍有 held 或系统输入状态残留"
            )
            recordAssertion(
                id: "s2_physical_completed_without_pause",
                pass: completed && !paused,
                detail: (completed && !paused)
                    ? "任务未整任务暂停，下一请求完成后正常结束"
                    : "任务未按预期继续完成：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage) paused=\(paused)"
            )
            emitStateSnapshot(extra: [
                "phase": "s2_physical_finished",
                "hold_observed": holdObserved,
                "wait_observed": waitObserved,
                "key_a_executed": keyAExecuted,
                "round1_done_executed": round1DoneExecuted,
                "takeover_audit": takeoverAudit,
                "capture_after_interrupt": captureAfterInterrupt,
                "user_input_context": userInputContext,
                "injected_at": physicalInjectedAt.map { isoFormatter.string(from: $0) } ?? "",
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_task_final_message": controller.lastTaskFinalMessage
            ])
            let allPass = remainingDiscarded && takeoverAudit && captureAfterInterrupt
                && userInputContext && released && completed && !paused
            finish(exitCode: allPass ? 0 : 1)
        case .s3CanvasWaiting:
            guard !controller.running else { return }
            let framePixel = controller.e2eRoundFramePixel.get()
            let displayBounds = controller.e2eRoundDisplayBounds.get()
            let canvases = AnnotationOverlayController.shared.listCanvases()
            let canvas = canvases.last(where: { $0.title == "E2E" })
            let geometry = canvas?.geometry
            let frameValid = framePixel.map {
                $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0
            } ?? false
            let boundsValid = displayBounds.map {
                $0.minX.isFinite && $0.minY.isFinite && $0.width.isFinite && $0.height.isFinite
                    && $0.width > 0 && $0.height > 0
            } ?? false
            var expectedGeometry: (originX: Double, originY: Double, width: Double, height: Double)?
            if let framePixel, let displayBounds, frameValid, boundsValid {
                let sx = Double(displayBounds.width) / Double(framePixel.width)
                let sy = Double(displayBounds.height) / Double(framePixel.height)
                expectedGeometry = (
                    originX: Double(displayBounds.minX) + 100.0 * sx,
                    originY: Double(displayBounds.minY) + 80.0 * sy,
                    width: 320.0 * sx,
                    height: 180.0 * sy
                )
            }
            let tolerance = 1.0 + 1e-6
            var geometryMatches = false
            if let geometry, let expectedGeometry {
                geometryMatches = abs(geometry.originX - expectedGeometry.originX) <= tolerance
                    && abs(geometry.originY - expectedGeometry.originY) <= tolerance
                    && abs(geometry.width - expectedGeometry.width) <= tolerance
                    && abs(geometry.height - expectedGeometry.height) <= tolerance
            }
            let completed = controller.lastTaskStatus == TaskCheckpoint.statusCompleted
                && controller.lastTaskFinalMessage == "s3_canvas 通过"
            recordAssertion(
                id: "s3_canvas_geometry_mapped",
                pass: geometryMatches,
                detail: geometryMatches
                    ? "canvas 像素几何按截图宽高与显示器 bounds 映射为全局点（误差 ≤ 1pt）"
                    : "canvas 几何映射不符：framePixel=\(String(describing: framePixel)) displayBounds=\(String(describing: displayBounds)) geometry=\(String(describing: geometry)) expected=\(String(describing: expectedGeometry))"
            )
            recordAssertion(
                id: "s3_canvas_completed",
                pass: completed,
                detail: completed
                    ? "s3_canvas 任务完成且最终消息为 s3_canvas 通过"
                    : "s3_canvas 任务未按预期完成：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
            )
            let framePixelPayload: Any = framePixel.map {
                ["width": Double($0.width), "height": Double($0.height)]
            } ?? NSNull()
            let displayBoundsPayload: Any = displayBounds.map {
                [
                    "minX": Double($0.minX),
                    "minY": Double($0.minY),
                    "width": Double($0.width),
                    "height": Double($0.height)
                ]
            } ?? NSNull()
            let canvasGeometryPayload: Any = geometry.map {
                [
                    "originX": $0.originX,
                    "originY": $0.originY,
                    "width": $0.width,
                    "height": $0.height
                ]
            } ?? NSNull()
            let expectedGeometryPayload: Any = expectedGeometry.map {
                [
                    "originX": $0.originX,
                    "originY": $0.originY,
                    "width": $0.width,
                    "height": $0.height
                ]
            } ?? NSNull()
            let canvasTitle = canvas?.title ?? ""
            emitStateSnapshot(extra: [
                "phase": "s3_canvas_finished",
                "framePixel": framePixelPayload,
                "displayBounds": displayBoundsPayload,
                "canvasGeometry": canvasGeometryPayload,
                "expectedGeometry": expectedGeometryPayload,
                "canvas_title": canvasTitle,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_task_final_message": controller.lastTaskFinalMessage
            ])
            finish(exitCode: geometryMatches && completed ? 0 : 1)
        case .s4ReadonlyWaiting:
            guard !controller.running else { return }
            let entries = controller.latestConversationEntriesForE2E()
            let commandEntries = entries.filter { $0.kind == "command_result" }
            let allText = entries.map(\.text).joined(separator: "\n")
            let containsCommandResult = allText.contains("command_result action=")
            let containsRedacted = allText.contains("[REDACTED]")
            let containsRawSecret = allText.contains(Self.s4FakeKey) || allText.contains(Self.s4FakePassword)
            let inspectHasAX = commandEntries.contains { entry in
                entry.text.contains("action=inspect")
                    && (entry.text.contains("axContext") || entry.text.contains("axError"))
            }
            let completed = controller.lastTaskStatus == TaskCheckpoint.statusCompleted
                && controller.lastTaskFinalMessage == "s4_readonly 通过"
            let commandPass = commandEntries.count >= 3 && containsCommandResult
            let redactPass = containsRedacted && !containsRawSecret
            recordAssertion(
                id: "s4_readonly_completed",
                pass: completed,
                detail: completed
                    ? "只读动作任务完成，最终消息为 s4_readonly 通过"
                    : "只读任务未按预期完成：status=\(controller.lastTaskStatus) final=\(controller.lastTaskFinalMessage)"
            )
            recordAssertion(
                id: "s4_readonly_command_result",
                pass: commandPass,
                detail: commandPass
                    ? "下一轮 conversation 含 \(commandEntries.count) 条 command_result（clipboard_read/ax_query/inspect）"
                    : "conversation 缺少 command_result：count=\(commandEntries.count) contains=\(containsCommandResult)"
            )
            recordAssertion(
                id: "s4_readonly_secret_redacted",
                pass: redactPass,
                detail: redactPass
                    ? "只读结果含 [REDACTED]，不含假密钥/假密码原文"
                    : "脱敏断言失败：redacted=\(containsRedacted) rawSecret=\(containsRawSecret)"
            )
            recordAssertion(
                id: "s4_readonly_inspect_ax",
                pass: inspectHasAX,
                detail: inspectHasAX
                    ? "inspect 命令结果包含 AX 摘要或权限失败说明"
                    : "inspect 命令结果未包含 axContext/axError"
            )
            emitStateSnapshot(extra: [
                "phase": "s4_readonly_finished",
                "command_results": commandEntries.map(\.text),
                "contains_redacted": containsRedacted,
                "contains_raw_secret": containsRawSecret,
                "inspect_has_ax": inspectHasAX,
                "conversation_entry_count": entries.count,
                "last_task_status": controller.lastTaskStatus,
                "last_task_end_reason": controller.lastTaskEndReason,
                "last_task_final_message": controller.lastTaskFinalMessage
            ])
            let allPass = completed && commandPass && redactPass && inspectHasAX
            finish(exitCode: allPass ? 0 : 1)
        case .s4HistoryWaiting:
            guard let store = controller.localStore, let history = controller.auxiliaries.historyControllerForE2E else {
                recordAssertion(id: "s4_history_window", pass: false, detail: "历史窗或 SQLite 不可用")
                emitStateSnapshot(extra: ["phase": "s4_history_window_missing"])
                finish(exitCode: 1)
                return
            }
            history.reloadForE2E()
            let firstPage = history.pageInfoForE2E
            let firstRow = history.firstRowEntryForE2E
            let firstPass = history.usingSQLiteHistoryForE2E
                && history.rowCountForE2E == 200
                && (firstPage["total"] as? Int) == 450
                && (firstPage["offset"] as? Int) == 0
                && (firstPage["hasMore"] as? Bool) == true
                && (firstPage["nextPage"] as? Int) == 1
                && (firstRow?["id"] as? String) == s4HistoryLatestEntryID
                && ((firstRow?["title"] as? String)?.contains(s4HistoryLatestText) == true)
            recordAssertion(
                id: "s4_history_first_page",
                pass: firstPass,
                detail: firstPass
                    ? "历史窗首页 200 条倒序（首条为最新 历史条目 449），total=450 nextPage=1"
                    : "首页不符：page=\(firstPage) row=\(String(describing: firstRow)) count=\(history.rowCountForE2E)"
            )
            emitStateSnapshot(extra: [
                "phase": "s4_history_first_page",
                "history_page": firstPage,
                "first_row": firstRow ?? [:]
            ])

            history.loadMoreForE2E()
            let morePage = history.pageInfoForE2E
            let morePass = history.rowCountForE2E == 400
                && (morePage["total"] as? Int) == 450
                && (morePage["offset"] as? Int) == 200
                && (morePage["hasMore"] as? Bool) == true
                && (morePage["nextPage"] as? Int) == 2
            recordAssertion(
                id: "s4_history_load_more",
                pass: morePass,
                detail: morePass
                    ? "加载更多追加到 400 条，offset=200 nextPage=2 hasMore=true"
                    : "加载更多不符：page=\(morePage) rows=\(history.rowCountForE2E)"
            )
            emitStateSnapshot(extra: [
                "phase": "s4_history_load_more",
                "history_page": morePage
            ])

            let detail = history.showFirstRowDetailForE2E()
            let detailMatched = detail?.id == s4HistoryLatestEntryID
                && detail?.text == s4HistoryLatestText
                && (detail?.metadata.isEmpty == false)
            recordAssertion(
                id: "s4_history_detail",
                pass: detailMatched,
                detail: detailMatched
                    ? "查看首条详情走 historyEntry(id:)，id 与最新条目一致"
                    : "详情不符：expectedID=\(s4HistoryLatestEntryID) got=\(detail?.id ?? "nil") text=\(detail?.text ?? "nil")"
            )
            emitStateSnapshot(extra: [
                "phase": "s4_history_detail",
                "detail": [
                    "id": detail?.id ?? "",
                    "sessionID": detail?.sessionID ?? "",
                    "role": detail?.role ?? "",
                    "kind": detail?.kind ?? "",
                    "text": detail?.text ?? "",
                    "metadata": detail?.metadata ?? "",
                    "matched": detailMatched
                ]
            ])

            history.deleteFirstRowForE2E()
            let countAfterDelete = store.historyEntryCount()
            let deletedGone = store.historyEntry(id: s4HistoryLatestEntryID) == nil
            let deletePass = countAfterDelete == 449 && deletedGone
            recordAssertion(
                id: "s4_history_delete_entry",
                pass: deletePass,
                detail: deletePass
                    ? "删除首条后历史总数 449 且该 id 已不可查"
                    : "删除断言失败：count=\(countAfterDelete) deletedGone=\(deletedGone)"
            )
            emitStateSnapshot(extra: [
                "phase": "s4_history_deleted",
                "counts": ["history_entries": countAfterDelete],
                "deleted_id": s4HistoryLatestEntryID,
                "deleted_gone": deletedGone
            ])

            history.clearForE2E()
            // 清空后再驱动一次真实历史窗 reload()（触发 historyPage），确认不会写回 history_revisions。
            history.reloadForE2E()
            let historyTables = [
                "history_entries", "history_items", "history_sessions", "history_session",
                "history_reply_state", "history_assistant_chunks", "history_message_chunks",
                "history_revisions", "history_blobs", "file_item_refs"
            ]
            var tableCounts: [String: Int] = [:]
            for table in historyTables {
                tableCounts[table] = (try? store.rowCount(table: table)) ?? -1
            }
            let revisionAfterReload = store.historyRevision(sessionID: Self.s4HistorySessionID)
            let revisionRowsAfter = (try? store.rowCount(table: "history_revisions")) ?? -1
            let allZero = tableCounts.values.allSatisfy { $0 == 0 }
            let clearPass = allZero && revisionAfterReload == 0 && revisionRowsAfter == 0
            recordAssertion(
                id: "s4_history_clear_all",
                pass: clearPass,
                detail: clearPass
                    ? "清空并 reload() 后 10 张历史表全为 0，historyRevision 返回 0 且未写回"
                    : "清空断言失败：counts=\(tableCounts) revision=\(revisionAfterReload) revisionRows=\(revisionRowsAfter)"
            )
            let tasksCount = (try? store.rowCount(table: "tasks")) ?? -1
            let notesCount = (try? store.rowCount(table: "note_files")) ?? -1
            emitStateSnapshot(extra: [
                "phase": "s4_history_finished",
                "history_page": history.pageInfoForE2E,
                "counts": tableCounts,
                "history_revision_after_reload": Int(revisionAfterReload),
                "history_revision_rows_after_reload": revisionRowsAfter,
                "tasks_count": tasksCount,
                "notes_count": notesCount,
                "using_sqlite_history": history.usingSQLiteHistoryForE2E,
                "row_count": history.rowCountForE2E
            ])
            let allPass = firstPass && morePass && detailMatched && deletePass && clearPass
            finish(exitCode: allPass ? 0 : 1)
        case .finished:
            break
        }
    }

    private func heldHasShiftAndLeft(
        _ snapshot: (heldKeys: [String], heldMouseButtons: [String], transientKeys: [String], transientMouseButtons: [String])
    ) -> Bool {
        snapshot.heldKeys.contains("shift") && snapshot.heldMouseButtons.contains("left")
    }

    private func heldSnapshotIsEmpty(
        _ snapshot: (heldKeys: [String], heldMouseButtons: [String], transientKeys: [String], transientMouseButtons: [String])
    ) -> Bool {
        snapshot.heldKeys.isEmpty
            && snapshot.heldMouseButtons.isEmpty
            && snapshot.transientKeys.isEmpty
            && snapshot.transientMouseButtons.isEmpty
    }

    private func systemInputStateClean() -> Bool {
        let session = CGEventSourceStateID.combinedSessionState
        let flags = CGEventSource.flagsState(session)
        return !flags.contains(.maskShift)
            && !CGEventSource.keyState(session, key: 56)
            && !CGEventSource.buttonState(session, button: .left)
            && !CGEventSource.buttonState(session, button: .right)
            && !CGEventSource.buttonState(session, button: .center)
    }

    private func recordAssertion(id: String, pass: Bool, detail: String) {
        if !pass { self.pass = false }
        emit("assertion", data: [
            "id": id,
            "pass": pass,
            "detail": detail
        ])
    }

    private func emitStateSnapshot(extra: [String: Any]) {
        let snapshot = controller?.heldInputSnapshotForE2E() ?? (heldKeys: [String](), heldMouseButtons: [String](), transientKeys: [String](), transientMouseButtons: [String]())
        let session = CGEventSourceStateID.combinedSessionState
        let flags = CGEventSource.flagsState(session)
        var data: [String: Any] = [
            "heldKeys": snapshot.heldKeys,
            "heldMouseButtons": snapshot.heldMouseButtons,
            "transientKeys": snapshot.transientKeys,
            "transientMouseButtons": snapshot.transientMouseButtons,
            "systemFlagsState": String(format: "0x%llx", flags.rawValue),
            "systemShiftFlag": flags.contains(.maskShift),
            "leftButtonState": CGEventSource.buttonState(session, button: .left),
            "rightButtonState": CGEventSource.buttonState(session, button: .right),
            "centerButtonState": CGEventSource.buttonState(session, button: .center),
            "leftShiftKeyState": CGEventSource.keyState(session, key: 56),
            "screenFrame": NSScreen.main.map { NSStringFromRect($0.frame) } ?? "",
            "auditTail": (controller?.workspace.audit().suffix(8) ?? []).map { record in
                "\(record.kind): \(record.message.prefix(160))"
            }
        ]
        for (key, value) in extra {
            data[key] = value
        }
        emit("state_snapshot", data: data)
    }

    private func emit(_ event: String, data: [String: Any]) {
        guard let logHandle else { return }
        let entry: [String: Any] = [
            "ts": isoFormatter.string(from: Date()),
            "scenario": scenario,
            "event": event,
            "data": data
        ]
        guard let line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else {
            return
        }
        do {
            try logHandle.write(contentsOf: line)
            try logHandle.write(contentsOf: Data("\n".utf8))
            try logHandle.synchronize()
        } catch {
            fputs("E2E_DRIVER_ERROR write log: \(error.localizedDescription)\n", stderr)
        }
    }

    private func finish(exitCode: Int32) {
        guard stage != .finished else { return }
        stage = .finished
        timer?.invalidate()
        timer = nil
        controller?.releaseAllHeldInputsForE2E()
        emitStateSnapshot(extra: [
            "phase": "before_done",
            "cleanup": "releaseAllHeldInputs"
        ])
        let finalPass = pass && exitCode == 0
        emit("scenario_done", data: ["pass": finalPass])
        try? logHandle?.synchronize()
        try? logHandle?.close()
        logHandle = nil
        exit(exitCode)
    }
}
