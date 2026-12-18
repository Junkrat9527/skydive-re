import Foundation
import AVFoundation

/// 语音回复（TTS）策略：
/// - off：不播报；
/// - voiceOnly（默认）：只播报语音发起的任务/语音轮次的关键回复；
/// - always：所有任务的关键回复都播报（仍不念普通中间动作）。
public enum SpeechOutputPolicy: String, Codable, CaseIterable, Sendable {
    case off
    case voiceOnly = "voice_only"
    case always

    public var displayName: String {
        switch self {
        case .off: return "关闭"
        case .voiceOnly: return "仅语音任务"
        case .always: return "总是（关键回复）"
        }
    }

    public var chineseDescription: String {
        switch self {
        case .off: return "关闭"
        case .voiceOnly: return "仅语音发起/语音轮次"
        case .always: return "所有任务关键回复"
        }
    }
}

/// 任务输入来源：决定 voice_only 策略是否播报。
public enum SpeechTaskOrigin: String, Codable, Equatable, Sendable {
    case voice
    case text
}

/// 可播报的关键事件（普通中间动作不播报）。
public enum SpeechEventKind: String, Codable, Equatable, Sendable {
    case finalAnswer = "final_answer"
    case clarification
    case blocked
    case safetyReview = "safety_review"
    case error

    public var isSpeakable: Bool {
        switch self {
        case .finalAnswer, .clarification, .blocked, .safetyReview, .error:
            return true
        }
    }
}

public enum SpeechSkipReason: String, Codable, Equatable, Sendable {
    case policyOff = "policy_off"
    case textOnlyTask = "text_only_task"
    case listening
    case approvalActive = "approval_active"
    case nonSpeakableEvent = "non_speakable_event"
    case emptyText = "empty_text"
    case duplicate
    case unavailable

    public var displayText: String {
        switch self {
        case .policyOff: return "策略关闭"
        case .textOnlyTask: return "非语音任务"
        case .listening: return "正在监听（防回声）"
        case .approvalActive: return "Guardian 审批中"
        case .nonSpeakableEvent: return "非关键事件"
        case .emptyText: return "清洗后为空"
        case .duplicate: return "重复文本"
        case .unavailable: return "无可用语音或系统失败"
        }
    }
}

public enum SpeechOutputDecision: Equatable, Sendable {
    case speak
    case skip(SpeechSkipReason)
}

/// 纯策略判断：监听期间/审批期间绝不播报（防回声/自听与干扰审批）。
public enum SpeechOutputPolicyEvaluator {
    public static func decide(
        policy: SpeechOutputPolicy,
        origin: SpeechTaskOrigin,
        event: SpeechEventKind,
        isListening: Bool = false,
        approvalActive: Bool = false
    ) -> SpeechOutputDecision {
        guard event.isSpeakable else { return .skip(.nonSpeakableEvent) }
        if policy == .off { return .skip(.policyOff) }
        if isListening { return .skip(.listening) }
        if approvalActive { return .skip(.approvalActive) }
        switch policy {
        case .off:
            return .skip(.policyOff)
        case .voiceOnly:
            return origin == .voice ? .speak : .skip(.textOnlyTask)
        case .always:
            return .speak
        }
    }
}

/// 任务结束时的关键事件分类（完成/澄清/阻断/失败；停止/暂停/达上限不播报）。
public enum SpeechEventClassifier {
    public static func isClarification(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("？") { return true }
        let lower = trimmed.lowercased()
        let markers = [
            "请确认", "请选择", "需要我", "是否", "你希望", "要不要", "哪一个", "哪一项",
            "confirm", "which one", "should i", "do you want", "would you like"
        ]
        return markers.contains(where: { lower.contains($0) })
    }

