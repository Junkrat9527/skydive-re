import Foundation
import AVFoundation
import CoreAudio
import CoreMedia

/// 语音转写通道：
/// - off：关闭语音识别（仅文字输入）；
/// - systemSpeech：macOS 系统语音识别（公开 Speech API，优先本机）；
/// - batchASR：OpenAI 兼容整段转写 HTTP；
/// - streamingWS：流式 WebSocket ASR，可选整段 HTTP 兜底。
public enum VoiceTransport: Equatable, Sendable {
    case off
    case systemSpeech(language: String)
    case batchASR(ASRConfig)
    case streamingWS(StreamingASRConfig)

    public static func defaultTransport(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        settings: SkydiveRESettings? = nil
    ) -> VoiceTransport {
        let effective = ASRConfigLoader.load(environment: environment, settings: settings)
        switch effective.mode {
        case .off:
            return .off
        case .systemSpeech:
            return .systemSpeech(language: effective.language)
        case .batchHTTP:
            return .batchASR(effective.batch)
        case .streamingWS:
            return .streamingWS(effective.streaming)
        }
    }

    /// 流式模式下的不可达回退配置（整段 HTTP ASR）；SKYDIVE_ASR_FALLBACK=off 或在设置中关闭回退时为 nil。
    public static func fallbackBatchConfig(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        settings: SkydiveRESettings? = nil
    ) -> ASRConfig? {
        ASRConfigLoader.load(environment: environment, settings: settings).fallbackBatch
    }

    public var isValid: Bool {
        switch self {
        case .off:
            return false
        case .systemSpeech:
            return true
        case .batchASR(let config):
            return (try? config.validateBaseURL()) != nil && config.transcriptionURL != nil
        case .streamingWS(let config):
            return (try? config.validatedURL()) != nil
        }
    }

    public var summary: String {
        switch self {
        case .off:
            return "关闭（仅文字输入）"
        case .systemSpeech(let language):
            return "macOS 系统语音识别（\(language)，优先本机）"
        case .batchASR(let config):
            return "批量 ASR 整段转写（\(config.summary)）"
        case .streamingWS(let config):
            return "流式 WebSocket（\(config.summary)）"
        }
    }

    public var shortLabel: String {
        switch self {
        case .off:
            return "语音已关闭"
        case .systemSpeech:
            return "系统语音识别"
        case .batchASR:
            return "批量 ASR 整段转写"
        case .streamingWS:
            return "流式 ASR"
        }
    }
}

/// 语音输入就绪状态（纯逻辑，可离线自测）。
public enum VoiceReadiness: Equatable, Sendable {
    case ready(String)
    case notConfigured
    case needsMicPermission
    case micDenied
    case configInvalid(String)
    case unavailable(String)

    public var message: String {
        switch self {
        case .ready(let summary):
            return "语音输入可用（麦克风采集 → \(summary)；final 后发送给已配置的多模态模型）"
        case .notConfigured:
            return "未配置语音识别（ASR）：请在 设置 → 语音识别（ASR） 选择模式并填写配置，或直接使用文字输入；文字输入与桌面操作不受影响。"
        case .needsMicPermission:
            return "点击语音按钮后将请求麦克风权限"
        case .micDenied:
            return "麦克风未授权，已降级为文字输入。请到 系统设置 → 隐私与安全性 → 麦克风 授权 Skydive RE/终端。"
        case .configInvalid(let detail):
            return "ASR 配置无效（\(detail)），已降级为文字输入。请在 设置 → 语音识别（ASR） 检查地址与模型名称。"
        case .unavailable(let detail):
            return "语音识别当前不可用（\(detail)），已降级为文字输入。"
        }
    }
}

public enum VoicePermissionEvaluator {
    public static func readiness(micStatus: AVAuthorizationStatus, transport: VoiceTransport) -> VoiceReadiness {
        if case .off = transport { return .notConfigured }
        switch micStatus {
        case .authorized:
            return transport.isValid ? .ready(transport.shortLabel) : .configInvalid(transport.summary)
        case .notDetermined:
            return .needsMicPermission
        case .denied, .restricted:
            return .micDenied
        @unknown default:
            return .micDenied
        }
    }
}

public enum VoiceEngineState: Equatable, Sendable {
    case idle
    case listening
    case processing
    case unavailable
    case failed(String)

    public var label: String {
        switch self {
        case .idle: return "语音待命"
        case .listening: return "正在听…"
        case .processing: return "转写中…"
        case .unavailable: return "语音不可用（文字输入）"
        case .failed(let message): return "语音失败：\(message)"
        }
    }
}

/// 采集信号强度判断：用于识别“输入设备无信号/全静音”与“极短噪声”，避免把静音送给 ASR 后触发回退幻觉。
public struct VoiceSignalTracker: Equatable, Sendable {
    /// 有效有声阈值（100ms 窗口归一化 RMS）。蓝牙无信号设备实测约 0.0001，正常近讲人声约 0.04–0.15，环境底噪约 0.001–0.003。
    public static let audibleThreshold: Double = 0.005
    /// 自动发送前更高的人声阈值，过滤持续环境底噪（非人声）导致的误发送。
    public static let speechThreshold: Double = 0.01
    /// 默认按 100ms（16k mono s16le = 3200 字节）滑动窗口评估，避免单个短时瞬态噪声误判。
    public static let defaultWindowBytes = 3200
    /// 自动发送前要求的最短累计有声时长（秒）；单个 100ms 点击/爆音不算有效语音。
    public static let minAudibleSeconds: Double = 0.2

    public static func peakWindowRMS(_ pcm: Data, windowBytes: Int = defaultWindowBytes) -> Double {
        let window = max(2, windowBytes)
        guard !pcm.isEmpty else { return 0 }
        var peak = 0.0
        var offset = 0
        while offset < pcm.count {
            let end = min(pcm.count, offset + window)
            let chunk = pcm.subdata(in: offset..<end)
            peak = max(peak, PCMEnergy.rmsNormalized(chunk))
            offset = end
        }
        return peak
    }

    public static func hasAudibleSignal(_ pcm: Data, windowBytes: Int = defaultWindowBytes) -> Bool {
        peakWindowRMS(pcm, windowBytes: windowBytes) >= audibleThreshold
    }

    /// 累计达到有声阈值的时长（秒），按窗口计数 * 单窗口时长估算。
    public static func audibleDuration(
        _ pcm: Data,
        windowBytes: Int = defaultWindowBytes,
        bytesPerWindow: Int? = nil,
        bytesPerSecond: Double = 32000,
        threshold: Double = audibleThreshold
    ) -> Double {
        let window = max(2, windowBytes)
        guard !pcm.isEmpty, bytesPerSecond > 0 else { return 0 }
        let effectiveBytesPerWindow = Double(bytesPerWindow ?? window)
        let windowSeconds = effectiveBytesPerWindow / bytesPerSecond
        var audibleWindows = 0
        var offset = 0
        while offset < pcm.count {
            let end = min(pcm.count, offset + window)
            let chunk = pcm.subdata(in: offset..<end)
            if PCMEnergy.rmsNormalized(chunk) >= threshold {
                audibleWindows += 1
            }
            offset = end
        }
        return Double(audibleWindows) * windowSeconds
    }

    /// 是否包含“足够长的有效人声”：既要超过人声阈值，也要持续至少 minAudibleSeconds。
    public static func hasSubstantialSignal(
        _ pcm: Data,
        windowBytes: Int = defaultWindowBytes,
        bytesPerSecond: Double = 32000,
        minSeconds: Double = minAudibleSeconds
    ) -> Bool {
        guard peakWindowRMS(pcm, windowBytes: windowBytes) >= speechThreshold else { return false }
        let duration = audibleDuration(pcm, windowBytes: windowBytes, bytesPerSecond: bytesPerSecond, threshold: speechThreshold)
        return duration + 1e-9 >= max(0, minSeconds)
    }
}

