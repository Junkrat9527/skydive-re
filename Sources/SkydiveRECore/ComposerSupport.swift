import Foundation
import AppKit

/// Composer 尺寸约束：顶部居中的紧凑胶囊 292×56；多行输入只允许纵向增长到上限，绝不横向撑宽。
/// 运行/监听态在胶囊上方显示自绘花朵、下方可叠加较小的步骤胶囊与独立回复气泡。
public enum ComposerMetrics {
    public static let width: CGFloat = 292
    public static let baseHeight: CGFloat = 56
    public static let maxHeight: CGFloat = 220
    public static let baseCardHeight: CGFloat = 56
    public static let maxGrowth: CGFloat = maxHeight - baseHeight
    public static let maxCardHeight: CGFloat = baseCardHeight + maxGrowth
    /// 输入框实际可用文字宽度：292 - 左 18 - 右 10 - 麦克风 28 - 更多预留 22 - 停止按钮 32 - 间距 10。
    public static let textWidth: CGFloat = 172
    public static let fontSize: CGFloat = 15
    /// 展开「更多」面板时额外增加的固定高度（8 间距 + 120 展开卡）。
    public static let expandedExtraHeight: CGFloat = 128
    /// 展开「更多」时的面板宽度（保持胶囊居中，展开卡在下方）。
    public static let expandedWidth: CGFloat = 520
    /// 展开卡内部可用高度（顶栏 28 + 8 + 状态 24 + 8 + 底栏 28 + 上下内边距 24）。
    public static let expandedCardHeight: CGFloat = 120
    public static let expandedGap: CGFloat = 8
    /// 面板上下内边距合计（胶囊自身已包含内边距，独立窗口不再额外加）。
    public static let panelVerticalPadding: CGFloat = 0

    /// 运行/监听态：花朵在上，状态胶囊在下。
    public static let flowerWidth: CGFloat = 42
    public static let flowerHeight: CGFloat = 36
    public static let flowerGap: CGFloat = 4
    /// 主胶囊下方较小的步骤胶囊（单行最小高度；长文案自动换行并随内容增高）。
    public static let secondaryHeight: CGFloat = 40
    public static let secondaryGap: CGFloat = 8
    public static let secondaryFontSize: CGFloat = 13
    public static let secondaryHorizontalPadding: CGFloat = 16
    public static let secondaryVerticalPadding: CGFloat = 10
    /// 独立黑色回复气泡（单行最小高度；长文案自动换行并随内容增高）。
    /// `replyHeight` 保留为兼容旧调用的单行基准高度，不再表示固定高度。
    public static let replyHeight: CGFloat = 40
    public static let replyGap: CGFloat = 8
    public static let replyFontSize: CGFloat = 14
    public static let replyHorizontalPadding: CGFloat = 18
    public static let replyVerticalPadding: CGFloat = 10
    public static let replyMinWidth: CGFloat = 160
    public static let replyMaxWidthLimit: CGFloat = 460
    public static let secondaryMaxWidthLimit: CGFloat = 360
    /// 面板底部与屏幕可见区域之间至少留出的余量，避免多行气泡贴边或超出屏幕。
    public static let screenBottomMargin: CGFloat = 8

    public static var secondaryFont: NSFont {
        .systemFont(ofSize: secondaryFontSize, weight: .medium)
    }

    public static var replyFont: NSFont {
        .systemFont(ofSize: replyFontSize, weight: .semibold)
    }

    /// 胶囊内命中/布局几何：左 18 + 文本 172 + 右控制区 102（更多 24 + 4 + 麦克风 28 + 6 + 停止 32 + 右边距 8）= 292。
    public static let capsuleLeftPadding: CGFloat = 18
    public static let capsuleRightPadding: CGFloat = 8
    public static let stopButtonSize: CGFloat = 32
    public static let micButtonSize: CGFloat = 28
    public static let moreButtonSize: CGFloat = 24
    public static let stopMicGap: CGFloat = 6
    public static let micMoreGap: CGFloat = 4

    public struct CapsuleControlRects: Equatable {
        public let stop: CGRect
        public let mic: CGRect
        public let more: CGRect
    }