    public static func classify(taskStatus: String, finalMessage: String) -> SpeechEventKind? {
        let trimmed = finalMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        switch taskStatus {
        case TaskCheckpoint.statusCompleted:
            guard !trimmed.isEmpty else { return nil }
            return isClarification(trimmed) ? .clarification : .finalAnswer
        case TaskCheckpoint.statusBlocked:
            guard !trimmed.isEmpty else { return .blocked }
            let lower = trimmed.lowercased()
            if lower.contains("安全复核") || lower.contains("guardian") || lower.contains("safety review") {
                return .safetyReview
            }
            return .blocked
        case TaskCheckpoint.statusFailed:
            guard !trimmed.isEmpty else { return nil }
            return .error
        default:
            return nil
        }
    }
}

/// 朗读文本清洗：去代码块/JSON/动作指令/坐标/Markdown/URL，并做长度截断；避免把动作或长日志念出来。
public enum SpeechTextSanitizer {
    public static let defaultMaxChars = 400
    public static let maxCharsRange: ClosedRange<Int> = 40...1000

    public static func sanitize(_ raw: String, maxChars: Int = defaultMaxChars) -> String {
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        // 代码块整体丢弃（含未闭合围栏）。
        text = removeRegex(text, pattern: "```[\\s\\S]*?```")
        text = removeRegex(text, pattern: "```[\\s\\S]*$")
        // 行内动作 JSON 片段。
        text = removeRegex(text, pattern: "\\[\\s*\\{[^{}]*\"action\"\\s*:[^{}]*\\}\\s*\\]")
        text = removeRegex(text, pattern: "\\{[^{}]*\"action\"\\s*:[^{}]*\\}")
        text = removeRegex(text, pattern: "\\{[^{}]*\"actions\"\\s*:[^{}]*\\}")

        var keptLines: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmedLine = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedLine.isEmpty { continue }
            if looksLikeJSONLine(trimmedLine) { continue }
            var line = trimmedLine
            // Markdown 图片/链接、标题、列表、引用、强调、行内代码、表格与 HTML。
            line = replaceRegex(line, pattern: "!\\[[^\\]]*\\]\\([^\\)]*\\)", with: "")
            line = replaceRegex(line, pattern: "\\[([^\\]]+)\\]\\([^\\)]*\\)", with: "$1")
            line = replaceRegex(line, pattern: "^\\s{0,3}#{1,6}\\s*", with: "")
            line = replaceRegex(line, pattern: "^\\s*[-*+]\\s+", with: "")
            line = replaceRegex(line, pattern: "^\\s*\\d+[.)]\\s+", with: "")
            line = replaceRegex(line, pattern: "^\\s*>+\\s*", with: "")
            line = replaceRegex(line, pattern: "[*_~`]+", with: "")
            line = line.replacingOccurrences(of: "|", with: " ")
            line = removeRegex(line, pattern: "<[^>]+>")
            // 坐标格式：(x: 1, y: 2) / x=1,y=2 / (100, 200) / x=100 / y=200。
            line = removeRegex(line, pattern: "\\(\\s*x\\s*[:=]\\s*-?\\d+(?:\\.\\d+)?\\s*[,，]\\s*y\\s*[:=]\\s*-?\\d+(?:\\.\\d+)?\\s*\\)")
            line = removeRegex(line, pattern: "\\(\\s*-?\\d+(?:\\.\\d+)?\\s*[,，]\\s*-?\\d+(?:\\.\\d+)?\\s*\\)")
            line = removeRegex(line, pattern: "\\b[xy]\\s*[:=]\\s*-?\\d+(?:\\.\\d+)?\\b")
            // 裸 URL 不朗读，替换为短词。
            line = replaceRegex(line, pattern: "https?://\\S+", with: "链接")
            line = line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { keptLines.append(line) }
        }
        var result = keptLines.joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 若清理后仍残留动作数组/对象标记，直接丢弃，避免读出指令。
        if result.contains("\"action\"") && result.contains("{") { result = "" }
        let limit = max(1, maxChars)
        let chars = Array(result)
        guard chars.count > limit else { return result }
        if limit == 1 { return String(chars.prefix(1)) }
        let prefix = String(chars.prefix(limit - 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix + "…"
    }

    private static func looksLikeJSONLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.contains("\"action\"") && (lower.contains("{") || lower.contains("[")) { return true }
        if lower.contains("\"actions\"") && lower.contains("{") { return true }
        let startsJSON = line.hasPrefix("{") || line.hasPrefix("[")
        let endsJSON = line.hasSuffix("}") || line.hasSuffix("]")
        if startsJSON && endsJSON && line.contains("\"") { return true }
        return false
    }