/// 运行中/空闲时语音 recognition 结果的路由（纯逻辑，可离线自测）。
public enum VoiceRecognitionRoute: Equatable, Sendable {
    case startTask
    case steerRunningTask
    case draftOnly
    case ignoreEmpty
}

public enum VoiceSteeringRouter {
    /// - 空闲且 autoSendVoice：final 后自动开始新任务；
    /// - 任务运行中：走与运行中打字一致的 steering 队列（自动发送开启时），而不是停掉任务或新建任务；
    /// - 其他：只把文本放进输入框。
    public static func route(text: String, isRunning: Bool, autoSendVoice: Bool) -> VoiceRecognitionRoute {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .ignoreEmpty }
        if isRunning {
            return autoSendVoice ? .steerRunningTask : .draftOnly
        }
        return autoSendVoice ? .startTask : .draftOnly
    }
}

/// 音频输入设备信息（跟随系统默认输入，也可用 SKYDIVE_AUDIO_INPUT 指定，不改系统全局设置）。
public struct AudioInputDevice: Equatable, Sendable {
    public let id: AudioDeviceID
    public let name: String
    public let uid: String
    public let isBluetooth: Bool
    public let isBuiltIn: Bool
    public let inputChannels: Int
    public let sampleRate: Double?

    public init(
        id: AudioDeviceID,
        name: String,
        uid: String = "",
        isBluetooth: Bool = false,
        isBuiltIn: Bool = false,
        inputChannels: Int = 1,
        sampleRate: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.uid = uid
        self.isBluetooth = isBluetooth
        self.isBuiltIn = isBuiltIn
        self.inputChannels = inputChannels
        self.sampleRate = sampleRate
    }

    /// 设备短名（不含采样率），用于紧凑状态栏/标签。
    public var displayName: String {
        var tags: [String] = []
        if isBluetooth { tags.append("蓝牙") }
        if isBuiltIn { tags.append("内置") }
        let tag = tags.isEmpty ? "" : "（\(tags.joined(separator: "、"))）"
        return "\(name)\(tag)"
    }

    public var summary: String {
        if let rate = sampleRate, rate > 0 {
            return "\(displayName)（\(Int(rate))Hz）"
        }
        return displayName
    }
}

public enum AudioInputSelection: Equatable, Sendable {
    case systemDefault(AudioInputDevice?)
    case configured(AudioInputDevice)
    case notFound(requested: String, available: [String])
}

