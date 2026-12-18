import Foundation

public struct ASRConfig: Equatable, Sendable {
    public static let defaultBase = "http://127.0.0.1:18300"
    public static let defaultModel = "your-asr-model"
    public static let defaultTimeoutSeconds: TimeInterval = 15

    public var baseURL: String
    public var model: String
    public var apiKey: String?
    public var timeoutSeconds: TimeInterval
    public var language: String

    public init(
        baseURL: String = ASRConfig.defaultBase,
        model: String = ASRConfig.defaultModel,
        apiKey: String? = nil,
        timeoutSeconds: TimeInterval = ASRConfig.defaultTimeoutSeconds,
        language: String = ""
    ) {
        self.baseURL = ASRConfig.normalizedBase(baseURL)
        self.model = model
        self.apiKey = apiKey
        self.timeoutSeconds = timeoutSeconds
        self.language = language
    }

    public static func normalizedBase(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment) -> ASRConfig {
        let base = clean(environment["SKYDIVE_ASR_BASE"]) ?? defaultBase
        let model = clean(environment["SKYDIVE_ASR_MODEL"]) ?? defaultModel
        let key = clean(environment["SKYDIVE_ASR_KEY"])
        let timeout = environment["SKYDIVE_ASR_TIMEOUT_SECONDS"].flatMap { Double($0) } ?? defaultTimeoutSeconds
        return ASRConfig(
            baseURL: base,
            model: model,
            apiKey: key,
            timeoutSeconds: max(2, min(timeout, 120))
        )
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    public func validateBaseURL() throws -> URL {
        let normalized = ASRConfig.normalizedBase(baseURL)
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            throw ASRError.invalidURL(baseURL)
        }
        if host.contains("openai.com") || host.contains("chatgpt.com") {
            throw ASRError.invalidURL(baseURL)
        }
        return url
    }

    public var transcriptionURL: URL? {
        let base = ASRConfig.normalizedBase(baseURL)
        if base.hasSuffix("/v1/audio/transcriptions") {
            return URL(string: base)
        }
        if base.hasSuffix("/v1") {
            return URL(string: base + "/audio/transcriptions")
        }
        return URL(string: base + "/v1/audio/transcriptions")
    }

    public var summary: String {
        let lang = language.isEmpty ? "" : " language=\(language)"
        return "asr=\(baseURL) model=\(model)\(lang) key=\((apiKey?.isEmpty == false) ? "已配置（已隐藏）" : "未配置") timeout=\(Int(timeoutSeconds))s"
    }
}

public struct ASRResult: Equatable, Sendable {
    public let text: String
    public let duration: Double?
    public let elapsed: Double?
    public let rtf: Double?
    public let model: String?

    public init(text: String, duration: Double? = nil, elapsed: Double? = nil, rtf: Double? = nil, model: String? = nil) {
        self.text = text
        self.duration = duration
        self.elapsed = elapsed
        self.rtf = rtf
        self.model = model
    }
}

public enum ASRError: Error, LocalizedError {
    case invalidURL(String)
    case transport(String)
    case httpError(status: Int, body: String)
    case invalidResponse(String)
    case emptyAudio

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let value):
            return "ASR Base URL 无效：\(value)。请在 设置 → 语音识别（ASR） 填写 Base URL，或设置 SKYDIVE_ASR_BASE，例如 http://127.0.0.1:18300"
        case .transport(let detail):
            return detail
        case .httpError(let status, let body):
            return "ASR 服务返回 HTTP \(status)：\(body)"
        case .invalidResponse(let detail):
            return "ASR 响应解析失败：\(detail)"
        case .emptyAudio:
            return "没有可转写的音频数据"
        }
    }
}

public enum WAVBuilder {
    public static let sampleRate = 16000
    public static let channels = 1
    public static let bitsPerSample = 16