    /// 胶囊内文本/输入滚动区，与 `layoutComposer` 使用同一套几何，离线自测验证点击区域不重叠。
    public static func capsuleTextFrame(in capsuleFrame: CGRect, forText text: String) -> CGRect {
        let textHeight = max(lineHeight(), textHeight(forText: text))
        let maxScrollHeight = maxCardHeight - textVerticalPadding
        let scrollHeight = min(maxScrollHeight, textHeight)
        let verticalInset = max(8, (capsuleFrame.height - scrollHeight) / 2)
        return CGRect(
            x: capsuleFrame.minX + capsuleLeftPadding,
            y: capsuleFrame.minY + verticalInset,
            width: textWidth,
            height: scrollHeight
        )
    }

    /// 胶囊右侧控件热区（更多/麦克风/停止圆钮），全部位于胶囊内且互不重叠。
    public static func capsuleControlRects(in capsuleFrame: CGRect, showsStop: Bool) -> CapsuleControlRects {
        let stopX = capsuleFrame.maxX - capsuleRightPadding - stopButtonSize
        let stopY = capsuleFrame.minY + round((capsuleFrame.height - stopButtonSize) / 2)
        let stop = CGRect(x: stopX, y: stopY, width: stopButtonSize, height: stopButtonSize)
        let micMaxX = showsStop ? stopX - stopMicGap : capsuleFrame.maxX - capsuleRightPadding
        let mic = CGRect(
            x: micMaxX - micButtonSize,
            y: capsuleFrame.minY + round((capsuleFrame.height - micButtonSize) / 2),
            width: micButtonSize,
            height: micButtonSize
        )
        let more = CGRect(
            x: mic.minX - micMoreGap - moreButtonSize,
            y: capsuleFrame.minY + round((capsuleFrame.height - moreButtonSize) / 2),
            width: moreButtonSize,
            height: moreButtonSize
        )
        return CapsuleControlRects(stop: stop, mic: mic, more: more)
    }

    public static func lineHeight(font: NSFont = .systemFont(ofSize: fontSize)) -> CGFloat {
        max(1, ceil(font.ascender - font.descender + font.leading))
    }

    /// 单行文字在胶囊内的上下留白；由基准行高与基准高度推导，保证单行正好落在 56 高胶囊里。
    public static var textVerticalPadding: CGFloat {
        max(0, baseCardHeight - lineHeight())
    }

