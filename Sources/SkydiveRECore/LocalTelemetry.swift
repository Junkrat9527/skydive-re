import Foundation

/// 本地遥测样本：只测本地可观测的“本地模型往返耗时 / 帧采集耗时 / 动作耗时”，
/// 不冒充官方逐帧 RTT（官方 Round-trip time 仍为 absent）。
public struct LocalTelemetrySample: Codable, Equatable, Sendable {
    public static let disclaimer = "本地遥测（本地模型往返耗时/帧采集耗时/动作耗时，非官方逐帧 RTT）"

    public var id: UUID
    public var timestamp: Date
    public var frameID: String?
    public var turnIndex: Int?
    public var modelRoundTripMs: Double?
    public var frameCaptureMs: Double?
    public var actionDurationMs: Double?
    public var actionCount: Int
    public var executedActionNames: [String]
    public var note: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        frameID: String? = nil,
        turnIndex: Int? = nil,
        modelRoundTripMs: Double? = nil,
        frameCaptureMs: Double? = nil,
        actionDurationMs: Double? = nil,
        actionCount: Int = 0,
        executedActionNames: [String] = [],
        note: String = LocalTelemetrySample.disclaimer
    ) {
        self.id = id
        self.timestamp = timestamp
        self.frameID = frameID
        self.turnIndex = turnIndex
        self.modelRoundTripMs = modelRoundTripMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.frameCaptureMs = frameCaptureMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.actionDurationMs = actionDurationMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.actionCount = max(0, actionCount)
        self.executedActionNames = executedActionNames
        self.note = note
    }

    public static func ms(since start: Date, until end: Date = Date()) -> Double? {
        let value = end.timeIntervalSince(start) * 1000.0
        guard value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// 单行审计文本：明确“本地模型往返耗时/本地遥测”，不称官方 RTT。
    public var summaryLine: String {
        func fmt(_ value: Double?) -> String {
            guard let value else { return "未测" }
            return String(format: "%.1fms", value)
        }
        var parts: [String] = []
        parts.append("本地模型往返耗时=\(fmt(modelRoundTripMs))")
        parts.append("帧采集耗时=\(fmt(frameCaptureMs))")
        parts.append("动作耗时=\(fmt(actionDurationMs))（\(actionCount) 个动作）")
        if let frameID { parts.append("frame=\(frameID)") }
        if let turnIndex { parts.append("turn=\(turnIndex)") }
        if !executedActionNames.isEmpty {
            parts.append("动作=\(executedActionNames.joined(separator: ","))")
        }
        return Self.disclaimer + "：" + parts.joined(separator: "，")
    }

    /// 注入逐帧上下文的本地遥测行（明确非官方 RTT）。
    public var contextLine: String {
        func fmt(_ value: Double?) -> String {
            guard let value else { return "absent" }
            return String(format: "%.1fms", value)
        }
        return "Local telemetry (本地遥测，非官方 RTT): local_model_round_trip=\(fmt(modelRoundTripMs)), frame_capture=\(fmt(frameCaptureMs)), action_duration=\(fmt(actionDurationMs)), actions=\(actionCount)"
    }
}

/// 本地遥测记录器：线程安全、只保留最近 N 条，不写截图/输入内容/密钥；供审计、上下文和调试面板使用。
public final class LocalTelemetryRecorder: @unchecked Sendable {
    public let maxSamples: Int
    private let lock = NSLock()
    private var samples: [LocalTelemetrySample] = []

    public init(maxSamples: Int = 200) {
        self.maxSamples = max(1, maxSamples)
    }

    @discardableResult
    public func record(_ sample: LocalTelemetrySample) -> LocalTelemetrySample {
        lock.lock()
        samples.append(sample)
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }
        lock.unlock()
        return sample
    }

    public func latest() -> LocalTelemetrySample? {
        lock.lock()
        defer { lock.unlock() }
        return samples.last
    }

    public func all() -> [LocalTelemetrySample] {
        lock.lock()
        defer { lock.unlock() }
        return samples
    }

    public func summaryLines(limit: Int = 20) -> [String] {
        let items = Array(all().suffix(max(0, limit)))
        return items.reversed().map { sample in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return "[\(formatter.string(from: sample.timestamp))] \(sample.summaryLine)"
        }
    }

    public func averageModelRoundTripMs() -> Double? {
        let values = all().compactMap(\.modelRoundTripMs)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    public func averageFrameCaptureMs() -> Double? {
        let values = all().compactMap(\.frameCaptureMs)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    public func averageActionDurationMs() -> Double? {
        let values = all().compactMap(\.actionDurationMs)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    public func reset() {
        lock.lock()
        samples.removeAll()
        lock.unlock()
    }
}