    private static func removeRegex(_ text: String, pattern: String) -> String {
        replaceRegex(text, pattern: pattern, with: "")
    }

    private static func replaceRegex(_ text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}

/// 系统语音描述（离线自测/设置列表/CLI inspect 共用；不播放音频）。
public struct SpeechVoiceDescriptor: Equatable, Sendable {
    public let identifier: String
    public let name: String
    public let language: String
    public let quality: Int

    public init(identifier: String, name: String, language: String, quality: Int = 1) {
        self.identifier = identifier
        self.name = name
        self.language = language
        self.quality = quality
    }

    public var isChinese: Bool {
        language.lowercased().hasPrefix("zh")
    }
}

public enum SpeechVoiceCatalog {
    /// 读取系统可用语音（只读元数据，不合成/不播放/不改音量）。
    public static func systemVoices() -> [SpeechVoiceDescriptor] {
        let raw = AVSpeechSynthesisVoice.speechVoices()
        let mapped = raw.map {
            SpeechVoiceDescriptor(
                identifier: $0.identifier,
                name: $0.name,
                language: $0.language,
                quality: Int($0.quality.rawValue)
            )
        }
        return sorted(mapped)
    }

    public static func chineseVoices(from voices: [SpeechVoiceDescriptor] = systemVoices()) -> [SpeechVoiceDescriptor] {
        sorted(voices.filter { $0.isChinese })
    }

    public static func sorted(_ voices: [SpeechVoiceDescriptor]) -> [SpeechVoiceDescriptor] {
        voices.sorted { lhs, rhs in
            if lhs.isChinese != rhs.isChinese { return lhs.isChinese }
            let lhsCN = prefersMandarin(lhs.language)
            let rhsCN = prefersMandarin(rhs.language)
            if lhsCN != rhsCN { return lhsCN }
            if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
            if lhs.language != rhs.language { return lhs.language < rhs.language }
            return lhs.name < rhs.name
        }
    }

    /// 配置为空 → 系统默认（优先中文 zh-CN/简体），无中文时返回 nil 让系统按默认语言处理；
    /// 配置为 identifier/名称/名称片段 → 匹配失败时仍回退中文默认，避免系统报错。
    public static func resolveVoiceIdentifier(configured: String?, voices: [SpeechVoiceDescriptor]) -> String? {
        let desired = (configured ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !desired.isEmpty {
            if let byID = voices.first(where: { $0.identifier.caseInsensitiveCompare(desired) == .orderedSame }) {
                return byID.identifier
            }
            if let byName = voices.first(where: { $0.name.caseInsensitiveCompare(desired) == .orderedSame }) {
                return byName.identifier
            }
            if let contains = voices.first(where: { $0.name.lowercased().contains(desired.lowercased()) }) {
                return contains.identifier
            }
        }
        return preferredChineseIdentifier(from: voices)
    }

    public static func preferredChineseIdentifier(from voices: [SpeechVoiceDescriptor]) -> String? {
        let chinese = voices.filter { $0.isChinese }
        guard !chinese.isEmpty else { return nil }
        let ranked = chinese.sorted { lhs, rhs in
            let lhsCN = prefersMandarin(lhs.language)
            let rhsCN = prefersMandarin(rhs.language)
            if lhsCN != rhsCN { return lhsCN }
            if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
            if lhs.language != rhs.language { return lhs.language < rhs.language }
            return lhs.name < rhs.name
        }
        return ranked.first?.identifier
    }

    private static func prefersMandarin(_ language: String) -> Bool {
        let lower = language.lowercased().replacingOccurrences(of: "_", with: "-")
        return lower == "zh-cn" || lower.hasPrefix("zh-hans") || lower.hasPrefix("zh-cn")
    }
}

/// 送给合成后端的单条朗读请求。
public struct SpeechUtteranceRequest: Equatable, Sendable {
    public let text: String
    public let voiceIdentifier: String?
    public let rate: Float
    public let volume: Float

