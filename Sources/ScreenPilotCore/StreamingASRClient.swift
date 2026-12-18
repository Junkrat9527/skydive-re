import Foundation

public struct StreamingASRConfig: Equatable, Sendable {
    /// 默认连续流式 ASR 端点（本地占位地址，16k mono s16le）；可用 SKYDIVE_ASR_WS 覆盖为自建端点。
    public static let defaultWSURL = "ws://127.0.0.1:18310/v1/streaming-asr"
    public static let defaultModel = "your-asr-model"
    public static let defaultSampleRate = 16000
    public static let defaultFormat = "pcm_s16le"
    public static let defaultChannels = 1
    public static let defaultTimeoutSeconds: TimeInterval = 10
    /// 句间停顿常达 1.5–2s；原 0.7s（后改 2.0s）仍会把稍长停顿误判为说完并提前 end。
    public static let defaultVADSilenceSeconds: Double = 2.5
    public static let defaultVADThreshold: Double = 0.015

    public var wsURL: String
    public var sampleRate: Int
    public var format: String
    public var channels: Int
    public var timeoutSeconds: TimeInterval
    public var vadSilenceSeconds: Double
    public var vadThreshold: Double
    public var model: String

    public init(
        wsURL: String = StreamingASRConfig.defaultWSURL,
        sampleRate: Int = StreamingASRConfig.defaultSampleRate,
        format: String = StreamingASRConfig.defaultFormat,
        channels: Int = StreamingASRConfig.defaultChannels,
        timeoutSeconds: TimeInterval = StreamingASRConfig.defaultTimeoutSeconds,
        vadSilenceSeconds: Double = StreamingASRConfig.defaultVADSilenceSeconds,
        vadThreshold: Double = StreamingASRConfig.defaultVADThreshold,
        model: String = StreamingASRConfig.defaultModel
    ) {
        self.wsURL = wsURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sampleRate = sampleRate
        self.format = format
        self.channels = channels
        self.timeoutSeconds = timeoutSeconds
        self.vadSilenceSeconds = vadSilenceSeconds
        self.vadThreshold = vadThreshold
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment) -> StreamingASRConfig {
        let url = clean(environment["SKYDIVE_ASR_WS"]) ?? defaultWSURL
        let model = clean(environment["SKYDIVE_ASR_MODEL"]) ?? defaultModel
        let sampleRate = environment["SKYDIVE_ASR_SAMPLE_RATE"].flatMap { Int($0) } ?? defaultSampleRate
        let format = clean(environment["SKYDIVE_ASR_FORMAT"]) ?? defaultFormat
        let channels = environment["SKYDIVE_ASR_CHANNELS"].flatMap { Int($0) } ?? defaultChannels
        let timeout = environment["SKYDIVE_ASR_WS_TIMEOUT_SECONDS"].flatMap { Double($0) } ?? defaultTimeoutSeconds
        let vadSilence = environment["SKYDIVE_ASR_VAD_SILENCE_SECONDS"].flatMap { Double($0) } ?? defaultVADSilenceSeconds
        let vadThreshold = environment["SKYDIVE_ASR_VAD_THRESHOLD"].flatMap { Double($0) } ?? defaultVADThreshold
        return StreamingASRConfig(
            wsURL: url,
            sampleRate: max(8000, min(sampleRate, 48000)),
            format: format,
            channels: max(1, min(channels, 2)),
            timeoutSeconds: max(2, min(timeout, 60)),
            vadSilenceSeconds: max(0, min(vadSilence, 10)),
            vadThreshold: max(0, min(vadThreshold, 1)),
            model: model
        )
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    /// 校验并构造带 sample_rate/format/channels 查询参数的 WebSocket URL。
    public func validatedURL() throws -> URL {
        guard let base = URL(string: wsURL),
              let scheme = base.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let host = base.host?.lowercased(), !host.isEmpty else {
            throw StreamingASRError.invalidURL(wsURL)
        }
        if host.contains("openai.com") || host.contains("chatgpt.com") {
            throw StreamingASRError.invalidURL(wsURL)
        }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw StreamingASRError.invalidURL(wsURL)
        }
        var items = components.queryItems ?? []
        func ensure(_ name: String, _ value: String) {
            if !items.contains(where: { $0.name == name }) {
                items.append(URLQueryItem(name: name, value: value))
            }
        }
        ensure("sample_rate", String(sampleRate))
        ensure("format", format)
        ensure("channels", String(channels))
        components.queryItems = items
        guard let url = components.url else {
            throw StreamingASRError.invalidURL(wsURL)
        }
        return url
    }