    /// 逐行测量（保留显式换行与末尾空行），固定宽度折行，不依赖 NSTextView 布局循环。
    public static func textHeight(forText text: String, width: CGFloat = textWidth, font: NSFont = .systemFont(ofSize: fontSize)) -> CGFloat {
        let safeWidth = max(1, width)
        let lineH = lineHeight(font: font)
        let lines = text.components(separatedBy: "\n")
        var total: CGFloat = 0
        for line in lines {
            if line.isEmpty {
                total += lineH
                continue
            }
            let rect = (line as NSString).boundingRect(
                with: NSSize(width: safeWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            )
            total += max(lineH, ceil(rect.height))
        }
        return max(lineH, total)
    }

    public static func inputCardHeight(forText text: String, width: CGFloat = textWidth, font: NSFont = .systemFont(ofSize: fontSize)) -> CGFloat {
        let measured = textHeight(forText: text, width: width, font: font) + textVerticalPadding
        return min(maxCardHeight, max(baseCardHeight, ceil(measured)))
    }

    public static func panelHeight(forCardHeight cardHeight: CGFloat) -> CGFloat {
        let clampedCard = min(maxCardHeight, max(baseCardHeight, cardHeight))
        return baseHeight + (clampedCard - baseCardHeight)
    }

    public static func panelHeight(forText text: String) -> CGFloat {
        panelHeight(forCardHeight: inputCardHeight(forText: text))
    }

    /// 展开「更多」面板时高度在紧凑多行高度基础上增加固定展开区；宽度切换为 expandedWidth。
    public static func panelHeight(forText text: String, expanded: Bool) -> CGFloat {
        panelHeight(forText: text, expanded: expanded, showsFlower: false, showsStep: false, showsReply: false)
    }

    /// 步骤胶囊最大宽度：保持胶囊居中，展开面板时最多 360pt，普通面板不超过 292pt。
    public static func secondaryMaxWidth(forPanelWidth panelWidth: CGFloat) -> CGFloat {
        min(secondaryMaxWidthLimit, max(width, panelWidth - 32))
    }

    /// 回复气泡最大宽度：普通面板不超过 292pt，展开面板最多 460pt。
    public static func replyMaxWidth(forPanelWidth panelWidth: CGFloat) -> CGFloat {
        min(replyMaxWidthLimit, max(width, panelWidth - 32))
    }

    /// 多行 `NSTextFieldCell`（居中 + wraps）自身保留的左右水平内边距合计。
    /// 实测 `cellSize(forBounds:)` 会在 frame 宽度之外再扣约 8pt 才用于折行；
    /// 宽度估算与高度测量必须同时扣除这部分，否则会出现「测量认为一行够、实际 cell 折成两行、第二行被裁掉」。
    public static let pillCellHorizontalInset: CGFloat = 8

    /// 通用文案胶囊尺寸：单行时沿用原最小高度；超过最大宽度后自动换行并纵向增高，绝不为空文本收缩到不可读宽度。
    /// 宽度按自然单行宽度估算（含 cell 内边距），但不超出 `maxWidth`；高度按实际可用文本区宽度折行测量，并保留上下留白。
    public static func pillSize(
        forText text: String,
        maxWidth: CGFloat,
        font: NSFont,
        horizontalPadding: CGFloat,
        verticalPadding: CGFloat,
        minimumHeight: CGFloat,
        minimumWidth: CGFloat = 160
    ) -> NSSize {
        let safeMaxWidth = max(1, maxWidth)
        let singleLineWidths = text.components(separatedBy: "\n").map { line in
            ceil((line as NSString).size(withAttributes: [.font: font]).width)
        }
        let measuredWidth = singleLineWidths.max() ?? 0
        let naturalWidth = measuredWidth + horizontalPadding * 2 + pillCellHorizontalInset
        let floorWidth = min(minimumWidth, safeMaxWidth)
        let bubbleWidth = max(floorWidth, min(safeMaxWidth, naturalWidth))
        // 与 `PillLabelView.layout` 及 `NSTextFieldCell` 使用同一可用文本宽度。
        let textWidth = max(1, bubbleWidth - horizontalPadding * 2 - pillCellHorizontalInset)
        let measuredHeight = textHeight(forText: text, width: textWidth, font: font)
        let bubbleHeight = max(minimumHeight, ceil(measuredHeight + verticalPadding * 2))
        return NSSize(width: ceil(bubbleWidth), height: bubbleHeight)
    }

    public static func secondaryPillSize(forText text: String, maxWidth: CGFloat) -> NSSize {
        pillSize(
            forText: text,
            maxWidth: maxWidth,
            font: secondaryFont,
            horizontalPadding: secondaryHorizontalPadding,
            verticalPadding: secondaryVerticalPadding,
            minimumHeight: secondaryHeight,
            minimumWidth: 120
        )
    }

    public static func replyBubbleSize(
        forText text: String,
        maxWidth: CGFloat,
        maxHeight: CGFloat? = nil
    ) -> NSSize {
        let desired = pillSize(
            forText: text,
            maxWidth: maxWidth,
            font: replyFont,
            horizontalPadding: replyHorizontalPadding,
            verticalPadding: replyVerticalPadding,
            minimumHeight: replyHeight
        )
        guard let maxHeight else { return desired }
        return NSSize(width: desired.width, height: max(replyHeight, min(desired.height, maxHeight)))
    }

    public static func panelHeight(
        forText text: String,
        expanded: Bool,
        showsFlower: Bool,
        showsStep: Bool,
        showsReply: Bool,
        stepText: String = "",
        replyText: String = "",
        maxReplyHeight: CGFloat? = nil
    ) -> CGFloat {
        var height = panelHeight(forText: text)
        let currentPanelWidth = panelWidth(expanded: expanded)
        if showsFlower { height += flowerHeight + flowerGap }
        if showsStep {
            let trimmedStep = stepText.trimmingCharacters(in: .whitespacesAndNewlines)
            let stepHeight = trimmedStep.isEmpty
                ? secondaryHeight
                : secondaryPillSize(
                    forText: stepText,
                    maxWidth: secondaryMaxWidth(forPanelWidth: currentPanelWidth)
                ).height
            height += secondaryGap + stepHeight
        }
        if showsReply {
            let trimmedReply = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
            let desiredReplyHeight = trimmedReply.isEmpty
                ? replyHeight
                : replyBubbleSize(
                    forText: replyText,
                    maxWidth: replyMaxWidth(forPanelWidth: currentPanelWidth)
                ).height
            let resolvedReplyHeight = max(ComposerMetrics.replyHeight, min(desiredReplyHeight, maxReplyHeight ?? desiredReplyHeight))
            height += replyGap + resolvedReplyHeight
        }
        if expanded { height += expandedExtraHeight }
        return height
    }

    public static func panelWidth(expanded: Bool) -> CGFloat {
        expanded ? expandedWidth : width
    }

    public static func panelSize(forText text: String) -> NSSize {
        NSSize(width: width, height: panelHeight(forText: text))
    }

    public static func panelSize(forText text: String, expanded: Bool) -> NSSize {
        NSSize(width: panelWidth(expanded: expanded), height: panelHeight(forText: text, expanded: expanded))
    }

    public static func panelSize(
        forText text: String,
        expanded: Bool,
        showsFlower: Bool,
        showsStep: Bool,
        showsReply: Bool,
        stepText: String = "",
        replyText: String = "",
        maxReplyHeight: CGFloat? = nil
    ) -> NSSize {
        NSSize(
            width: panelWidth(expanded: expanded),
            height: panelHeight(
                forText: text,
                expanded: expanded,
                showsFlower: showsFlower,
                showsStep: showsStep,
                showsReply: showsReply,
                stepText: stepText,
                replyText: replyText,
                maxReplyHeight: maxReplyHeight
            )
        )
    }

    public static func clampedPanelHeight(_ height: CGFloat) -> CGFloat {
        min(maxHeight, max(baseHeight, height))
    }

    /// 保持顶部边缘不动，仅纵向调整高度；宽度始终固定为 292，绝不横向增长。
    public static func panelFrame(preservingTopFrom frame: NSRect, newHeight: CGFloat) -> NSRect {
        let height = clampedPanelHeight(newHeight)
        return NSRect(x: frame.origin.x, y: frame.maxY - height, width: width, height: height)
    }
}

/// 官方状态文案映射（纯逻辑，供 UI 与离线自测共用）。
/// 状态文案：Listening / Working / Connecting… / 任务标题 / 提交态 Skydive RE；不硬编码未确认的 Talk or type / Thinking。
public enum ComposerStatusPresentation {
    public static let idlePlaceholder = "对 Skydive RE 说话"
    public static let runningPrimary = "Skydive RE"
    public static let listening = "正在聆听"
    public static let working = "正在处理"
    public static let connecting = "正在连接…"
    public static let waitingModel = "等待模型响应…"
    public static let thinking = "正在思考…"
    public static let generating = "正在生成…"
    public static let executing = "执行中"
    public static let retrying = "等待重试…"