    public init(text: String, voiceIdentifier: String?, rate: Float, volume: Float) {
        self.text = text
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
        self.volume = volume
    }
}

public enum SpeechSynthesisBackendResult: Equatable, Sendable {
    case finished
    case cancelled
    case failed(String)
}

/// 可注入的语音合成后端：真实实现使用公开 AVSpeechSynthesizer；离线自测注入 fake，不发声。
public protocol SpeechSynthesizing: AnyObject {
    var isAvailable: Bool { get }
    func speak(_ request: SpeechUtteranceRequest, completion: @escaping (SpeechSynthesisBackendResult) -> Void) -> Bool
    func stop()
}

/// 真实后端：构造时不创建 AVSpeechSynthesizer，仅在第一次 speak 时按需创建；
/// 所有合成操作切到主线程，失败静默回调，不崩溃、不阻塞任务循环。
public final class AVSpeechSynthesizerBackend: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private var synthesizer: AVSpeechSynthesizer?
    private struct PendingSpeech {
        let generation: Int
        let completion: (SpeechSynthesisBackendResult) -> Void
    }
    private var pending: [ObjectIdentifier: PendingSpeech] = [:]
    private var generation = 0
    private let lock = NSLock()

    public override init() {
        super.init()
    }

    public var isAvailable: Bool {
        !AVSpeechSynthesisVoice.speechVoices().isEmpty
    }

    public func speak(_ request: SpeechUtteranceRequest, completion: @escaping (SpeechSynthesisBackendResult) -> Void) -> Bool {
        let voices = SpeechVoiceCatalog.systemVoices()
        guard !voices.isEmpty else { return false }
        let resolved = SpeechVoiceCatalog.resolveVoiceIdentifier(configured: request.voiceIdentifier, voices: voices)
        let voice = resolved.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
            ?? AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first ?? "en-US")
        let utterance = AVSpeechUtterance(string: request.text)
        utterance.voice = voice
        utterance.rate = max(0, min(1, request.rate))
        utterance.volume = max(0, min(1, request.volume))
        lock.lock()
        generation += 1
        let token = generation
        pending[ObjectIdentifier(utterance)] = PendingSpeech(generation: token, completion: completion)
        lock.unlock()
        let start = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillWanted = token == self.generation && self.pending[ObjectIdentifier(utterance)] != nil
            self.lock.unlock()
            guard stillWanted else { return }
            if self.synthesizer == nil {
                let synth = AVSpeechSynthesizer()
                synth.delegate = self
                self.synthesizer = synth
            }
            self.synthesizer?.speak(utterance)
        }
        if Thread.isMainThread {
            start()
        } else {
            DispatchQueue.main.async(execute: start)
        }
        return true
    }

    public func stop() {
        lock.lock()
        // 递增代数并丢弃待回调：已排队但尚未真正开始的 start 闭包会自检失败，不会在 stop 后误播。
        generation += 1
        pending.removeAll()
        lock.unlock()
        let action: () -> Void = { [weak self] in
            _ = self?.synthesizer?.stopSpeaking(at: .immediate)
        }
        if Thread.isMainThread {
            action()
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish(utterance, result: .finished)
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(utterance, result: .cancelled)
    }

    private func finish(_ utterance: AVSpeechUtterance, result: SpeechSynthesisBackendResult) {
        lock.lock()
        let entry = pending.removeValue(forKey: ObjectIdentifier(utterance))
        lock.unlock()
        entry?.completion(result)
    }
}

public enum SpeechPriority: Int, Comparable, Sendable {
    case normal = 0
    case high = 1

