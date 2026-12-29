import Foundation
import AppKit
import CoreGraphics
import SkydiveRECore

/// 实机验收驱动：仅在 `SKYDIVE_E2E_SCENARIO` 非空时由主线程创建。
/// s1 只实现 `s1_sse`；其余 6 个场景保留注册占位，由后续 slice 补全。
final class E2EScenarioDriver {
    private enum Stage {
        case boot
        case waitingFirstError
        case waitingPreview
        case waitingFinalDone
        case finished
    }

    private static let knownScenarios: Set<String> = [
        "s1_sse", "s2_confirm", "s2_hold", "s2_physical",
        "s3_canvas", "s4_readonly", "s4_history"
    ]
    private static let expectedProse = "这是 s1 固定任务的无标记纯文字，不应被执行或当作回答。"
    private static let finalAnswer = "s1_sse 通过"

    private weak var controller: OverlayController?
    private let scenario: String
    private let logPath: String
    private let isoFormatter = ISO8601DateFormatter()
    private var logHandle: FileHandle?
    private var timer: Timer?
    private var stage: Stage = .boot
    private var pass = true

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
        guard scenario == "s1_sse" else {
            emitStateSnapshot(extra: [
                "implementation": "pending",
                "reason": "该场景骨架已注册，尚待后续 slice 实现"
            ])
            recordAssertion(id: "scenario_implemented", pass: false, detail: "\(scenario) 尚未在 s1 实现")
            finish(exitCode: 1)
            return
        }

        let timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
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
            emitStateSnapshot(extra: [
                "phase": "submitting_first_task"
            ])
            stage = .waitingFirstError
            controller.runE2ETask(prompt: "s1_sse：验证尾事件与流式错误分支")
        case .waitingFirstError:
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
            stage = .waitingPreview
            controller.runE2ETask(prompt: "s1_sse：请只输出一段固定说明文字，不要加 done")
        case .waitingPreview:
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
            stage = .waitingFinalDone
            controller.triggerFormatRetryForE2E()
        case .waitingFinalDone:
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
        case .finished:
            break
        }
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
        let snapshot = controller?.heldInputSnapshotForE2E() ?? (heldKeys: [String](), heldMouseButtons: [String]())
        let session = CGEventSourceStateID.combinedSessionState
        let flags = CGEventSource.flagsState(session)
        var data: [String: Any] = [
            "heldKeys": snapshot.heldKeys,
            "heldMouseButtons": snapshot.heldMouseButtons,
            "transientKeys": [String](),
            "transientMouseButtons": [String](),
            "systemFlagsState": String(format: "0x%llx", flags.rawValue),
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