    public static func header(
        sampleRate: Int = WAVBuilder.sampleRate,
        channels: Int = WAVBuilder.channels,
        bitsPerSample: Int = WAVBuilder.bitsPerSample,
        dataByteCount: Int
    ) -> Data {
        var data = Data(capacity: 44)
        func appendASCII(_ value: String) {
            data.append(value.data(using: .ascii) ?? Data())
        }
        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = UInt16(channels * bitsPerSample / 8)
        appendASCII("RIFF")
        appendUInt32(UInt32(36 + dataByteCount))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1)
        appendUInt16(UInt16(channels))
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(byteRate))
        appendUInt16(blockAlign)
        appendUInt16(UInt16(bitsPerSample))
        appendASCII("data")
        appendUInt32(UInt32(dataByteCount))
        return data
    }

    public static func wav(
        pcm: Data,
        sampleRate: Int = WAVBuilder.sampleRate,
        channels: Int = WAVBuilder.channels,
        bitsPerSample: Int = WAVBuilder.bitsPerSample
    ) -> Data {
        var result = header(sampleRate: sampleRate, channels: channels, bitsPerSample: bitsPerSample, dataByteCount: pcm.count)
        result.append(pcm)
        return result
    }

    public static func wav(pcm16kMono: Data) -> Data {
        wav(pcm: pcm16kMono, sampleRate: sampleRate, channels: channels, bitsPerSample: bitsPerSample)
    }

    /// 解析简单 PCM WAV，返回音频参数与 data chunk 内容。
    public static func parsePCM(from wavData: Data) -> (pcm: Data, sampleRate: Int, channels: Int, bitsPerSample: Int)? {
        guard wavData.count >= 12 else { return nil }
        let bytes = [UInt8](wavData)
        func ascii(_ range: Range<Int>) -> String {
            String(bytes: bytes[range], encoding: .ascii) ?? ""
        }
        func u32(_ offset: Int) -> UInt32? {
            guard offset + 4 <= bytes.count else { return nil }
            return UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }
        func u16(_ offset: Int) -> UInt16? {
            guard offset + 2 <= bytes.count else { return nil }
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        guard ascii(0..<4) == "RIFF", ascii(8..<12) == "WAVE" else { return nil }
        var index = 12
        var sampleRate = WAVBuilder.sampleRate
        var channels = WAVBuilder.channels
        var bits = WAVBuilder.bitsPerSample
        var foundFmt = false
        while index + 8 <= bytes.count {
            let id = ascii(index..<(index + 4))
            guard let chunkSize = u32(index + 4) else { break }
            let payloadStart = index + 8
            let payloadEnd = min(bytes.count, payloadStart + Int(chunkSize))
            if id == "fmt " && payloadStart + 16 <= bytes.count {
                channels = Int(u16(payloadStart + 2) ?? 1)
                sampleRate = Int(u32(payloadStart + 4) ?? 16000)
                bits = Int(u16(payloadStart + 14) ?? 16)
                foundFmt = true
            } else if id == "data" {
                guard foundFmt else { return nil }
                let pcm = wavData.subdata(in: payloadStart..<payloadEnd)
                return (pcm, sampleRate, max(1, channels), max(8, bits))
            }
            // RIFF chunks 对齐到偶数
            index = payloadStart + Int(chunkSize) + (Int(chunkSize) % 2)
        }
        return nil
    }

    /// 将 PCM 按固定时长切片，每片封装为独立 WAV（用于准实时分片转写与离线测试）。
    public static func sliceWAV(_ wavData: Data, chunkSeconds: Double) -> [Data] {
        guard let parsed = parsePCM(from: wavData) else { return [] }
        let bytesPerSecond = parsed.sampleRate * parsed.channels * parsed.bitsPerSample / 8
        let rawChunkBytes = WAVBuilder.chunkByteCount(
            bytesPerFrame: parsed.channels * parsed.bitsPerSample / 8,
            seconds: chunkSeconds,
            bytesPerSecond: bytesPerSecond
        )
        guard rawChunkBytes > 0 else { return [] }
        var slices: [Data] = []
        var offset = 0
        while offset < parsed.pcm.count {
            let end = min(parsed.pcm.count, offset + rawChunkBytes)
            let slice = parsed.pcm.subdata(in: offset..<end)
            if !slice.isEmpty {
                slices.append(WAVBuilder.wav(
                    pcm: slice,
                    sampleRate: parsed.sampleRate,
                    channels: parsed.channels,
                    bitsPerSample: parsed.bitsPerSample
                ))
            }
            offset = end
        }
        return slices
    }

    private static func chunkByteCount(bytesPerFrame: Int, seconds: Double, bytesPerSecond: Int) -> Int {
        let frames = max(1, Int((seconds * Double(bytesPerSecond) / Double(max(1, bytesPerFrame))).rounded()))
        let bytes = frames * max(1, bytesPerFrame)
        return max(bytes, bytesPerFrame)
    }
}