    /// 内部 raw status 键 → 中文展示文案（不改变内部状态键）。
    public static func displayStatus(_ rawStatus: String) -> String {
        switch rawStatus {
        case "", "Ready": return "就绪"
        case "Connecting": return connecting
        case "Execution", "Executing": return executing
        case "Generating": return "生成中"
        case "Thinking": return thinking
        case "Waiting": return "等待模型响应"
        case "Retrying": return retrying
        case "Dropped": return "已忽略"
        case "Starting voice": return "正在启动语音"
        case "Speak to Skydive RE": return listening
        case "Skydive RE": return runningPrimary
        case "Recording": return "录制中"
        case "Paused": return "已暂停"
        case "Voice unavailable": return "语音不可用"
        case "Mic changed": return "麦克风已切换"
        case "Stopping…": return "正在停止…"
        case "Connection error": return "连接错误"
        default: return rawStatus
        }
    }

    /// 暂停态下忽略异步到达的任务进度状态，避免覆盖「已暂停」造成“卡住”假象。
    /// 暂停/停止/语音等非进度状态仍允许更新。
    public static func shouldApplyStatus(_ rawStatus: String, running: Bool, paused: Bool) -> Bool {
        guard running, paused else { return true }
        switch rawStatus {
        case "Ready", "Connecting", "Execution", "Executing", "Generating", "Thinking", "Waiting", "Retrying", runningPrimary:
            return false
        default:
            return true
        }
    }

    /// 主胶囊/状态胶囊文案。
    public static func primaryText(
        rawStatus: String,
        running: Bool,
        voiceBusy: Bool,
        voiceIsListening: Bool
    ) -> String {
        if voiceIsListening { return listening }
        if voiceBusy { return connecting }
        if running {
            switch rawStatus {
            case "", "Ready":
                return working
            case "Connecting", "Starting voice":
                return connecting
            case "Waiting":
                return waitingModel
            case "Thinking":
                return thinking
            case "Generating":
                return generating
            case "Execution", "Executing":
                return executing
            case "Retrying":
                return retrying
            case "Speak to Skydive RE":
                return listening
            default:
                return displayStatus(rawStatus)
            }
        }
        switch rawStatus {
        case "Speak to Skydive RE":
            return listening
        case "Starting voice", "Connecting":
            return connecting
        case "Thinking":
            return thinking
        case "Retrying":
            return retrying
        default:
            return displayStatus(rawStatus)
        }
    }