/// 当前系统默认输入设备信息（用于设备选择、提示与自测，方便定位“选到无信号蓝牙设备”）。
public enum AudioInputDeviceInfo {
    private static func stringProperty(_ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var name: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &name) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, pointer)
        }
        guard status == noErr else { return nil }
        let value = name as String
        return value.isEmpty ? nil : value
    }

    private static func doubleProperty(_ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> Double? {
        var value = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func u32Property(_ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    public static func inputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    public static func deviceInfo(id: AudioDeviceID) -> AudioInputDevice? {
        guard id != 0 else { return nil }
        let name = stringProperty(id, kAudioObjectPropertyName) ?? "未知设备"
        let uid = stringProperty(id, kAudioDevicePropertyDeviceUID) ?? ""
        let transport = u32Property(id, kAudioDevicePropertyTransportType)
        let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        let builtIn = transport == kAudioDeviceTransportTypeBuiltIn
        let channels = inputChannelCount(id)
        let rate = doubleProperty(id, kAudioDevicePropertyNominalSampleRate)
        return AudioInputDevice(
            id: id,
            name: name,
            uid: uid,
            isBluetooth: bluetooth,
            isBuiltIn: builtIn,
            inputChannels: channels,
            sampleRate: rate
        )
    }

    public static func allInputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { deviceInfo(id: $0) }.filter { $0.inputChannels > 0 }
    }

    public static func defaultInputDevice() -> (id: AudioDeviceID, name: String, sampleRate: Double?)? {
        guard let device = defaultInputDeviceInfo() else { return nil }
        return (device.id, device.name, device.sampleRate)
    }

    public static func defaultInputDeviceInfo() -> AudioInputDevice? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceInfo(id: deviceID)
    }

    /// 纯匹配：支持设备 ID 数字、UID、名称精确/包含；"内置/built-in" 优先内置麦克风。
    public static func matchInputDevice(query: String, in devices: [AudioInputDevice]) -> AudioInputDevice? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if let numeric = AudioDeviceID(trimmed), let byID = devices.first(where: { $0.id == numeric }) {
            return byID
        }
        if let uidMatch = devices.first(where: { !$0.uid.isEmpty && $0.uid == trimmed }) {
            return uidMatch
        }
        if let exact = devices.first(where: { $0.name.lowercased() == lower }) {
            return exact
        }
        if ["内置", "built-in", "builtin", "internal", "macbook"].contains(lower),
           let builtIn = devices.first(where: { $0.isBuiltIn }) {
            return builtIn
        }
        if let contains = devices.first(where: { $0.name.lowercased().contains(lower) }) {
            return contains
        }
        if let uidContains = devices.first(where: { $0.uid.lowercased().contains(lower) }) {
            return uidContains
        }
        return nil
    }

    /// 自动模式选择策略：系统默认是蓝牙输入（常见无采音）时优先改用 Mac 内置麦克风；
    /// 其他情况跟随系统默认；系统没有默认输入时优先内置。只改应用内采集设备，不改系统全局设置。
    public static func preferredAutomaticInputDevice(
        systemDefault: AudioInputDevice?,
        devices: [AudioInputDevice]
    ) -> AudioInputDevice? {
        let builtIn = devices.first(where: { $0.isBuiltIn })
        guard let systemDefault else { return builtIn ?? devices.first }
        if systemDefault.isBluetooth, let builtIn, builtIn.id != systemDefault.id {
            return builtIn
        }
        return systemDefault
    }

    /// 是否发生了“系统默认蓝牙 → 应用内自动改用内置麦克风”。
    public static func isBluetoothAutoFallback(
        selected: AudioInputDevice?,
        systemDefault: AudioInputDevice?
    ) -> Bool {
        guard let selected, let systemDefault else { return false }
        return selected.isBuiltIn && systemDefault.isBluetooth && selected.id != systemDefault.id
    }

    /// 解析 SKYDIVE_AUDIO_INPUT：未设置/auto/default 使用自动策略（优先内置、蓝牙默认自动回退内置）；
    /// 显式指定则按名称/UID/ID 匹配（保留用户覆盖能力）。
    public static func selectInputDevice(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        devices: [AudioInputDevice]? = nil,
        defaultDevice: AudioInputDevice? = AudioInputDeviceInfo.defaultInputDeviceInfo()
    ) -> AudioInputSelection {
        let query = (environment["SKYDIVE_AUDIO_INPUT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = query.lowercased()
        let candidates = devices ?? allInputDevices()
        if query.isEmpty || ["system", "default", "auto", "system-default"].contains(lower) {
            let selected = preferredAutomaticInputDevice(systemDefault: defaultDevice, devices: candidates)
            return .systemDefault(selected)
        }
        if let matched = matchInputDevice(query: query, in: candidates) {
            return .configured(matched)
        }
        return .notFound(requested: query, available: candidates.map { $0.name })
    }

    public static func effectiveInputSummary(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        devices: [AudioInputDevice]? = nil,
        defaultDevice: AudioInputDevice? = AudioInputDeviceInfo.defaultInputDeviceInfo()
    ) -> String {
        switch selectInputDevice(environment: environment, devices: devices, defaultDevice: defaultDevice) {
        case .systemDefault(let device):
            guard let device else { return "未检测到麦克风（未找到输入设备）" }
            if isBluetoothAutoFallback(selected: device, systemDefault: defaultDevice) {
                return "\(device.summary)（自动改用内置；系统默认：\(defaultDevice?.summary ?? "蓝牙设备")）"
            }
            return device.summary
        case .configured(let device):
            return "\(device.summary)（SKYDIVE_AUDIO_INPUT 指定）"
        case .notFound(let requested, _):
            return "未找到指定设备 \(requested)（可用 SKYDIVE_AUDIO_INPUT 改为系统默认或其他设备）"
        }
    }

    /// 紧凑显示名（不含采样率与长说明），用于 Composer 底栏/设置窗口。
    public static func effectiveInputDisplayName(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        devices: [AudioInputDevice]? = nil,
        defaultDevice: AudioInputDevice? = AudioInputDeviceInfo.defaultInputDeviceInfo()
    ) -> String {
        switch selectInputDevice(environment: environment, devices: devices, defaultDevice: defaultDevice) {
        case .systemDefault(let device):
            return device?.displayName ?? "未检测到麦克风"
        case .configured(let device):
            return device.displayName
        case .notFound(let requested, _):
            return "未找到 \(requested)"
        }
    }

    /// 极简用户语言标签：内置 / 蓝牙 / 设备短名，用于 Composer 底栏；详细采样率等只在 tooltip/设置/日志。
    public static func effectiveInputShortLabel(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        devices: [AudioInputDevice]? = nil,
        defaultDevice: AudioInputDevice? = AudioInputDeviceInfo.defaultInputDeviceInfo()
    ) -> String {
        switch selectInputDevice(environment: environment, devices: devices, defaultDevice: defaultDevice) {
        case .systemDefault(let device):
            guard let device else { return "未检测到" }
            if device.isBuiltIn { return "内置" }
            if device.isBluetooth { return "蓝牙" }
            return device.displayName
        case .configured(let device):
            if device.isBuiltIn { return "内置" }
            if device.isBluetooth { return "蓝牙" }
            return device.displayName
        case .notFound:
            return "未找到"
        }
    }

    public static func defaultInputSummary() -> String {
        defaultInputDeviceInfo()?.summary ?? "未知设备（未找到默认输入设备）"
    }
}

public final class VoiceInputController: @unchecked Sendable {
    public var onPartial: ((String) -> Void)?
    public var onFinal: ((String) -> Void)?
    public var onError: ((String) -> Void)?
    public var onStateChange: ((VoiceEngineState) -> Void)?
    public var onLevel: ((Float) -> Void)?
    public var onNotice: ((String) -> Void)?

    public let transport: VoiceTransport
    private let fallbackConfig: ASRConfig?
    private let environment: [String: String]
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.voice")
    private var captureSession: AVCaptureSession?
    private var captureOutput: AVCaptureAudioDataOutput?
    private var captureDelegate: AudioCaptureDelegate?
    private var activeInputDevice: AudioInputDevice?
    private var captureSampleRate: Int = WAVBuilder.sampleRate
    private var captureChannels: Int = WAVBuilder.channels
    private var selectionWasExplicit = false
    private var autoFallbackAttempted = false
    private var silenceProbeWorkItem: DispatchWorkItem?

    // 模拟音频回放（CLI 自测：构造 WAV 走完整 VAD/流式链路）
    private var simulatedPCM: Data?
    private var simulatedOffset = 0
    private var simulatedSpeed: Double = 1
    private var simulatedBytesPerSecond: Int = 32000
    private var simulatedWorkItem: DispatchWorkItem?
    private var simulatedTrailingSilenceChunks = 0

    private enum ActiveMode { case none, batch, streaming, systemSpeech }
    private var mode: ActiveMode = .none
    private let systemSpeechLanguage: String?
    private let systemSpeechTimeout: Double
    private let systemSpeechTranscriber: (@Sendable (Data, String) async throws -> String)?

    // 通用状态
    private var listening = false
    private var stopping = false
    /// 同一会话内权限请求单飞标记：多次触发 start 只发起一次系统授权请求。
    private var permissionRequestInFlight = false
    private var sessionId = UUID()
    private var finalDelivered = false
    private var accumulatedText = ""
    private var pendingPCM = Data()
    private var maxDurationWorkItem: DispatchWorkItem?
    private var readyTimeoutWorkItem: DispatchWorkItem?
    private var streamReady = false
    private var fallbackAttempted = false

    // 批处理（批量 ASR）
    private var batchPCM = Data()

    // 流式 WebSocket（可插拔）
    private var streamConfig: StreamingASRConfig?
    private var vad: StreamingVADState?
    private var session: StreamingASRSession?
    private var receiveTask: Task<Void, Never>?
    private var sendQueue: [String] = []
    private var senderRunning = false
    private var sendTask: Task<Void, Never>?
    private var endSent = false
    private var stopTimeoutWorkItem: DispatchWorkItem?
    private var chunkBytes: Int = 3200
    private var levelCounter = 0

    public init(
        transport: VoiceTransport? = nil,
        fallback: ASRConfig? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        settings: SkydiveRESettings? = nil,
        systemSpeechTranscriber: (@Sendable (Data, String) async throws -> String)? = nil
    ) {
        let resolved = transport ?? VoiceTransport.defaultTransport(environment: environment, settings: settings)
        self.transport = resolved
        self.environment = environment
        self.systemSpeechTimeout = ASRConfigLoader.load(environment: environment, settings: settings).batch.timeoutSeconds
        self.systemSpeechTranscriber = systemSpeechTranscriber
        if case .systemSpeech(let language) = resolved {
            self.systemSpeechLanguage = language
        } else {
            self.systemSpeechLanguage = nil
        }
        if case .streamingWS(let config) = resolved {
            self.fallbackConfig = fallback ?? VoiceTransport.fallbackBatchConfig(environment: environment, settings: settings)
            self.streamConfig = config
            self.vad = StreamingVADState(threshold: config.vadThreshold, silenceDuration: config.vadSilenceSeconds)
            self.chunkBytes = max(320, (config.sampleRate / 10) * config.channels * 2)
        } else {
            self.fallbackConfig = nil
        }
    }

    public var isListening: Bool {
        queue.sync { listening }
    }

    public var readiness: VoiceReadiness {
        VoicePermissionEvaluator.readiness(
            micStatus: AVCaptureDevice.authorizationStatus(for: .audio),
            transport: transport
        )
    }

    public func start(maxDuration: TimeInterval = 60) {
        queue.async { [weak self] in
            guard let self, !self.listening, !self.stopping else { return }
            // 用户连续点击/重复触发时，权限请求未返回前不再发起第二次 TCC 请求。
            guard !self.permissionRequestInFlight else { return }
            if case .off = self.transport {
                self.emitError("未配置语音识别（ASR）：请在 设置 → 语音识别（ASR） 选择模式并填写配置，或直接使用文字输入。")
                self.emitState(.unavailable)
                return
            }
            if case .systemSpeech(let language) = self.transport {
                self.startSystemSpeechFlow(language: language, maxDuration: maxDuration)
                return
            }
            let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            switch micStatus {
            case .notDetermined:
                self.permissionRequestInFlight = true
                self.emitState(.processing)
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                    guard let self else { return }
                    self.queue.async {
                        self.permissionRequestInFlight = false
                        if granted {
                            self.beginCapture(maxDuration: maxDuration)
                        } else {
                            self.emitError("麦克风未授权，已降级为文字输入。请到 系统设置 → 隐私与安全性 → 麦克风 授权 Skydive RE/终端。")
                            self.emitState(.unavailable)
                        }
                    }
                }
            case .authorized:
                self.beginCapture(maxDuration: maxDuration)
            case .denied, .restricted:
                self.emitError("麦克风未授权，已降级为文字输入。请到 系统设置 → 隐私与安全性 → 麦克风 授权 Skydive RE/终端。")
                self.emitState(.unavailable)
            @unknown default:
                self.emitError("麦克风权限状态未知，已降级为文字输入。")
                self.emitState(.unavailable)
            }
        }
    }

    private func beginCapture(maxDuration: TimeInterval) {
        switch transport {
        case .off:
            emitError("未配置语音识别（ASR）：请在 设置 → 语音识别（ASR） 选择模式并填写配置，或直接使用文字输入。")
            emitState(.unavailable)
        case .systemSpeech(let language):
            beginSystemSpeech(language: language, maxDuration: maxDuration)
        case .batchASR(let config):
            beginBatch(config: config, maxDuration: maxDuration)
        case .streamingWS(let config):
            beginStreaming(config: config, maxDuration: maxDuration)
        }
    }

    /// 系统语音识别：仅在用户主动开始语音时请求 Speech 授权，再走麦克风采集。
    private func startSystemSpeechFlow(language: String, maxDuration: TimeInterval) {
        let proceed: (Bool) -> Void = { [weak self] speechGranted in
            guard let self else { return }
            if !speechGranted {
                self.emitError("macOS 系统语音识别未授权：请到 系统设置 → 隐私与安全性 → 语音识别 勾选 Skydive RE/终端后重试，或在 设置 → 语音识别（ASR） 改用其他模式。")
                self.emitState(.unavailable)
                return
            }
            let availability = SystemSpeechRecognizer.availability(language: language)
            if !availability.available {
                self.emitError("macOS 系统语音识别不可用：\(availability.message ?? "当前系统语言不可用")。请在 设置 → 语音识别（ASR） 改用其他模式。")
                self.emitState(.unavailable)
                return
            }
            let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            switch micStatus {
            case .authorized:
                self.beginSystemSpeech(language: language, maxDuration: maxDuration)
            case .notDetermined:
                self.permissionRequestInFlight = true
                self.emitState(.processing)
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                    guard let self else { return }
                    self.queue.async {
                        self.permissionRequestInFlight = false
                        if granted {
                            self.beginSystemSpeech(language: language, maxDuration: maxDuration)
                        } else {
                            self.emitError("麦克风未授权，已降级为文字输入。请到 系统设置 → 隐私与安全性 → 麦克风 授权 Skydive RE/终端。")
                            self.emitState(.unavailable)
                        }
                    }
                }
            case .denied, .restricted:
                self.emitError("麦克风未授权，已降级为文字输入。请到 系统设置 → 隐私与安全性 → 麦克风 授权 Skydive RE/终端。")
                self.emitState(.unavailable)
            @unknown default:
                self.emitError("麦克风权限状态未知，已降级为文字输入。")
                self.emitState(.unavailable)
            }
        }
        let status = SystemSpeechRecognizer.authorizationStatus()
        if status == .authorized {
            proceed(true)
        } else if status == .notDetermined {
            permissionRequestInFlight = true
            Task { @MainActor in
                let granted = await SystemSpeechRecognizer.requestAuthorization()
                self.queue.async {
                    self.permissionRequestInFlight = false
                    proceed(granted)
                }
            }
        } else {
            proceed(false)
        }
    }

    private func beginSystemSpeech(
        language: String,
        maxDuration: TimeInterval,
        simulatedPCM: Data? = nil
    ) {
        mode = .systemSpeech
        sessionId = UUID()
        finalDelivered = false
        listening = false
        stopping = false
        autoFallbackAttempted = false
        selectionWasExplicit = false
        batchPCM.removeAll(keepingCapacity: true)
        pendingPCM.removeAll(keepingCapacity: true)
        accumulatedText = ""
        if let simulatedPCM {
            listening = true
            emitState(.listening)
            scheduleMaxDuration(maxDuration)
            startSimulatedFeed(simulatedPCM, sampleRate: WAVBuilder.sampleRate, channels: WAVBuilder.channels, speed: 1)
            return
        }
        guard prepareAudio(sampleRate: WAVBuilder.sampleRate, channels: WAVBuilder.channels) else {
            mode = .none
            return
        }
        listening = true
        emitState(.listening)
        scheduleMaxDuration(maxDuration)
    }

    // MARK: - 音频采集公共部分

    private func prepareAudio(
        sampleRate: Int,
        channels: Int,
        forcedDevice: AudioInputDevice? = nil,
        isFallback: Bool = false
    ) -> Bool {
        captureSampleRate = sampleRate
        captureChannels = channels
        if let forcedDevice {
            activeInputDevice = forcedDevice
            selectionWasExplicit = false
            if !isFallback {
                emitNotice("语音输入设备: \(forcedDevice.summary)（应用内指定）")
            }
        } else {
            let selection = AudioInputDeviceInfo.selectInputDevice(environment: environment)
            switch selection {
            case .notFound(let requested, let available):
                let list = available.isEmpty ? "无" : available.joined(separator: "、")
                emitError("找不到 SKYDIVE_AUDIO_INPUT=\(requested) 指定的输入设备。可用输入设备：\(list)。请改成系统默认（不设置或 SKYDIVE_AUDIO_INPUT=default）或其他设备。")
                emitState(.unavailable)
                return false
            case .configured(let device):
                activeInputDevice = device
                selectionWasExplicit = true
                emitNotice("语音输入设备: \(device.summary)（已按 SKYDIVE_AUDIO_INPUT 指定）")
                if device.isBluetooth {
                    emitNotice("当前语音输入是蓝牙设备 \(device.name)，若无声请改回内置麦克风（SKYDIVE_AUDIO_INPUT=内置）。")
                }
            case .systemDefault(let device):
                activeInputDevice = device
                selectionWasExplicit = false
                if let device {
                    let systemDefault = AudioInputDeviceInfo.defaultInputDeviceInfo()
                    if AudioInputDeviceInfo.isBluetoothAutoFallback(selected: device, systemDefault: systemDefault), let systemDefault {
                        emitNotice("系统默认输入是蓝牙设备 \(systemDefault.name)（可能无信号），已自动改用内置麦克风 \(device.name)（应用内切换，不改系统设置）。")
                    } else {
                        emitNotice("语音输入设备: \(device.summary)（跟随系统默认输入）")
                        if device.isBluetooth {
                            emitNotice("当前系统默认输入是蓝牙设备 \(device.name)，蓝牙麦克风可能无信号；若无信号将尝试自动改用内置麦克风。")
                        }
                    }
                }
            }
        }
        guard sampleRate > 0, channels > 0 else {
            emitError("音频输入设备不可用（采样率/声道无效），已降级为文字输入。")
            emitState(.unavailable)
            return false
        }
        guard let captureDevice = Self.matchCaptureDevice(for: activeInputDevice) else {
            emitError("找不到可用的系统麦克风，已降级为文字输入。")
            emitState(.unavailable)
            return false
        }
        cleanupCaptureSession()
        let newSession = AVCaptureSession()
        newSession.beginConfiguration()
        let deviceInput: AVCaptureDeviceInput
        do {
            deviceInput = try AVCaptureDeviceInput(device: captureDevice)
        } catch {
            newSession.commitConfiguration()
            emitError("无法打开麦克风 \(captureDevice.localizedName)：\(error.localizedDescription)。已降级为文字输入。")
            emitState(.failed(error.localizedDescription))
            return false
        }
        guard newSession.canAddInput(deviceInput) else {
            newSession.commitConfiguration()
            emitError("音频输入设备不可用（无法添加 \(captureDevice.localizedName)），已降级为文字输入。")
            emitState(.unavailable)
            return false
        }
        newSession.addInput(deviceInput)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let delegate = AudioCaptureDelegate { [weak self] pcm in
            guard let self else { return }
            self.queue.async { self.receivePCM(pcm) }
        }
        output.setSampleBufferDelegate(delegate, queue: DispatchQueue(label: "io.github.cleanroom.skydive-re.voice.capture"))
        guard newSession.canAddOutput(output) else {
            newSession.commitConfiguration()
            emitError("音频输入设备不可用（无法添加采集输出），已降级为文字输入。")
            emitState(.unavailable)
            return false
        }
        newSession.addOutput(output)
        newSession.commitConfiguration()
        newSession.startRunning()
        guard newSession.isRunning else {
            emitError("无法启动麦克风 \(captureDevice.localizedName)，已降级为文字输入。")
            emitState(.failed("麦克风未启动"))
            return false
        }
        captureSession = newSession
        captureOutput = output
        captureDelegate = delegate
        scheduleSilentInputFallbackProbe()
        return true
    }

    private static func matchCaptureDevice(for device: AudioInputDevice?) -> AVCaptureDevice? {
        var types: [AVCaptureDevice.DeviceType] = [.microphone, .external]
        if #available(macOS 14.0, *) {
            types.append(.builtInMicrophone)
        }
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .audio, position: .unspecified).devices
        guard let device else { return devices.first }
        if let exact = devices.first(where: { $0.uniqueID == device.uid || $0.localizedName == device.name }) {
            return exact
        }
        let lower = device.name.lowercased()
        let builtInHint = device.isBuiltIn || lower.contains("内置") || lower.contains("built-in") || lower.contains("macbook") || device.uid.lowercased().contains("builtin")
        if builtInHint, let builtIn = devices.first(where: {
            $0.uniqueID == "BuiltInMicrophoneDevice" || $0.localizedName.lowercased().contains("macbook") || $0.localizedName.contains("内置")
        }) {
            return builtIn
        }
        if let fuzzy = devices.first(where: { $0.localizedName.lowercased().contains(lower) || lower.contains($0.localizedName.lowercased()) }) {
            return fuzzy
        }
        return devices.first
    }

    private func cleanupCaptureSession() {
        if let session = captureSession, session.isRunning {
            session.stopRunning()
        }
        captureSession = nil
        captureOutput?.setSampleBufferDelegate(nil, queue: nil)
        captureOutput = nil
        captureDelegate = nil
    }

    /// 自动模式下，当前是非内置设备且仍有内置麦克风可用时，录音开始约 1.2s 仍无信号则自动改用内置。
    private func autoFallbackBuiltInCandidate() -> AudioInputDevice? {
        guard !selectionWasExplicit, !autoFallbackAttempted,
              let active = activeInputDevice, !active.isBuiltIn else { return nil }
        return AudioInputDeviceInfo.allInputDevices().first(where: { $0.isBuiltIn && $0.id != active.id })
    }

    private func scheduleSilentInputFallbackProbe() {
        silenceProbeWorkItem?.cancel()
        silenceProbeWorkItem = nil
        guard simulatedPCM == nil, autoFallbackBuiltInCandidate() != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.queue.async { self?.probeSilentInputAndFallback() }
        }
        silenceProbeWorkItem = work
        queue.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func probeSilentInputAndFallback() {
        guard listening, !finalDelivered, !stopping, let builtIn = autoFallbackBuiltInCandidate() else { return }
        let peak = VoiceSignalTracker.peakWindowRMS(batchPCM, windowBytes: chunkBytes)
        guard peak < VoiceSignalTracker.audibleThreshold else { return }
        autoFallbackAttempted = true
        let previous = activeInputDevice
        emitNotice("输入设备 \(previous?.summary ?? "未知") 未检测到信号（峰值 RMS \(String(format: "%.4f", peak))），已自动改用内置麦克风 \(builtIn.name)（应用内切换，不改系统设置）。")
        cleanupAudio()
        guard prepareAudio(sampleRate: captureSampleRate, channels: captureChannels, forcedDevice: builtIn, isFallback: true) else {
            mode = .none
            closeStreamingSession(sendReset: false)
            return
        }
    }

    private func receivePCM(_ pcm: Data) {
        guard listening, !finalDelivered, !pcm.isEmpty else { return }
        levelCounter += 1
        if levelCounter % 2 == 0 {
            onLevel?(Float(PCMEnergy.rmsNormalized(pcm)))
        }
        switch mode {
        case .batch, .systemSpeech:
            batchPCM.append(pcm)
        case .streaming:
            receiveStreamingPCM(pcm)
        case .none:
            break
        }
    }

    private func scheduleMaxDuration(_ seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard self.listening else { return }
                self.stop()
            }
        }
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = work
        queue.asyncAfter(deadline: .now() + max(1, seconds), execute: work)
    }

    private func cleanupAudio() {
        onLevel?(0)
        silenceProbeWorkItem?.cancel()
        silenceProbeWorkItem = nil
        simulatedWorkItem?.cancel()
        simulatedWorkItem = nil
        simulatedPCM = nil
        simulatedOffset = 0
        simulatedTrailingSilenceChunks = 0
        cleanupCaptureSession()
    }

    /// 用构造好的 16-bit PCM 走完整语音链路（不采集真实麦克风），用于 CLI 端到端自测。
    public func startSimulatedPCM(_ pcm: Data, sampleRate: Int, channels: Int, maxDuration: TimeInterval, speed: Double = 1) {
        queue.async { [weak self] in
            guard let self, !self.listening, !self.stopping, !pcm.isEmpty else { return }
            switch self.transport {
            case .off:
                self.emitError("未配置语音识别（ASR）：请在 设置 → 语音识别（ASR） 选择模式并填写配置，或直接使用文字输入。")
                self.emitState(.unavailable)
            case .systemSpeech(let language):
                if sampleRate != WAVBuilder.sampleRate || channels != WAVBuilder.channels {
                    self.emitError("系统语音识别模拟音频需要 16kHz / 1ch WAV，已降级为文字输入。")
                    self.emitState(.unavailable)
                    return
                }
                self.beginSystemSpeech(language: language, maxDuration: maxDuration, simulatedPCM: pcm)
            case .batchASR(let config):
                self.beginBatch(config: config, maxDuration: maxDuration, simulatedPCM: pcm, sampleRate: sampleRate, channels: channels, speed: speed)
            case .streamingWS(let config):
                self.beginStreaming(config: config, maxDuration: maxDuration, simulatedPCM: pcm, sampleRate: sampleRate, channels: channels, speed: speed)
            }
        }
    }

    // MARK: - 批处理（批量 ASR 整段转写）

    private func beginBatch(
        config: ASRConfig,
        maxDuration: TimeInterval,
        simulatedPCM: Data? = nil,
        sampleRate: Int = WAVBuilder.sampleRate,
        channels: Int = WAVBuilder.channels,
        speed: Double = 1
    ) {
        guard config.isValidBatch else {
            emitError("ASR 配置无效（\(config.baseURL)），已降级为文字输入。请在 设置 → 语音识别（ASR） 检查 Base URL 与模型名称。")
            emitState(.unavailable)
            return
        }
        mode = .batch
        sessionId = UUID()
        finalDelivered = false
        listening = false
        stopping = false
        autoFallbackAttempted = false
        selectionWasExplicit = false
        batchPCM.removeAll(keepingCapacity: true)
        pendingPCM.removeAll(keepingCapacity: true)
        accumulatedText = ""
        if let simulatedPCM {
            listening = true
            emitState(.listening)
            scheduleMaxDuration(maxDuration)
            startSimulatedFeed(simulatedPCM, sampleRate: sampleRate, channels: channels, speed: speed)
            return
        }
        guard prepareAudio(sampleRate: WAVBuilder.sampleRate, channels: WAVBuilder.channels) else {
            mode = .none
            return
        }
        listening = true
        emitState(.listening)
        scheduleMaxDuration(maxDuration)
    }

    private func startSimulatedFeed(_ pcm: Data, sampleRate: Int, channels: Int, speed: Double) {
        simulatedPCM = pcm
        simulatedOffset = 0
        simulatedSpeed = max(0.1, speed)
        simulatedBytesPerSecond = max(1, sampleRate * channels * 2)
        simulatedTrailingSilenceChunks = 0
        feedSimulatedChunk()
    }

    private func feedSimulatedChunk() {
        guard let pcm = simulatedPCM, listening, !finalDelivered, !endSent else {
            simulatedWorkItem = nil
            return
        }
        let chunkSize = max(320, simulatedBytesPerSecond / 10)
        let chunk: Data
        if simulatedOffset < pcm.count {
            let end = min(pcm.count, simulatedOffset + chunkSize)
            chunk = pcm.subdata(in: simulatedOffset..<end)
            simulatedOffset = end
        } else if mode == .batch {
            simulatedWorkItem = nil
            stopBatch()
            return
        } else if mode == .systemSpeech {
            simulatedWorkItem = nil
            stopSystemSpeech()
            return
        } else {
            // 真实麦克风在文件结束后会继续送静音；流式模式补送静音分片让 VAD 正常收尾。
            simulatedTrailingSilenceChunks += 1
            chunk = Data(repeating: 0, count: chunkSize)
            if simulatedTrailingSilenceChunks > 600 { // 最多补 60s 模拟静音，交给 maxDuration 兜底
                simulatedWorkItem = nil
                return
            }
        }
        receivePCM(chunk)
        guard listening, !finalDelivered, !endSent else {
            simulatedWorkItem = nil
            return
        }
        let delay = 0.1 / simulatedSpeed
        let work = DispatchWorkItem { [weak self] in self?.feedSimulatedChunk() }
        simulatedWorkItem?.cancel()
        simulatedWorkItem = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func stopBatch() {
        guard mode == .batch, listening, !finalDelivered else { return }
        listening = false
        stopping = true
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        cleanupAudio()
        emitState(.processing)
        let pcm = batchPCM
        batchPCM = Data()
        // 至少约 0.1s 音频才发请求
        guard pcm.count >= 3200 else {
            fail("没有录到有效语音（时长过短），请重试或使用文字输入。")
            return
        }
        guard VoiceSignalTracker.hasAudibleSignal(pcm, windowBytes: chunkBytes) else {
            fail(silentInputMessage())
            return
        }
        guard VoiceSignalTracker.hasSubstantialSignal(pcm, windowBytes: chunkBytes, bytesPerSecond: Double(WAVBuilder.sampleRate * WAVBuilder.channels * 2)) else {
            fail(shortSpeechMessage())
            return
        }
        let batchConfig: ASRConfig?
        if case .batchASR(let config) = transport {
            batchConfig = config
        } else {
            batchConfig = fallbackConfig
        }
        guard let config = batchConfig, config.isValidBatch else {
            fail("批处理 ASR 回退配置无效，已降级为文字输入。")
            return
        }
        let wav = WAVBuilder.wav(pcm16kMono: pcm)
        let client = ASRClient(config: config)
        let sid = sessionId
        Task.detached { [weak self] in
            do {
                let result = try await client.transcribe(wavData: wav)
                self?.queue.async {
                    guard let self, self.sessionId == sid, !self.finalDelivered else { return }
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        self.fail("ASR 返回空文本，请重试或使用文字输入。")
                    } else {
                        self.finalizeSuccess(text: text)
                    }
                }
            } catch {
                self?.queue.async {
                    guard let self, self.sessionId == sid, !self.finalDelivered else { return }
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.fail(message)
                }
            }
        }
    }

    // MARK: - 可插拔流式 WebSocket ASR

    private func beginStreaming(
        config: StreamingASRConfig,
        maxDuration: TimeInterval,
        simulatedPCM: Data? = nil,
        sampleRate: Int? = nil,
        channels: Int? = nil,
        speed: Double = 1
    ) {
        guard (try? config.validatedURL()) != nil else {
            if fallbackToBatchOnStart(reason: "WebSocket URL 无效", maxDuration: maxDuration) { return }
            emitError("流式 ASR WebSocket URL 无效（\(config.wsURL)），已降级为文字输入。请在 设置 → 语音识别（ASR） 检查 WebSocket URL 或 SKYDIVE_ASR_WS。")
            emitState(.unavailable)
            return
        }
        let newSession: StreamingASRSession
        do {
            newSession = try StreamingASRSession(config: config)
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if fallbackToBatchOnStart(reason: reason, maxDuration: maxDuration) { return }
            emitError(reason)
            emitState(.unavailable)
            return
        }
        mode = .streaming
        sessionId = UUID()
        let sid = sessionId
        finalDelivered = false
        endSent = false
        listening = false
        stopping = false
        autoFallbackAttempted = false
        selectionWasExplicit = false
        accumulatedText = ""
        pendingPCM.removeAll(keepingCapacity: true)
        batchPCM.removeAll(keepingCapacity: true)
        sendQueue.removeAll()
        senderRunning = false
        streamReady = false
        fallbackAttempted = false
        vad?.reset()
        session = newSession
        streamConfig = config

        receiveTask = Task.detached { [weak self, newSession] in
            while !Task.isCancelled {
                do {
                    guard let event = try await newSession.receiveEvent() else { break }
                    self?.queue.async { self?.handleServerEvent(event, session: sid) }
                    if case .final = event { break }
                    if case .error = event { break }
                } catch {
                    self?.queue.async { self?.handleTransportFailure(error, session: sid) }
                    break
                }
            }
        }

        if let simulatedPCM {
            listening = true
            emitState(.listening)
            scheduleMaxDuration(maxDuration)
            startSimulatedFeed(
                simulatedPCM,
                sampleRate: sampleRate ?? config.sampleRate,
                channels: channels ?? config.channels,
                speed: speed
            )
        } else {
            guard prepareAudio(sampleRate: config.sampleRate, channels: config.channels) else {
                mode = .none
                closeStreamingSession(sendReset: false)
                return
            }
            listening = true
            emitState(.listening)
            scheduleMaxDuration(maxDuration)
        }
        let readyTimeout = DispatchWorkItem { [weak self] in
            self?.queue.async {
                guard let self, self.sessionId == sid, self.mode == .streaming, !self.streamReady, !self.finalDelivered else { return }
                self.handleStreamingFailure(reason: "未收到 ready 事件")
            }
        }
        readyTimeoutWorkItem?.cancel()
        readyTimeoutWorkItem = readyTimeout
        queue.asyncAfter(deadline: .now() + max(3, min(config.timeoutSeconds, 8)), execute: readyTimeout)
    }

    /// 启动阶段流式端点配置无效/无法建会话时直接改用批量 ASR 处理（保持同一麦克风采集）。
    private func fallbackToBatchOnStart(reason: String, maxDuration: TimeInterval) -> Bool {
        guard let fb = fallbackConfig, fb.isValidBatch else { return false }
        fallbackAttempted = true
        mode = .batch
        emitNotice("流式 ASR 不可用（\(reason)），已回退批量 ASR。")
        beginBatch(config: fb, maxDuration: maxDuration)
        return true
    }

    private func receiveStreamingPCM(_ pcm: Data) {
        guard mode == .streaming, listening, !endSent else { return }
        // 同时缓存原始 PCM，流式端点不可达/失败时回退批量整段转写。
        batchPCM.append(pcm)
        pendingPCM.append(pcm)
        guard streamReady else { return }
        flushStreamingPending()
    }

    /// 收到 ready 后按 100ms 分块连续上传音频并运行能量 VAD。
    private func flushStreamingPending() {
        guard mode == .streaming, let config = streamConfig, streamReady, listening, !endSent else { return }
        while pendingPCM.count >= chunkBytes {
            let chunk = Data(pendingPCM.prefix(chunkBytes))
            pendingPCM.removeFirst(chunkBytes)
            enqueueSend(StreamingASRProtocol.audioMessage(pcm: chunk))
            let rms = PCMEnergy.rmsNormalized(chunk)
            let chunkDuration = Double(chunk.count / max(1, config.channels * 2)) / Double(config.sampleRate)
            if var state = vad {
                let shouldEnd = state.ingest(rms: rms, chunkDuration: chunkDuration)
                vad = state
                if shouldEnd && !endSent {
                    beginStreamingEnd(reason: "静音停顿自动结束")
                    return
                }
            }
        }
    }

    private func enqueueSend(_ text: String) {
        guard !(endSent && text != StreamingASRProtocol.endMessage) else { return }
        sendQueue.append(text)
        pumpSender()
    }

    private func pumpSender() {
        guard !senderRunning, let activeSession = session else { return }
        senderRunning = true
        let sid = sessionId
        sendTask = Task.detached { [weak self] in
            while !Task.isCancelled {
                let next: String? = self?.queue.sync { () -> String? in
                    guard let self, self.sessionId == sid, self.session != nil, !self.sendQueue.isEmpty else { return nil }
                    return self.sendQueue.removeFirst()
                }
                guard let message = next else { break }
                do {
                    try await activeSession.send(text: message)
                } catch {
                    self?.queue.async { self?.handleTransportFailure(error, session: sid) }
                    break
                }
            }
            self?.queue.async {
                guard let self else { return }
                self.senderRunning = false
                if self.sessionId == sid, self.session != nil, !self.sendQueue.isEmpty, self.listening || self.stopping {
                    self.pumpSender()
                }
            }
        }
    }

    private func beginStreamingEnd(reason: String) {
        guard mode == .streaming, listening, !endSent else { return }
        // 全程几乎没有信号（常见于默认输入设备是蓝牙耳机但麦克风无输入）：直接报错，避免静音送 ASR 后回退幻觉出“我.”。
        let bytesPerSecond = Double((streamConfig?.sampleRate ?? StreamingASRConfig.defaultSampleRate) * (streamConfig?.channels ?? StreamingASRConfig.defaultChannels) * 2)
        guard VoiceSignalTracker.hasAudibleSignal(batchPCM, windowBytes: chunkBytes) else {
            fail(silentInputMessage())
            return
        }
        guard VoiceSignalTracker.hasSubstantialSignal(batchPCM, windowBytes: chunkBytes, bytesPerSecond: bytesPerSecond) else {
            fail(shortSpeechMessage())
            return
        }
        listening = false
        stopping = true
        endSent = true
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        cleanupAudio()
        if pendingPCM.count >= 320 {
            sendQueue.append(StreamingASRProtocol.audioMessage(pcm: pendingPCM))
        }
        pendingPCM.removeAll(keepingCapacity: true)
        sendQueue.append(StreamingASRProtocol.endMessage)
        pumpSender()
        emitState(.processing)

        let sid = sessionId
        let timeout = DispatchWorkItem { [weak self] in
            self?.queue.async {
                guard let self, self.sessionId == sid, self.stopping, !self.finalDelivered else { return }
                if !self.accumulatedText.isEmpty {
                    self.finalizeSuccess(text: self.accumulatedText)
                } else {
                    let seconds = Int(self.streamConfig?.timeoutSeconds ?? 10)
                    self.handleStreamingFailure(reason: "等待 final 超时（\(seconds)s）")
                }
            }
        }
        stopTimeoutWorkItem?.cancel()
        stopTimeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + max(3, streamConfig?.timeoutSeconds ?? 10), execute: timeout)
    }

    private func handleServerEvent(_ event: StreamingASREvent, session sid: UUID) {
        guard sid == sessionId, !finalDelivered else { return }
        switch event {
        case .ready:
            readyTimeoutWorkItem?.cancel()
            readyTimeoutWorkItem = nil
            streamReady = true
            flushStreamingPending()
        case .partial(let text, _):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                // 服务端原生累计文本无标点；兼容累计/分段两种 partial，多轮拼接到同一段文本。
                let merged = TranscriptMerger.mergePartial(existing: accumulatedText, new: trimmed)
                accumulatedText = merged
                emitPartial(merged)
            }
        case .final(let text, _):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalText = trimmed.isEmpty
                ? accumulatedText
                : TranscriptMerger.mergePartial(existing: accumulatedText, new: trimmed)
            if finalText.isEmpty {
                // 服务端明确返回空结果（常见于静音/噪声/没说话）：不再回退，避免回退服务幻觉出「我.」「I am.」。
                fail(emptyResultMessage())
            } else {
                accumulatedText = finalText
                finalizeSuccess(text: finalText)
            }
        case .error(let message):
            handleStreamingFailure(reason: "服务端错误：\(message)")
        case .unknown:
            break
        }
    }

    private func handleTransportFailure(_ error: Error, session sid: UUID) {
        guard sid == sessionId, !finalDelivered else { return }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        handleStreamingFailure(reason: message)
    }

    /// 流式失败：有缓存 PCM 且批量回退可用时自动切换；否则中文报错并降级文字输入。
    /// 仍在采集时保持麦克风不中断，切到 batch 模式继续收集，等用户停止/超时后整段转写。
    private func handleStreamingFailure(reason: String) {
        guard mode == .streaming, !finalDelivered else { return }
        readyTimeoutWorkItem?.cancel()
        readyTimeoutWorkItem = nil
        streamReady = false
        let wasListening = listening
        let canFallback = !fallbackAttempted && fallbackConfig != nil && batchPCM.count >= 3200
        if canFallback, let fb = fallbackConfig {
            fallbackAttempted = true
            closeStreamingSession(sendReset: false)
            sendQueue.removeAll()
            sendTask?.cancel()
            sendTask = nil
            senderRunning = false
            streamConfig = nil
            pendingPCM.removeAll(keepingCapacity: true)
            emitNotice("流式 ASR 不可用（\(reason)），已回退批量 ASR。")
            if wasListening {
                mode = .batch
                endSent = false
                stopping = false
                listening = true
                _ = fb
                return
            }
            mode = .batch
            cleanupAudio()
            emitState(.processing)
            transcribeFallbackBatch(sid: sessionId, streamReason: reason)
            return
        }
        if fallbackConfig != nil && !fallbackAttempted {
            fail("流式 ASR 不可用（\(reason)），没有足够音频回退批量 ASR，已降级为文字输入。")
        } else if fallbackConfig != nil {
            fail("流式 ASR 无法完成（\(reason)），且批量 ASR 回退不可用，已降级为文字输入。")
        } else {
            fail("流式 ASR 不可用（\(reason)），已降级为文字输入。")
        }
    }

    private func transcribeFallbackBatch(sid: UUID, streamReason: String) {
        guard let config = fallbackConfig, config.isValidBatch else {
            fail("流式 ASR 不可用（\(streamReason)），批量 ASR 回退配置无效，已降级为文字输入。")
            return
        }
        let pcm = batchPCM
        batchPCM = Data()
        guard pcm.count >= 3200 else {
            fail("流式 ASR 不可用（\(streamReason)），没有足够音频回退批量 ASR，已降级为文字输入。")
            return
        }
        guard VoiceSignalTracker.hasAudibleSignal(pcm, windowBytes: chunkBytes) else {
            fail(silentInputMessage())
            return
        }
        guard VoiceSignalTracker.hasSubstantialSignal(pcm, windowBytes: chunkBytes, bytesPerSecond: Double(WAVBuilder.sampleRate * WAVBuilder.channels * 2)) else {
            fail(shortSpeechMessage())
            return
        }
        let wav = WAVBuilder.wav(pcm16kMono: pcm)
        let client = ASRClient(config: config)
        Task.detached { [weak self] in
            do {
                let result = try await client.transcribe(wavData: wav)
                self?.queue.async {
                    guard let self, self.sessionId == sid, !self.finalDelivered else { return }
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        self.fail("流式 ASR 不可用（\(streamReason)），回退批量 ASR 返回空文本，已降级为文字输入。")
                    } else {
                        self.finalizeSuccess(text: text)
                    }
                }
            } catch {
                self?.queue.async {
                    guard let self, self.sessionId == sid, !self.finalDelivered else { return }
                    let fallbackMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.fail("流式 ASR 不可用（\(streamReason)），回退批量 ASR 也失败（\(fallbackMessage)），已降级为文字输入。")
                }
            }
        }
    }

    private func stopSystemSpeech() {
        guard mode == .systemSpeech, listening, !finalDelivered else { return }
        listening = false
        stopping = true
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        cleanupAudio()
        emitState(.processing)
        let pcm = batchPCM
        batchPCM = Data()
        guard pcm.count >= 3200 else {
            fail("没有录到有效语音（时长过短），请重试或使用文字输入。")
            return
        }
        guard VoiceSignalTracker.hasAudibleSignal(pcm, windowBytes: chunkBytes) else {
            fail(silentInputMessage())
            return
        }
        guard VoiceSignalTracker.hasSubstantialSignal(pcm, windowBytes: chunkBytes, bytesPerSecond: Double(WAVBuilder.sampleRate * WAVBuilder.channels * 2)) else {
            fail(shortSpeechMessage())
            return
        }
        let sid = sessionId
        let language = systemSpeechLanguage ?? "zh-CN"
        let timeout = systemSpeechTimeout
        let transcriber = systemSpeechTranscriber ?? { pcmData, lang in
            try await SystemSpeechRecognizer.transcribe(pcm16kMono: pcmData, language: lang, timeout: max(10, timeout))
        }
        Task.detached { [weak self] in
            do {
                let text = try await transcriber(pcm, language)
                self?.queue.async {
                    guard let self, self.sessionId == sid, !self.finalDelivered else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        self.fail("系统语音识别没有返回文本，请重试或使用文字输入。")
                    } else {
                        self.finalizeSuccess(text: trimmed)
                    }
                }
            } catch {
                self?.queue.async {
                    guard let self, self.sessionId == sid, !self.finalDelivered else { return }
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.fail(message)
                }
            }
        }
    }

    // MARK: - 停止/取消/收尾

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            switch self.mode {
            case .batch:
                self.stopBatch()
            case .systemSpeech:
                self.stopSystemSpeech()
            case .streaming:
                if self.listening {
                    self.beginStreamingEnd(reason: "用户停止")
                } else if self.stopping && !self.finalDelivered {
                    self.emitState(.processing)
                }
            case .none:
                break
            }
        }
    }

    public func cancel() {
        queue.async { [weak self] in
            guard let self else { return }
            self.sessionId = UUID()
            self.listening = false
            self.stopping = false
            self.permissionRequestInFlight = false
            self.finalDelivered = true
            self.maxDurationWorkItem?.cancel()
            self.maxDurationWorkItem = nil
            self.readyTimeoutWorkItem?.cancel()
            self.readyTimeoutWorkItem = nil
            self.stopTimeoutWorkItem?.cancel()
            self.stopTimeoutWorkItem = nil
            self.streamReady = false
            self.fallbackAttempted = false
            self.cleanupAudio()
            self.pendingPCM.removeAll(keepingCapacity: true)
            self.batchPCM.removeAll(keepingCapacity: true)
            self.sendQueue.removeAll()
            self.sendTask?.cancel()
            self.senderRunning = false
            self.closeStreamingSession(sendReset: self.mode == .streaming)
            self.mode = .none
            self.emitState(.idle)
        }
    }

    private func finalizeSuccess(text: String) {
        guard !finalDelivered else { return }
        finalDelivered = true
        listening = false
        stopping = false
        endSent = false
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        readyTimeoutWorkItem?.cancel()
        readyTimeoutWorkItem = nil
        stopTimeoutWorkItem?.cancel()
        stopTimeoutWorkItem = nil
        streamReady = false
        cleanupAudio()
        closeStreamingSession(sendReset: false)
        pendingPCM.removeAll(keepingCapacity: true)
        batchPCM.removeAll(keepingCapacity: true)
        mode = .none
        emitState(.idle)
        emitFinal(text)
    }

    private func fail(_ message: String) {
        guard !finalDelivered else { return }
        finalDelivered = true
        listening = false
        stopping = false
        endSent = false
        maxDurationWorkItem?.cancel()
        maxDurationWorkItem = nil
        readyTimeoutWorkItem?.cancel()
        readyTimeoutWorkItem = nil
        stopTimeoutWorkItem?.cancel()
        stopTimeoutWorkItem = nil
        streamReady = false
        cleanupAudio()
        pendingPCM.removeAll(keepingCapacity: true)
        batchPCM.removeAll(keepingCapacity: true)
        sendQueue.removeAll()
        sendTask?.cancel()
        senderRunning = false
        closeStreamingSession(sendReset: mode == .streaming)
        mode = .none
        emitError(message)
        emitState(.unavailable)
    }

    private func closeStreamingSession(sendReset: Bool) {
        let active = session
        session = nil
        receiveTask?.cancel()
        receiveTask = nil
        sendTask?.cancel()
        sendTask = nil
        guard let active else { return }
        if sendReset {
            Task.detached {
                try? await active.sendReset()
                try? await Task.sleep(nanoseconds: 60_000_000)
                active.close()
            }
        } else {
            active.close()
        }
    }

    private func silentInputMessage() -> String {
        let device = activeInputDevice ?? AudioInputDeviceInfo.defaultInputDeviceInfo()
        let name = device?.summary ?? AudioInputDeviceInfo.defaultInputSummary()
        let hasBuiltIn = AudioInputDeviceInfo.allInputDevices().contains(where: { $0.isBuiltIn })
        if device?.isBuiltIn == true {
            return "没有检测到麦克风声音（当前输入设备：\(name)）。请确认麦克风未被遮挡或静音，靠近麦克风重试。本次未发送任何内容。"
        }
        if selectionWasExplicit {
            return "没有检测到麦克风声音（当前输入设备：\(name)，由 SKYDIVE_AUDIO_INPUT 显式指定）。请检查该设备是否有声，或改回自动（优先内置麦克风）。本次未发送任何内容。"
        }
        if device?.isBluetooth == true {
            if hasBuiltIn {
                return "没有检测到麦克风声音（当前输入设备：\(name)，蓝牙），内置麦克风也未能采集到声音。请确认内置麦克风可用后重试。本次未发送任何内容。"
            }
            return "没有检测到麦克风声音（当前输入设备：\(name)，蓝牙），且系统里没有可用的内置麦克风。请连接或启用内置麦克风后重试。本次未发送任何内容。"
        }
        return "没有检测到麦克风声音（当前输入设备：\(name)）。请确认设备未静音，或设置 SKYDIVE_AUDIO_INPUT=内置 后重试。本次未发送任何内容。"
    }

    private func shortSpeechMessage() -> String {
        let device = activeInputDevice ?? AudioInputDeviceInfo.defaultInputDeviceInfo()
        let name = device?.summary ?? "未知设备"
        return "只检测到极短的声音（当前输入设备：\(name)），可能是噪声或误触，已取消发送。请完整说出指令后重试，或使用文字输入。"
    }

    private func emptyResultMessage() -> String {
        let device = activeInputDevice ?? AudioInputDeviceInfo.defaultInputDeviceInfo()
        let name = device?.summary ?? "未知设备"
        return "没有识别到有效语音（流式 ASR 返回空结果，当前输入设备：\(name)），本次未发送。请靠近麦克风重试，或使用文字输入。"
    }

    // 回调在语音控制队列/后台上下文触发；UI 侧自行切回主线程。
    private func emitPartial(_ text: String) {
        onPartial?(text)
    }

    private func emitFinal(_ text: String) {
        onFinal?(text)
    }

    private func emitError(_ message: String) {
        onError?(message)
    }

    private func emitState(_ state: VoiceEngineState) {
        onStateChange?(state)
    }

    private func emitNotice(_ message: String) {
        onNotice?(message)
    }
}

private extension ASRConfig {
    var isValidBatch: Bool {
        (try? validateBaseURL()) != nil && transcriptionURL != nil
    }
}


/// 用系统 AVCapture 采集麦克风（不改系统默认输入、不依赖 AVAudioEngine 输出节点）。
final class AudioCaptureDelegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let onPCM: (Data) -> Void

    init(onPCM: @escaping (Data) -> Void) {
        self.onPCM = onPCM
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        var abl = AudioBufferList()
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &abl,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }
        var pcm = Data()
        let buffers = UnsafeMutableAudioBufferListPointer(&abl)
        for buffer in buffers {
            guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            pcm.append(data.assumingMemoryBound(to: UInt8.self), count: Int(buffer.mDataByteSize))
        }
        guard !pcm.isEmpty else { return }
        onPCM(pcm)
    }
}