    public static func < (lhs: SpeechPriority, rhs: SpeechPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum SpeechEnqueueResult: Equatable, Sendable {
    case queued
    case skipped(SpeechSkipReason)

    public var isQueued: Bool {
        if case .queued = self { return true }
        return false
    }
}

public struct SpeechOutputConfiguration: Equatable, Sendable {
    public var policy: SpeechOutputPolicy
    public var rate: Float
    public var volume: Float
    public var voiceIdentifier: String?
    public var maxChars: Int

    public static let rateRange: ClosedRange<Float> = 0.1...1.0
    public static let volumeRange: ClosedRange<Float> = 0.0...1.0

    public init(
        policy: SpeechOutputPolicy = .voiceOnly,
        rate: Float = 0.5,
        volume: Float = 1.0,
        voiceIdentifier: String? = nil,
        maxChars: Int = SpeechTextSanitizer.defaultMaxChars
    ) {
        self.policy = policy
        self.rate = rate
        self.volume = volume
        self.voiceIdentifier = voiceIdentifier
        self.maxChars = maxChars
        normalize()
    }

    public mutating func normalize() {
        if !rate.isFinite || rate <= 0 { rate = 0.5 }
        rate = max(SpeechOutputConfiguration.rateRange.lowerBound, min(SpeechOutputConfiguration.rateRange.upperBound, rate))
        if !volume.isFinite { volume = 1.0 }
        volume = max(SpeechOutputConfiguration.volumeRange.lowerBound, min(SpeechOutputConfiguration.volumeRange.upperBound, volume))
        let trimmed = (voiceIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        voiceIdentifier = trimmed.isEmpty ? nil : trimmed
        maxChars = max(SpeechTextSanitizer.maxCharsRange.lowerBound, min(SpeechTextSanitizer.maxCharsRange.upperBound, maxChars))
    }

    public func normalized() -> SpeechOutputConfiguration {
        var copy = self
        copy.normalize()
        return copy
    }
}

public enum SpeechOutputState: Equatable, Sendable {
    case idle
    case speaking(String)
    case stopped(String)
    case unavailable(String)

    public var isSpeaking: Bool {
        if case .speaking = self { return true }
        return false
    }

    public var isStopped: Bool {
        if case .stopped = self { return true }
        return false
    }

    public var statusLabel: String {
        switch self {
        case .idle: return "待命"
        case .speaking: return "播报中"
        case .stopped(let reason): return "已停止（\(Self.reasonLabel(reason))）"
        case .unavailable(let reason): return "播报不可用（\(Self.reasonLabel(reason))）"
        }
    }

    private static func reasonLabel(_ reason: String) -> String {
        switch reason {
        case "policy_off": return "策略关闭"
        case "guardian_approval": return "Guardian 审批中"
        case "barge_in": return "被打断"
        case "stop": return "已停止"
        case "app_terminate": return "应用退出"
        case "new_task": return "开始新任务"
        case "task_stop": return "任务停止"
        case "no_voice": return "无可用语音"
        case "backend_start_failed": return "语音引擎启动失败"
        case "backend_failed": return "语音引擎失败"
        case "backend_cancelled": return "语音引擎已取消"
        default: return reason
        }
    }
}

public struct SpeechOutputLogEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case speak
        case finish
        case stop
        case skip
        case failure
        case cancel
    }

    public let kind: Kind
    public let reason: String
    public let textPreview: String
    public let at: Date

    public init(kind: Kind, reason: String, textPreview: String = "", at: Date = Date()) {
        self.kind = kind
        self.reason = reason
        self.textPreview = textPreview
        self.at = at
    }

    public var auditLine: String {
        let suffix = textPreview.isEmpty ? "" : ": \(textPreview)"
        return "\(kind.rawValue) reason=\(reason)\(suffix)"
    }
}

/// 语音回复控制器（独立于任务循环/UI）：
/// - 文本清洗、长度截断、重复句抑制、队列/优先级、stop/取消、监听防回声、Guardian 审批/退出停播；
/// - 真实后端按需创建 AVSpeechSynthesizer，失败静默并记录；回调线程安全。
public final class SpeechOutputController: @unchecked Sendable {
    public var onStateChange: ((SpeechOutputState) -> Void)?
    public var onLog: ((SpeechOutputLogEvent) -> Void)?
    public var onSpoken: ((String) -> Void)?