    /// 是否展示「花朵 + 状态胶囊」组合；纯输入空闲态不显示花朵与停止按钮。
    public static func showsStatusStack(
        rawStatus: String,
        running: Bool,
        voiceBusy: Bool,
        voiceIsListening: Bool
    ) -> Bool {
        if running || voiceBusy || voiceIsListening { return true }
        return !["", "Ready", "Dropped"].contains(rawStatus)
    }

    /// 胶囊内占位文案：输入态为产品占位；运行/监听态显示官方状态文案。
    public static func placeholder(
        rawStatus: String,
        running: Bool,
        voiceBusy: Bool,
        voiceIsListening: Bool
    ) -> String {
        if showsStatusStack(rawStatus: rawStatus, running: running, voiceBusy: voiceBusy, voiceIsListening: voiceIsListening) {
            return primaryText(rawStatus: rawStatus, running: running, voiceBusy: voiceBusy, voiceIsListening: voiceIsListening)
        }
        return idlePlaceholder
    }
}

/// 模型请求生命周期事件 → UI 状态文案（纯逻辑，供 OverlayUI 与离线自测共用）。
/// 阶段区分：Connecting（实际建立/发送请求）→ Waiting（已连接，等模型首字）→ Thinking（收到 reasoning）→ Generating（收到 content）；
/// 重试/切换兜底模型保留真实原因，避免长时间停在「正在连接…」。
public enum ModelRequestStatusPresentation {
    public static func rawStatus(for event: ModelRequestEvent) -> String? {
        switch event {
        case .attemptStarted:
            return "Connecting"
        case .streamConnected:
            return "Waiting"
        case .reasoningProgress:
            return "Thinking"
        case .contentStarted:
            return "Generating"
        case .retrying:
            return "Retrying"
        case .fallbackStarted:
            return "Waiting"
        }
    }

    public static func hint(for event: ModelRequestEvent, model: String, step: Int) -> String? {
        switch event {
        case .attemptStarted(let attempt, let maxAttempts):
            if attempt > 1 {
                return "\(model) · 第\(step)轮 · 正在连接模型（第 \(attempt)/\(maxAttempts) 次请求）"
            }
            return "\(model) · 第\(step)轮 · 正在连接模型…"
        case .streamConnected(let attempt, let maxAttempts):
            if attempt > 1 {
                return "\(model) · 第\(step)轮 · 已连接，等待模型响应（第 \(attempt)/\(maxAttempts) 次请求）"
            }
            return "\(model) · 第\(step)轮 · 已连接，等待模型响应…"
        case .reasoningProgress(let characters, let elapsedMs):
            let seconds = String(format: "%.1f", Double(elapsedMs) / 1000.0)
            return "\(model) · 第\(step)轮 · 模型思考中，已思考 \(characters) 字（\(seconds)s）"
        case .contentStarted:
            return "\(model) · 第\(step)轮 · 开始生成输出…"
        case .retrying(let attempt, let maxAttempts, let reason, let delayMs):
            let delayText = String(format: "%.1f", Double(delayMs) / 1000.0)
            return "\(model) · 第\(step)轮 · \(delayText)s 后重试（第 \(attempt + 1)/\(maxAttempts) 次）：\(reason)"
        case .fallbackStarted(let fromModel, let toModel):
            return "\(toModel) · 第\(step)轮 · \(fromModel) 未返回正文，已切换兜底模型…"
        }
    }
}

/// 回复气泡文本规则。
/// 回答来源严格限定为显式 `done <回答>`（含旧 JSON done.message）；未标记自然语言不会进入这里。
/// 公开资料的历史层线索把 `assistantText` 与 `command`/`commandResult` 分层，
/// 但未恢复官方完整提示词、气泡取文本函数或官方显式回答命令名；这里的 `done` 是 clean-room 显式通道。
/// 说明：可访问的官方逆向字符串/静态分析报告未恢复出官方系统提示词原文或明确的回复字数上限；
/// 回复气泡已支持多行自动换行与动态高度（单行最小 40pt，默认面板宽 292pt 时文本区约 252pt），
/// 18 个汉字 / 32 个 ASCII 字符仅作为保持回答简洁的建议长度，不再代表单行显示硬上限。
/// 上述数值是基于现有 UI 几何的实现建议，不是官方提示词原文或官方限制。
public enum FinalReplyText {
    public static let recommendedMaxCJKCharacters = 18
    public static let recommendedMaxASCIICharacters = 32