    public var summary: String {
        "ws=\(wsURL) model=\(model) sample_rate=\(sampleRate) format=\(format) channels=\(channels) timeout=\(Int(timeoutSeconds))s vad_silence=\(vadSilenceSeconds)s"
    }
}

public enum StreamingASREvent: Equatable, Sendable {
    case ready(model: String?)
    case partial(text: String, seq: Int?)
    case final(text: String, seq: Int?)
    case error(message: String)
    case unknown(type: String)
}

public enum StreamingASRError: Error, LocalizedError {
    case invalidURL(String)
    case transport(String)
    case send(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let value):
            return "流式 ASR WebSocket URL 无效：\(value)。请在 设置 → 语音识别（ASR） 填写 WebSocket URL，或设置 SKYDIVE_ASR_WS（默认 ws://127.0.0.1:18310/v1/streaming-asr）。"
        case .transport(let detail):
            return detail
        case .send(let detail):
            return detail
        }
    }
}

public enum StreamingASRProtocol {
    public static let endMessage = "{\"type\":\"end\"}"
    public static let resetMessage = "{\"type\":\"reset\"}"

    public static func audioMessage(pcm: Data) -> String {
        let obj: [String: Any] = [
            "type": "audio",
            "pcm": pcm.base64EncodedString()
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "{\"type\":\"audio\",\"pcm\":\"\(pcm.base64EncodedString())\"}"
    }

    public static func parseServerMessage(_ text: String) -> StreamingASREvent {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            return .unknown(type: "invalid_json")
        }
        let type = (dict["type"] as? String)?.lowercased() ?? "unknown"
        let seq = (dict["seq"] as? NSNumber)?.intValue
        switch type {
        case "ready":
            return .ready(model: dict["model"] as? String)
        case "partial":
            return .partial(text: (dict["text"] as? String) ?? "", seq: seq)
        case "final":
            return .final(text: (dict["text"] as? String) ?? "", seq: seq)
        case "error":
            return .error(message: (dict["message"] as? String) ?? "未知服务端错误")
        default:
            return .unknown(type: type)
        }
    }
}

/// URLSessionWebSocketTask 封装：发送 JSON 文本协议，接收 JSON 文本事件。
public final class StreamingASRSession: @unchecked Sendable {
    public let config: StreamingASRConfig
    public let url: URL
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var closed = false

    public init(config: StreamingASRConfig) throws {
        self.config = config
        let url = try config.validatedURL()
        self.url = url
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = config.timeoutSeconds
        sessionConfig.timeoutIntervalForResource = config.timeoutSeconds + 20
        sessionConfig.httpCookieAcceptPolicy = .never
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.waitsForConnectivity = false
        self.session = URLSession(configuration: sessionConfig)
        self.task = session.webSocketTask(with: url)
        self.task.resume()
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    public func send(text: String) async throws {
        if isClosed { throw StreamingASRError.send("流式 ASR 连接已关闭") }
        do {
            try await task.send(.string(text))
        } catch {
            throw mapTransportError(error)
        }
    }

    public func sendAudio(pcm: Data) async throws {
        try await send(text: StreamingASRProtocol.audioMessage(pcm: pcm))
    }

    public func sendEnd() async throws {
        try await send(text: StreamingASRProtocol.endMessage)
    }

    public func sendReset() async throws {
        try await send(text: StreamingASRProtocol.resetMessage)
    }

    /// 接收下一条文本事件；连接关闭或失败时抛出带中文说明的错误。
    public func receiveEvent() async throws -> StreamingASREvent? {
        if isClosed { return nil }
        do {
            let message = try await task.receive()
            switch message {
            case .string(let text):
                return StreamingASRProtocol.parseServerMessage(text)
            case .data(let data):
                return StreamingASRProtocol.parseServerMessage(String(data: data, encoding: .utf8) ?? "")
            @unknown default:
                return .unknown(type: "unknown_message")
            }
        } catch {
            if isClosed { return nil }
            throw mapTransportError(error)
        }
    }

    public func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    private func mapTransportError(_ error: Error) -> StreamingASRError {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut:
                return .transport("流式 ASR 连接/接收超时（\(Int(config.timeoutSeconds))s，\(config.wsURL)）。请确认流式 ASR 端点已启动，或在 设置 → 语音识别（ASR） 检查地址；将自动回退批量 ASR。")
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorBadServerResponse:
                return .transport("流式 ASR 服务不可达（\(config.wsURL)）：\(error.localizedDescription)。请确认流式 ASR 服务已启动，或在 设置 → 语音识别（ASR） 填写 WebSocket URL（或设置 SKYDIVE_ASR_WS）；将自动回退批量 ASR。")
            default:
                break
            }
        }
        return .transport("流式 ASR 连接失败（\(config.wsURL)）：\(error.localizedDescription)。将自动回退批量 ASR。")
    }
}