    private struct QueuedItem {
        let id: Int
        let text: String
        let priority: SpeechPriority
    }

    private let backend: SpeechSynthesizing
    private let lock = NSRecursiveLock()
    private var config: SpeechOutputConfiguration
    private var queue: [QueuedItem] = []
    private var current: QueuedItem?
    private var nextID = 0
    private var generation = 0
    private var listening = false
    private var approvalActive = false
    private var lastSpokenText: String?
    private var state: SpeechOutputState = .idle
    private let maxPending = 16
    private let now: () -> Date

    public init(
        backend: SpeechSynthesizing = AVSpeechSynthesizerBackend(),
        config: SpeechOutputConfiguration = SpeechOutputConfiguration(),
        now: @escaping () -> Date = Date.init
    ) {
        self.backend = backend
        self.config = config.normalized()
        self.now = now
    }

    deinit {
        backend.stop()
    }

    public var currentConfiguration: SpeechOutputConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    public var isSpeaking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return current != nil
    }

    public var currentText: String? {
        lock.lock()
        defer { lock.unlock() }
        return current?.text
    }

    public var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return queue.count
    }

    public var currentState: SpeechOutputState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    public var lastSpoken: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastSpokenText
    }

    public var isListeningSuppressed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listening
    }

    public var isApprovalActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return approvalActive
    }

    public func updateConfiguration(_ newConfig: SpeechOutputConfiguration) {
        lock.lock()
        let normalized = newConfig.normalized()
        config = normalized
        if normalized.policy == .off {
            stopLocked(reason: "policy_off")
        }
        lock.unlock()
    }

    /// 语音监听开始/结束：开始监听时立即 stop（barge-in），监听期间所有播报请求被跳过。
    public func setListening(_ active: Bool) {
        lock.lock()
        listening = active
        if active {
            stopLocked(reason: "barge_in")
        }
        lock.unlock()
    }

    /// Guardian 审批弹窗期间停止播报并阻止新播报。
    public func setApprovalActive(_ active: Bool) {
        lock.lock()
        approvalActive = active
        if active {
            stopLocked(reason: "guardian_approval")
        }
        lock.unlock()
    }

    public func clearDedup() {
        lock.lock()
        lastSpokenText = nil
        lock.unlock()
    }

    /// 策略 + 清洗 + 队列一步到位；任务循环/UI 应优先调用此方法。
    @discardableResult
    public func requestSpeech(
        text: String,
        origin: SpeechTaskOrigin,
        event: SpeechEventKind,
        priority: SpeechPriority = .normal
    ) -> SpeechEnqueueResult {
        lock.lock()
        defer { lock.unlock() }
        let decision = SpeechOutputPolicyEvaluator.decide(
            policy: config.policy,
            origin: origin,
            event: event,
            isListening: listening,
            approvalActive: approvalActive
        )
        if case .skip(let reason) = decision {
            logLocked(.skip, reason: reason.rawValue, text: preview(text))
            return .skipped(reason)
        }
        return speakLocked(text: text, priority: priority)
    }

    /// 直接播报（调用方已完成策略判断）；仍会做清洗/去重/监听抑制/可用性检查。
    @discardableResult
    public func speak(_ text: String, priority: SpeechPriority = .normal) -> SpeechEnqueueResult {
        lock.lock()
        defer { lock.unlock() }
        return speakLocked(text: text, priority: priority)
    }

    public func stop(reason: String = "stop") {
        lock.lock()
        defer { lock.unlock() }
        stopLocked(reason: reason)
    }

    // MARK: - 内部状态机（均在 lock 内）

    private func speakLocked(text: String, priority: SpeechPriority) -> SpeechEnqueueResult {
        let sanitized = SpeechTextSanitizer.sanitize(text, maxChars: config.maxChars)
        guard !sanitized.isEmpty else {
            logLocked(.skip, reason: SpeechSkipReason.emptyText.rawValue, text: "")
            return .skipped(.emptyText)
        }
        if listening {
            logLocked(.skip, reason: SpeechSkipReason.listening.rawValue, text: preview(sanitized))
            return .skipped(.listening)
        }
        if approvalActive {
            logLocked(.skip, reason: SpeechSkipReason.approvalActive.rawValue, text: preview(sanitized))
            return .skipped(.approvalActive)
        }
        guard backend.isAvailable else {
            logLocked(.failure, reason: "no_voice", text: preview(sanitized))
            setStateLocked(.unavailable("no_voice"))
            return .skipped(.unavailable)
        }
        if sanitized == lastSpokenText || current?.text == sanitized || queue.contains(where: { $0.text == sanitized }) {
            logLocked(.skip, reason: SpeechSkipReason.duplicate.rawValue, text: preview(sanitized))
            return .skipped(.duplicate)
        }
        if priority == .high, let active = current, active.priority != .high {
            // 高优先级（任务最终答复/阻断）抢占当前普通播报，但保留已排队的其余句子。
            generation += 1
            current = nil
            backend.stop()
            logLocked(.cancel, reason: "preempted", text: preview(active.text))
        }
        if queue.count >= maxPending {
            let dropped = queue.removeFirst()
            logLocked(.skip, reason: "queue_full", text: preview(dropped.text))
        }
        let item = QueuedItem(id: nextID, text: sanitized, priority: priority)
        nextID += 1
        if priority == .high {
            queue.insert(item, at: 0)
        } else {
            queue.append(item)
        }
        logLocked(.speak, reason: "queued", text: preview(sanitized))
        if current == nil {
            let startedAny = startNextLocked()
            if !startedAny && current == nil && queue.isEmpty {
                return .skipped(.unavailable)
            }
        }
        return .queued
    }

    @discardableResult
    private func startNextLocked() -> Bool {
        var startedAny = false
        while current == nil, !queue.isEmpty {
            let item = queue.removeFirst()
            current = item
            let gen = generation
            let request = SpeechUtteranceRequest(
                text: item.text,
                voiceIdentifier: config.voiceIdentifier,
                rate: config.rate,
                volume: config.volume
            )
            setStateLocked(.speaking(item.text))
            logLocked(.speak, reason: "started", text: preview(item.text))
            let started = backend.speak(request) { [weak self] result in
                self?.handleCompletion(id: item.id, generation: gen, result: result)
            }
            if !started {
                if current?.id == item.id {
                    current = nil
                    logLocked(.failure, reason: "backend_start_failed", text: preview(item.text))
                    setStateLocked(.unavailable("backend_start_failed"))
                }
                continue
            }
            startedAny = true
            break
        }
        return startedAny
    }

    private func handleCompletion(id: Int, generation gen: Int, result: SpeechSynthesisBackendResult) {
        lock.lock()
        defer { lock.unlock() }
        guard gen == generation, let active = current, active.id == id else { return }
        current = nil
        switch result {
        case .finished:
            lastSpokenText = active.text
            logLocked(.finish, reason: "finished", text: preview(active.text))
            onSpoken?(active.text)
        case .cancelled:
            logLocked(.cancel, reason: "backend_cancelled", text: preview(active.text))
        case .failed(let reason):
            logLocked(.failure, reason: reason.isEmpty ? "backend_failed" : reason, text: preview(active.text))
        }
        if queue.isEmpty {
            setStateLocked(.idle)
        } else {
            startNextLocked()
        }
    }

    private func stopLocked(reason: String) {
        let hadWork = current != nil || !queue.isEmpty
        generation += 1
        queue.removeAll()
        let active = current?.text
        current = nil
        if hadWork {
            backend.stop()
            logLocked(.stop, reason: reason, text: preview(active ?? ""))
            setStateLocked(.stopped(reason))
        }
    }

    private func setStateLocked(_ newState: SpeechOutputState) {
        state = newState
        onStateChange?(newState)
    }

    private func logLocked(_ kind: SpeechOutputLogEvent.Kind, reason: String, text: String) {
        onLog?(SpeechOutputLogEvent(kind: kind, reason: reason, textPreview: text, at: now()))
    }

    private func preview(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 80 ? String(trimmed.prefix(80)) + "…" : trimmed
    }
}