public final class ASRClient {
    public let config: ASRConfig
    private let session: URLSession

    public init(config: ASRConfig, session: URLSession? = nil) {
        self.config = config
        if let session {
            self.session = session
        } else {
            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.timeoutIntervalForRequest = config.timeoutSeconds
            sessionConfig.timeoutIntervalForResource = config.timeoutSeconds + 5
            sessionConfig.httpCookieAcceptPolicy = .never
            sessionConfig.httpShouldSetCookies = false
            self.session = URLSession(configuration: sessionConfig)
        }
    }

    public static func buildTranscriptionRequest(
        config: ASRConfig,
        wavData: Data,
        filename: String = "audio.wav"
    ) throws -> URLRequest {
        guard let baseURL = try? config.validateBaseURL(), let url = config.transcriptionURL else {
            throw ASRError.invalidURL(config.baseURL)
        }
        _ = baseURL
        guard !wavData.isEmpty else { throw ASRError.emptyAudio }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        let boundary = "----ScreenPilotBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key = config.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        var body = Data()
        func append(_ string: String) {
            body.append(Data(string.utf8))
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(wavData)
        append("\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        append(config.model)
        append("\r\n")
        let language = config.language.trimmingCharacters(in: .whitespacesAndNewlines)
        if !language.isEmpty {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
            append(language)
            append("\r\n")
        }
        append("--\(boundary)--\r\n")
        request.httpBody = body
        return request
    }

    public static func parseTranscriptionResponse(_ data: Data) throws -> ASRResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            throw ASRError.invalidResponse("响应不是 JSON 对象")
        }
        if let error = dict["error"] {
            let message: String
            if let dictError = error as? [String: Any] {
                message = (dictError["message"] as? String) ?? "\(dictError)"
            } else {
                message = "\(error)"
            }
            throw ASRError.invalidResponse(message)
        }
        guard let text = dict["text"] as? String else {
            throw ASRError.invalidResponse("缺少 text 字段")
        }
        return ASRResult(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            duration: (dict["duration"] as? NSNumber)?.doubleValue,
            elapsed: (dict["elapsed"] as? NSNumber)?.doubleValue,
            rtf: (dict["rtf"] as? NSNumber)?.doubleValue,
            model: dict["model"] as? String
        )
    }

    public func transcribe(wavData: Data) async throws -> ASRResult {
        let request = try ASRClient.buildTranscriptionRequest(config: config, wavData: wavData)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                throw ASRError.transport("ASR 请求超时（\(Int(config.timeoutSeconds))s），服务 \(config.baseURL) 可能过慢或不可达；已降级为文字输入。")
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet:
                throw ASRError.transport("ASR 服务不可达（\(config.baseURL)）：\(error.localizedDescription)。请检查 设置 → 语音识别（ASR） 的 Base URL 或 SKYDIVE_ASR_BASE；已降级为文字输入。")
            default:
                throw ASRError.transport("ASR 请求失败（\(config.baseURL)）：\(error.localizedDescription)")
            }
        } catch {
            throw ASRError.transport("ASR 请求失败（\(config.baseURL)）：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw ASRError.invalidResponse("非 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            let snippet = body.count > 400 ? String(body.prefix(400)) + "..." : body
            throw ASRError.httpError(status: http.statusCode, body: sanitize(snippet))
        }
        do {
            return try ASRClient.parseTranscriptionResponse(data)
        } catch let error as ASRError {
            throw error
        } catch {
            throw ASRError.invalidResponse(error.localizedDescription)
        }
    }

    private func sanitize(_ text: String) -> String {
        guard let key = config.apiKey, !key.isEmpty else { return text }
        return text.replacingOccurrences(of: key, with: "<redacted>")
    }
}