/// 分片转写文本合并（用于 mock/兼容路径），简单去重相邻重复/重叠。
public enum TranscriptMerger {
    /// 合并流式 partial：
    /// - 服务端返回累计文本时，新文本以旧文本为前缀 → 直接采用新文本；
    /// - 服务端返回逐段文本时，按重叠去重拼接，避免只保留前半句；
    /// - 服务端对已累计文本做小修正（公共前缀占比高）→ 用新版本替换。
    public static func mergePartial(existing: String, new: String) -> String {
        let a = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = new.trimmingCharacters(in: .whitespacesAndNewlines)
        if b.isEmpty { return a }
        if a.isEmpty { return b }
        if b == a { return a }
        if b.hasPrefix(a) { return b }
        if a.hasPrefix(b) { return a }
        let aChars = Array(a)
        let bChars = Array(b)
        var common = 0
        while common < min(aChars.count, bChars.count), aChars[common] == bChars[common] {
            common += 1
        }
        if common >= 2, Double(common) / Double(max(aChars.count, bChars.count)) >= 0.5 {
            return b
        }
        return merge(existing: a, new: b)
    }

    public static func merge(existing: String, new: String) -> String {
        let a = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = new.trimmingCharacters(in: .whitespacesAndNewlines)
        if b.isEmpty { return a }
        if a.isEmpty { return b }
        if b == a || a.hasSuffix(b) { return a }
        if b.hasPrefix(a) { return b }
        let maxOverlap = min(12, min(a.count, b.count))
        if maxOverlap > 0 {
            for overlap in stride(from: maxOverlap, through: 1, by: -1) {
                if a.suffix(overlap) == b.prefix(overlap) {
                    return a + b.dropFirst(overlap)
                }
            }
        }
        let needsSpace = (a.last?.isASCII == true) && (b.first?.isASCII == true)
        return a + (needsSpace ? " " : "") + b
    }
}

/// 轻量能量 VAD：用于静音停顿自动 end。
public struct StreamingVADState: Equatable, Sendable {
    public let threshold: Double
    public let silenceDuration: Double
    public private(set) var hasSpeech = false
    public private(set) var silenceSeconds = 0.0

    public init(threshold: Double = StreamingASRConfig.defaultVADThreshold, silenceDuration: Double = StreamingASRConfig.defaultVADSilenceSeconds) {
        self.threshold = threshold
        self.silenceDuration = max(0, silenceDuration)
    }

    public var enabled: Bool { silenceDuration > 0 }

    /// 输入一个音频分片的 RMS（0...1）与时长；返回是否应自动 end。
    public mutating func ingest(rms: Double, chunkDuration: Double) -> Bool {
        guard enabled else { return false }
        if rms >= threshold {
            hasSpeech = true
            silenceSeconds = 0
            return false
        }
        guard hasSpeech else { return false }
        silenceSeconds += max(0, chunkDuration)
        return silenceSeconds >= silenceDuration
    }

    public mutating func reset() {
        hasSpeech = false
        silenceSeconds = 0
    }
}

public enum PCMEnergy {
    /// 16-bit little-endian PCM 归一化 RMS（0...1）。
    public static func rmsNormalized(_ pcm: Data) -> Double {
        let sampleCount = pcm.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSquares = 0.0
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let low = Int16(bytes[i * 2])
                let high = Int16(bytes[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: UInt16(bitPattern: low) | UInt16(bitPattern: high))
                let normalized = Double(sample) / 32768.0
                sumSquares += normalized * normalized
            }
        }
        return sqrt(sumSquares / Double(sampleCount))
    }
}