    /// 将模型回答规范成适合回复气泡的纯文本：去首尾空白、合并换行、折叠行内多余空白；界面会按气泡宽度自动换行。
    public static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lines = trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: " ")
    }
}

/// 任务结束后的状态胶囊与回复气泡展示规则（纯逻辑，供 UI 与离线自测共用）。
public enum TaskEndPresentation {
    /// 顶部状态胶囊文案。endReason 用于区分“用户停止/取消”与真正的安全停止，避免用户主动停止被误显示为安全原因。
    public static func statusLabel(for taskStatus: String, endReason: String? = nil) -> String {
        switch taskStatus {
        case TaskCheckpoint.statusCompleted: return "Ready"
        case TaskCheckpoint.statusStopped:
            let reason = endReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if reason == "用户停止" || reason == "已取消" || reason == "停止" {
                return "已停止"
            }
            return "因安全原因已停止"
        case TaskCheckpoint.statusPaused: return "已暂停 · 已保存断点"
        case TaskCheckpoint.statusMaxSteps: return "达到最大轮数 · 已保存断点"
        case TaskCheckpoint.statusBlocked: return "被安全复核阻断"
        default: return "对话已结束"
        }
    }

    /// 只有安全阻断/失败才用红色错误气泡；暂停、停止、达到上限不是错误。
    public static func isErrorReply(for taskStatus: String) -> Bool {
        taskStatus == TaskCheckpoint.statusBlocked || taskStatus == TaskCheckpoint.statusFailed
    }

    /// 回复气泡文案：有模型回复就显示回复；暂停状态已由顶部胶囊展示，不再重复弹出同文案气泡。
    public static func replyText(finalMessage: String, taskStatus: String, statusLabel: String) -> String {
        let answer = FinalReplyText.normalize(finalMessage)
        if !answer.isEmpty {
            return answer
        }
        if taskStatus == TaskCheckpoint.statusCompleted { return "任务完成" }
        if taskStatus == TaskCheckpoint.statusPaused { return "" }
        return statusLabel
    }
}

/// 模型服务连续空正文（主模型与兜底模型都未返回有效内容）时的优雅暂停展示。
public enum TaskFailurePresentation {
    public static let emptyContentPauseMessage = "模型服务多次未返回有效正文，已暂停任务并保存断点；请稍后点击继续，或检查设置中的模型与兜底配置。"
    public static let missingDonePauseMessage = "模型只返回了文字，没有按协议输出 done <回答>；为遵守“只有显式 done 才进入回复气泡”的约定，这段文字未作为结果展示。请重试，或让模型用 done <简短回答> 汇报结果或说明下一步。"

    /// 返回非 nil 表示应暂停任务并展示该提示，而不是把底层技术错误直接当普通失败弹给用户。
    public static func gracefulPauseMessage(for error: Error) -> String? {
        guard let modelError = error as? ModelError, case .emptyContent = modelError else { return nil }
        return emptyContentPauseMessage
    }

    /// 模型只输出未标记纯文本、没有显式 done/动作时，不把原文塞进气泡；返回暂停提示，避免任务停在“响应中”或只给技术报错。
    public static func proseWithoutDonePauseMessage(for parseError: String) -> String? {
        if parseError.contains("未标记文字") || parseError.contains("可执行命令或显式 done") {
            return missingDonePauseMessage
        }
        return nil
    }
}

public enum ComposerSendIntent: Equatable, Sendable {
    case send
    case steer
    case blockedEmpty
    case blockedRunning
}

public enum ComposerEscapeIntent: Equatable, Sendable {
    case clearDraft
    case hideComposer
}

/// Composer 输入/发送/草稿规则（纯逻辑，供 UI 与离线自测共用）。
public enum ComposerInputRules {
    public static let returnKeyCode: UInt32 = 36
    public static let keypadEnterKeyCode: UInt32 = 76

    public static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func sendIntent(
        text: String,
        isRunning: Bool,
        typeToSkydiveWhileRunning: Bool
    ) -> ComposerSendIntent {
        guard !trimmed(text).isEmpty else { return .blockedEmpty }
        if isRunning {
            return typeToSkydiveWhileRunning ? .steer : .blockedRunning
        }
        return .send
    }

    /// Enter 发送、Shift+Enter 换行；输入法组合态（marked text）不发送；空文本不发送。
    public static func shouldSendOnReturn(
        keyCode: UInt32,
        hasMarkedText: Bool,
        shiftPressed: Bool,
        commandPressed: Bool = false,
        optionPressed: Bool = false,
        controlPressed: Bool = false
    ) -> Bool {
        guard keyCode == returnKeyCode || keyCode == keypadEnterKeyCode else { return false }
        if hasMarkedText { return false }
        if shiftPressed || commandPressed || optionPressed || controlPressed { return false }
        return true
    }

    /// Esc：有文本时清空草稿（不删除已发送历史）；空文本时收起 Composer。
    public static func escapeIntent(text: String, isRunning: Bool = false) -> ComposerEscapeIntent {
        trimmed(text).isEmpty ? .hideComposer : .clearDraft
    }

    /// 运行中的输入是 steering 缓冲，不写入任务草稿，避免与未发送草稿混淆。
    public static func shouldPersistDraft(isRunning: Bool, isSteering: Bool = false) -> Bool {
        !isRunning && !isSteering
    }

    /// 发送新任务后清空草稿；运行中 steering 发送只清输入缓冲，不动草稿。
    public static func shouldClearDraftOnSend(isSteering: Bool) -> Bool {
        !isSteering
    }
}

public enum ComposerDropOutcome: Equatable, Sendable {
    case insertText(String)
    case insertPath(String)
    case reject(String)
}

/// Composer 拖放轻量校验：文本直接插入；文本文件在大小上限内读取；超大/二进制文件只插入安全路径；
/// 拒绝空文本、过长文本、目录、符号链接、非普通文件与包含 `..` 的路径跳转。
public enum ComposerDropValidator {
    public static let maxFileBytes = 64 * 1024
    public static let maxTextChars = 20_000

    public static func process(text: String?, fileURLs: [URL]) -> [ComposerDropOutcome] {
        var outcomes: [ComposerDropOutcome] = []
        if let text, !text.isEmpty {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let duplicatesDroppedFilePath = !fileURLs.isEmpty && fileURLs.contains { url in
                text == url.path || trimmed == url.path
            }
            if !duplicatesDroppedFilePath {
                outcomes.append(validateText(text))
            }
        }
        for url in fileURLs {
            outcomes.append(validateFileURL(url))
        }
        return outcomes
    }

    public static func validateText(_ text: String) -> ComposerDropOutcome {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .reject("拖入的文本为空")
        }
        if text.count > maxTextChars {
            return .reject("拖入的文本超过 \(maxTextChars) 字上限，未插入")
        }
        return .insertText(text)
    }

    public static func validateFileURL(_ url: URL) -> ComposerDropOutcome {
        guard url.isFileURL else {
            return .reject("仅支持拖入文本或本地文本文件")
        }
        let rawPath = url.path
        if rawPath.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
            return .reject("文件路径包含非法跳转（..），已拒绝")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: rawPath)
        if let type = attrs?[.type] as? FileAttributeType, type == .typeSymbolicLink {
            return .reject("不支持符号链接文件，已拒绝")
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        if resolved.path.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
            return .reject("文件路径包含非法跳转（..），已拒绝")
        }
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]),
              values.isDirectory != true,
              values.isRegularFile == true else {
            return .reject("仅支持拖入普通文本文件")
        }
        if let size = values.fileSize, size > maxFileBytes {
            return .insertPath(resolved.path)
        }
        guard let handle = try? FileHandle(forReadingFrom: resolved) else {
            return .reject("无法读取文件：\(resolved.lastPathComponent)")
        }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxFileBytes + 1)) ?? Data()
        if data.count > maxFileBytes {
            return .insertPath(resolved.path)
        }
        if data.contains(0) {
            return .insertPath(resolved.path)
        }
        guard let content = String(data: data, encoding: .utf8) else {
            return .insertPath(resolved.path)
        }
        if content.count > maxTextChars {
            return .insertPath(resolved.path)
        }
        return .insertText(content)
    }
}
