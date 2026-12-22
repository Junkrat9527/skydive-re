import Foundation
import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// 录制视频输出规格（纯逻辑，可离线断言）。
public struct RecordingVideoSpec: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let codec: RecordingCodec
    public let bitRate: Int
    public let framesPerSecond: Int
    public let quality: Double

    public init(width: Int, height: Int, codec: RecordingCodec, bitRate: Int, framesPerSecond: Int, quality: Double) {
        self.width = max(2, width - (width % 2))
        self.height = max(2, height - (height % 2))
        self.codec = codec
        self.bitRate = max(100_000, bitRate)
        self.framesPerSecond = max(1, min(60, framesPerSecond))
        self.quality = max(0.1, min(1.0, quality))
    }

    public var fileExtension: String { codec.fileExtension }
    public var fileType: AVFileType { .mov }

    public var avCodecType: AVVideoCodecType {
        switch codec {
        case .h264: return .h264
        case .hevc: return .hevc
        }
    }

    public var outputSettings: [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoMaxKeyFrameIntervalKey: framesPerSecond * 2
        ]
        switch codec {
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        case .hevc:
            // HEVC 使用系统默认 Main profile；不设置 H.264 专属 profile level 常量。
            break
        }
        return [
            AVVideoCodecKey: avCodecType,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression
        ]
    }

    /// 按显示器原生像素与分辨率档位计算偶数宽高（保持宽高比，按最长边缩放）。
    public static func dimensions(nativeWidth: Int, nativeHeight: Int, resolution: RecordingResolution) -> (width: Int, height: Int) {
        let safeWidth = max(2, nativeWidth)
        let safeHeight = max(2, nativeHeight)
        let target = resolution.targetLongEdge
        let rawWidth: Double
        let rawHeight: Double
        if target > 0 {
            let longEdge = Double(max(safeWidth, safeHeight))
            let scale = Double(target) / longEdge
            rawWidth = Double(safeWidth) * scale
            rawHeight = Double(safeHeight) * scale
        } else {
            rawWidth = Double(safeWidth)
            rawHeight = Double(safeHeight)
        }
        let evenWidth = max(2, Int(rawWidth.rounded()) & ~1)
        let evenHeight = max(2, Int(rawHeight.rounded()) & ~1)
        return (evenWidth, evenHeight)
    }

    /// 码率按像素数、质量线性缩放；HEVC 约比 H.264 省 25%。
    public static func bitRate(quality: Double, width: Int, height: Int, codec: RecordingCodec) -> Int {
        let pixels = Double(max(2, width) * max(2, height))
        let base = 1_500_000.0 * (pixels / (1280.0 * 720.0)) * (quality / 0.75)
        let adjusted = codec == .hevc ? base * 0.75 : base
        return Int(max(300_000, min(30_000_000, adjusted)))
    }
}

/// 录制路径与分片规划的纯逻辑（可离线自测）。
public struct RecordingPlan: Equatable, Sendable {
    public let rootDirectory: String
    public let sessionName: String
    public let startedAt: Date
    public let framesPerSecond: Int
    public let quality: Double
    public let resolution: RecordingResolution
    public let codec: RecordingCodec
    public let audioMode: RecordingAudioMode
    public let micGain: Double
    public let systemGain: Double
    public let mixToSingleTrack: Bool
    public let outputWidth: Int
    public let outputHeight: Int

    public init(
        rootDirectory: String,
        startedAt: Date = Date(),
        framesPerSecond: Int = 15,
        quality: Double = 0.75,
        resolution: RecordingResolution = .p720,
        codec: RecordingCodec = .h264,
        audioMode: RecordingAudioMode = .none,
        micGain: Double = 1.0,
        systemGain: Double = 1.0,
        mixToSingleTrack: Bool = true,
        nativePixelWidth: Int = 1920,
        nativePixelHeight: Int = 1080
    ) {
        self.rootDirectory = rootDirectory
        self.framesPerSecond = max(1, min(60, framesPerSecond))
        self.quality = max(0.1, min(1.0, quality))
        self.resolution = resolution
        self.codec = codec
        self.audioMode = audioMode
        self.micGain = AudioMixerConfiguration.clampGain(micGain)
        self.systemGain = AudioMixerConfiguration.clampGain(systemGain)
        self.mixToSingleTrack = mixToSingleTrack
        let dims = RecordingVideoSpec.dimensions(
            nativeWidth: nativePixelWidth,
            nativeHeight: nativePixelHeight,
            resolution: resolution
        )
        self.outputWidth = dims.width
        self.outputHeight = dims.height
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        self.sessionName = "task-\(formatter.string(from: startedAt))"
        self.startedAt = startedAt
    }

    public init(
        settings: SkydiveRESettings,
        startedAt: Date = Date(),
        nativePixelWidth: Int = 1920,
        nativePixelHeight: Int = 1080
    ) {
        self.init(
            rootDirectory: settings.recordingsDirectory,
            startedAt: startedAt,
            framesPerSecond: settings.recordFPS,
            quality: settings.recordQuality,
            resolution: settings.recordingResolution,
            codec: settings.recordingCodec,
            audioMode: settings.recordingAudioMode,
            micGain: settings.recordingMicGain,
            systemGain: settings.recordingSystemGain,
            mixToSingleTrack: settings.recordingMixToSingleTrack,
            nativePixelWidth: nativePixelWidth,
            nativePixelHeight: nativePixelHeight
        )
    }

    public var frameInterval: TimeInterval {
        1.0 / Double(framesPerSecond)
    }

    public var videoBitRate: Int {
        RecordingVideoSpec.bitRate(
            quality: quality,
            width: outputWidth,
            height: outputHeight,
            codec: codec
        )
    }

    public var videoSpec: RecordingVideoSpec {
        RecordingVideoSpec(
            width: outputWidth,
            height: outputHeight,
            codec: codec,
            bitRate: videoBitRate,
            framesPerSecond: framesPerSecond,
            quality: quality
        )
    }

    public var videoOutputSettings: [String: Any] {
        videoSpec.outputSettings
    }

    public var sessionDirectory: URL {
        URL(fileURLWithPath: rootDirectory).appendingPathComponent(sessionName, isDirectory: true)
    }

    public func videoURL(segment: Int) -> URL {
        sessionDirectory.appendingPathComponent(String(format: "recording-%03d.%@", segment, codec.fileExtension))
    }

    /// 兼容旧的分轨麦克风文件名（当前实现把音频合并进视频 .mov 的 AAC 音轨；保留供旧调用与测试）。
    public func audioURL(segment: Int) -> URL {
        sessionDirectory.appendingPathComponent(String(format: "microphone-%03d.m4a", segment))
    }

    public var audioSummary: String {
        var parts: [String] = []
        parts.append("编码=\(codec.displayName)")
        parts.append("分辨率=\(outputWidth)x\(outputHeight)")
        parts.append("FPS=\(framesPerSecond)")
        parts.append("码率≈\(videoBitRate / 1000)kbps")
        parts.append("音频=\(audioMode.rawValue)")
        if audioMode != .none {
            parts.append("增益 mic=\(String(format: "%.2f", micGain)) system=\(String(format: "%.2f", systemGain))")
            if audioMode == .both {
                parts.append(mixToSingleTrack ? "混音=单音轨" : "混音=双音轨")
            }
        }
        return parts.joined(separator: "，")
    }

    public static func shouldRotate(startedAt: Date, now: Date, rotationMinutes: Int) -> Bool {
        guard rotationMinutes > 0 else { return false }
        return now.timeIntervalSince(startedAt) >= Double(rotationMinutes * 60)
    }

    public static func trailingDelay(trailingSeconds: Int) -> TimeInterval {
        TimeInterval(max(0, min(30, trailingSeconds)))
    }
}

/// 单个音频写入管线：一个 AudioMixer → 一个 AAC AVAssetWriterInput。
private final class RecordingAudioPipeline {
    let mixer: AudioMixer
    let input: AVAssetWriterInput
    let name: String
    var appendedAny = false

    init(mixer: AudioMixer, input: AVAssetWriterInput, name: String) {
        self.mixer = mixer
        self.input = input
        self.name = name
    }
}

/// 任务录制器：SCStream 同时输出视频帧与可选系统音频；麦克风另路 AVAudioEngine 采集；
/// 经 AudioMixer 混成 48kHz stereo Float32 后由 AVAssetWriter 编码为 AAC 音轨（默认单音轨）；
/// 视频支持 H.264/HEVC、分辨率档位、FPS/质量/码率、按分钟分片与 trailing 续录；
/// SCStream 不可用时回退定时抓帧（此时仅保留视频与可用的麦克风音频）。受 TCC 权限约束。
public final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.recorder")
    private var plan: RecordingPlan?
    private var settings: SkydiveRESettings?
    private var timer: DispatchSourceTimer?
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioPipelines: [RecordingAudioPipeline] = []
    private var audioDrainTimer: DispatchSourceTimer?
    private var segmentIndex = 0
    private var segmentStartedAt = Date()
    private var sessionStartedAt = Date()
    private var isRecording = false
    private var capturing = false
    private var micEngine: AVAudioEngine?
    private var microphoneAvailable = false
    private var pendingStop: DispatchWorkItem?
    private var captureStream: SCStream?
    private var streamActive = false
    private var systemAudioChunkErrors = 0
    private var videoTimestampOrigin: CMTime?
    private let screenCapturePermissionProvider: () -> Bool
    public var onLog: ((String) -> Void)?

    public init(screenCapturePermissionProvider: @escaping () -> Bool = { ScreenCaptureService.preflightPermission() }) {
        self.screenCapturePermissionProvider = screenCapturePermissionProvider
        super.init()
    }

    public var recording: Bool {
        queue.sync { isRecording }
    }

    public var currentDirectory: URL? {
        queue.sync { plan?.sessionDirectory }
    }

    @discardableResult
    public func start(settings: SkydiveRESettings) -> URL? {
        guard settings.saveTaskRecordings else { return nil }
        // 任务录制不能自动触发屏幕录制 TCC：未授权时直接跳过本次录制，并给出应用内日志说明。
        guard screenCapturePermissionProvider() else {
            onLog?("屏幕录制未授权：跳过本次录制（不会触发系统权限弹窗）；请到权限引导手动开启后重试")
            return nil
        }
        return queue.sync {
            guard !isRecording else { return plan?.sessionDirectory }
            self.settings = settings
            let display = ScreenCaptureService.resolveDisplay()
            let nativeWidth = display?.pixelWidth ?? 1920
            let nativeHeight = display?.pixelHeight ?? 1080
            let plan = RecordingPlan(
                settings: settings,
                nativePixelWidth: nativeWidth,
                nativePixelHeight: nativeHeight
            )
            self.plan = plan
            do {
                try FileManager.default.createDirectory(at: plan.sessionDirectory, withIntermediateDirectories: true)
            } catch {
                onLog?("录制目录创建失败: \(error.localizedDescription)")
                self.plan = nil
                return nil
            }
            segmentIndex = 0
            let now = Date()
            segmentStartedAt = now
            sessionStartedAt = now
            isRecording = true
            systemAudioChunkErrors = 0
            microphoneAvailable = false
            if plan.audioMode.includesMicrophone {
                startMicrophoneLocked(plan: plan)
            }
            startVideoSegmentIfNeeded()
            // 优先使用公开 SCStream 实时帧流（按设置 FPS/分辨率，可选系统音频）；不可用时回退 SCScreenshot 定时抓帧。
            startSCStream(plan: plan) { [weak self] ok in
                guard let self else { return }
                self.queue.async {
                    guard self.isRecording, !ok else { return }
                    guard self.screenCapturePermissionProvider() else {
                        self.onLog?("屏幕录制权限在录制启动期间不可用，跳过定时抓帧回退（不触发系统弹窗）")
                        return
                    }
                    self.disableSystemAudioLocked()
                    self.startScreenshotTimerLocked(plan: plan)
                }
            }
            onLog?("开始录制到 \(plan.sessionDirectory.path)（\(plan.audioSummary)，SCStream 优先）")
            return plan.sessionDirectory
        }
    }

    /// 任务结束后继续录 trailing 秒再收尾。
    public func stopAfterTask(trailingSeconds: Int? = nil) {
        let delay = RecordingPlan.trailingDelay(trailingSeconds: trailingSeconds ?? settings?.recordingTrailingSeconds ?? 0)
        queue.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.pendingStop?.cancel()
            if delay <= 0 {
                self.finishLocked()
                return
            }
            let work = DispatchWorkItem { [weak self] in self?.finishLocked() }
            self.pendingStop = work
            self.queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    public func stopNow() {
        queue.sync {
            pendingStop?.cancel()
            pendingStop = nil
            if isRecording { finishLocked() }
        }
    }

    private func startScreenshotTimerLocked(plan: RecordingPlan) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.2, repeating: plan.frameInterval, leeway: .milliseconds(8))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    private func startSCStream(plan: RecordingPlan, completion: @escaping (Bool) -> Void) {
        Task.detached { [weak self] in
            guard let self else { return }
            guard self.screenCapturePermissionProvider() else {
                self.onLog?("屏幕录制未授权：跳过 SCStream（不会触发系统权限弹窗）")
                completion(false)
                return
            }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let first = content.displays.first else {
                    self.onLog?("SCStream 跳过：没有可用显示器")
                    completion(false)
                    return
                }
                let selectedID = ScreenCaptureService.resolveDisplay()?.displayID
                let display = content.displays.first(where: { $0.displayID == selectedID }) ?? first
                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let config = SCStreamConfiguration()
                let spec = plan.videoSpec
                config.width = spec.width
                config.height = spec.height
                config.minimumFrameInterval = CMTime(seconds: plan.frameInterval, preferredTimescale: 600)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.queueDepth = 5
                let wantsSystemAudio = plan.audioMode.includesSystem
                config.capturesAudio = wantsSystemAudio
                // 默认排除本进程音频，避免录制提示音/界面音效自循环。
                config.excludesCurrentProcessAudio = true
                if wantsSystemAudio {
                    config.sampleRate = 48000
                    config.channelCount = 2
                }
                config.showsCursor = self.settings?.compositeVideoCursor ?? true
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
                if wantsSystemAudio {
                    do {
                        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.queue)
                    } catch {
                        self.onLog?("系统音频输出添加失败，继续仅录制视频/麦克风：\(error.localizedDescription)")
                        self.queue.async { self.disableSystemAudioLocked() }
                    }
                }
                try await stream.startCapture()
                let stillRecording = self.queue.sync { () -> Bool in
                    guard self.isRecording else { return false }
                    self.captureStream = stream
                    self.streamActive = true
                    return true
                }
                if !stillRecording {
                    try? await stream.stopCapture()
                    completion(false)
                    return
                }
                self.onLog?("SCStream 实时录制已启动（\(spec.width)x\(spec.height) \(spec.codec.displayName) \(plan.framesPerSecond)fps，系统音频=\(wantsSystemAudio ? "开" : "关")）")
                completion(true)
            } catch {
                self.onLog?("SCStream 不可用，回退定时抓帧：\(error.localizedDescription)")
                completion(false)
            }
        }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio {
            guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
            guard let chunk = AudioPCMChunkAdapter.from(sampleBuffer: sampleBuffer) else {
                queue.async { [weak self] in
                    guard let self, self.isRecording else { return }
                    self.systemAudioChunkErrors += 1
                    if self.systemAudioChunkErrors == 1 {
                        self.onLog?("系统音频样本格式无法转换，跳过该块（仅记录首次）")
                    }
                }
                return
            }
            queue.async { [weak self] in
                guard let self, self.isRecording, self.streamActive,
                      let plan = self.plan, plan.audioMode.includesSystem else { return }
                self.ingestAudioLocked(chunk, source: .system)
            }
            return
        }
        guard type == .screen, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let originalPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        queue.async { [weak self] in
            guard let self, self.isRecording, self.streamActive,
                  let writer = self.writer, writer.status == .writing,
                  let input = self.writerInput, input.isReadyForMoreMediaData else { return }
            let fallbackDuration = CMTime(seconds: self.plan?.frameInterval ?? (1.0 / 15.0), preferredTimescale: 600)
            var origin = self.videoTimestampOrigin
            if origin == nil, originalPTS.isValid {
                origin = originalPTS
                self.videoTimestampOrigin = originalPTS
            }
            let buffer: CMSampleBuffer
            if let origin, let retimed = self.retimedVideoSampleBuffer(sampleBuffer, origin: origin, fallbackDuration: fallbackDuration) {
                buffer = retimed
            } else {
                buffer = sampleBuffer
            }
            if !input.append(buffer) {
                // 丢弃坏帧不终止录制
            }
        }
    }

    /// 视频 PTS 归零到分段起点，避免 SCStream 主机时钟 PTS 与音频（从 0 开始）错位。
    private func retimedVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer, origin: CMTime, fallbackDuration: CMTime) -> CMSampleBuffer? {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return nil }
        let retimedPTS = CMTimeSubtract(pts, origin)
        var duration = CMSampleBufferGetDuration(sampleBuffer)
        if !duration.isValid || !duration.seconds.isFinite || duration.seconds <= 0 {
            duration = fallbackDuration
        }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: retimedPTS, decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &out
        )
        return status == noErr ? out : nil
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.streamActive = false
            self.captureStream = nil
            self.disableSystemAudioLocked()
            if let plan = self.plan, self.timer == nil {
                self.startScreenshotTimerLocked(plan: plan)
            }
            self.onLog?("SCStream 停止：\(error.localizedDescription)")
        }
    }

    private func tick() {
        guard isRecording, !capturing, !streamActive else { return }
        if let settings, let plan, settings.splitLongRecordings,
           RecordingPlan.shouldRotate(startedAt: segmentStartedAt, now: Date(), rotationMinutes: settings.recordingRotationMinutes) {
            rotateLocked()
        }
        capturing = true
        queue.async { [weak self] in
            guard let self else { return }
            let full = ScreenCaptureService.captureFullCGImageSync(timeout: 2)
            self.queue.async {
                self.capturing = false
                guard self.isRecording, let full else { return }
                self.appendLocked(image: full.image)
            }
        }
    }

    private func startVideoSegmentIfNeeded() {
        guard let plan else { return }
        let spec = plan.videoSpec
        let url = plan.videoURL(segment: segmentIndex)
        try? FileManager.default.removeItem(at: url)
        guard let newWriter = try? AVAssetWriter(outputURL: url, fileType: spec.fileType) else {
            onLog?("创建视频 writer 失败: \(url.lastPathComponent)")
            return
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: spec.outputSettings)
        input.expectsMediaDataInRealTime = true
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: spec.width,
            kCVPixelBufferHeightKey as String: spec.height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        guard newWriter.canAdd(input) else {
            onLog?("视频输入无法添加到 writer")
            return
        }
        newWriter.add(input)

        // 音频输入必须在 startWriting 之前添加；按模式决定单音轨混音或双独立音轨。
        var pipelines: [RecordingAudioPipeline] = []
        var activeSources = plan.audioMode.sources
        if !microphoneAvailable {
            activeSources.remove(.microphone)
        }
        if !activeSources.isEmpty {
            if plan.mixToSingleTrack || activeSources.count <= 1 {
                if let pipeline = makeAudioPipeline(writer: newWriter, sources: activeSources, plan: plan, name: plan.audioMode.rawValue) {
                    pipelines.append(pipeline)
                }
            } else {
                for source in [AudioMixerSource.microphone, AudioMixerSource.system] where activeSources.contains(source) {
                    let name = source == .microphone ? "microphone" : "system"
                    if let pipeline = makeAudioPipeline(writer: newWriter, sources: [source], plan: plan, name: name) {
                        pipelines.append(pipeline)
                    }
                }
            }
        }
        if plan.audioMode != .none && activeSources.isEmpty {
            onLog?("音频输入跳过：所选音频源暂不可用（系统音频需要屏幕录制权限，麦克风需要麦克风权限）")
        }

        guard newWriter.startWriting() else {
            onLog?("录制 writer 启动失败: \(newWriter.error?.localizedDescription ?? "unknown")")
            return
        }
        newWriter.startSession(atSourceTime: .zero)
        self.writer = newWriter
        self.writerInput = input
        self.adaptor = adaptor
        self.audioPipelines = pipelines
        self.segmentStartedAt = Date()
        self.videoTimestampOrigin = nil
        if !pipelines.isEmpty {
            ensureAudioDrainTimerLocked()
            let trackNames = pipelines.map { $0.name }.joined(separator: "+")
            onLog?("音频管线已启动（\(trackNames)，AAC 48kHz stereo，增益 mic=\(String(format: "%.2f", plan.micGain)) system=\(String(format: "%.2f", plan.systemGain))）")
        }
    }

    private func makeAudioPipeline(
        writer: AVAssetWriter,
        sources: Set<AudioMixerSource>,
        plan: RecordingPlan,
        name: String
    ) -> RecordingAudioPipeline? {
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            onLog?("音频输入无法添加到 writer（\(name)）")
            return nil
        }
        writer.add(input)
        let configuration = AudioMixerConfiguration(
            sampleRate: 48000,
            channelCount: 2,
            sources: sources,
            micGain: plan.micGain,
            systemGain: plan.systemGain
        )
        return RecordingAudioPipeline(mixer: AudioMixer(configuration: configuration), input: input, name: name)
    }

    private func ensureAudioDrainTimerLocked() {
        guard audioDrainTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.04, repeating: 0.04, leeway: .milliseconds(10))
        t.setEventHandler { [weak self] in self?.drainAudioLocked() }
        audioDrainTimer = t
        t.resume()
    }

    private func cancelAudioDrainTimerLocked() {
        audioDrainTimer?.cancel()
        audioDrainTimer = nil
    }

    private func ingestAudioLocked(_ chunk: AudioPCMChunk, source: AudioMixerSource) {
        for pipeline in audioPipelines {
            _ = pipeline.mixer.ingest(chunk, source: source)
        }
    }

    private func disableSystemAudioLocked() {
        for pipeline in audioPipelines {
            pipeline.mixer.disableSource(.system)
        }
    }

    private func disableMicrophoneAudioLocked() {
        for pipeline in audioPipelines {
            pipeline.mixer.disableSource(.microphone)
        }
    }

    private func drainAudioLocked(flush: Bool = false) {
        guard let writer, writer.status == .writing else { return }
        for pipeline in audioPipelines {
            guard pipeline.input.isReadyForMoreMediaData else { continue }
            var iterations = 0
            while iterations < 16 {
                let chunk = flush
                    ? pipeline.mixer.flush(maxFrames: 4800)
                    : pipeline.mixer.drain(maxFrames: 4800)
                guard let chunk else { break }
                appendAudioChunkLocked(chunk, to: pipeline)
                iterations += 1
            }
        }
    }

    private func appendAudioChunkLocked(_ chunk: AudioPCMChunk, to pipeline: RecordingAudioPipeline) {
        guard let writer, writer.status == .writing else { return }
        _ = writer
        guard pipeline.input.isReadyForMoreMediaData else { return }
        let pts = CMTime(seconds: chunk.timestamp, preferredTimescale: CMTimeScale(chunk.sampleRate))
        guard let sampleBuffer = AudioSampleBufferFactory.makeSampleBuffer(from: chunk, presentationTime: pts) else {
            onLog?("音频样本封装失败，丢弃一块（\(pipeline.name)）")
            return
        }
        if pipeline.input.append(sampleBuffer) {
            pipeline.appendedAny = true
        }
    }

    private func rotateLocked() {
        finishVideoSegmentLocked()
        segmentIndex += 1
        startVideoSegmentIfNeeded()
        if let plan {
            onLog?("录制分片 -> \(plan.videoURL(segment: segmentIndex).lastPathComponent)（\(plan.audioSummary)）")
        }
    }

    private func finishVideoSegmentLocked() {
        guard let writer else { return }
        let videoInput = writerInput
        let pipelines = audioPipelines
        self.writer = nil
        self.writerInput = nil
        self.adaptor = nil
        self.audioPipelines = []

        // 收尾音频：尽量冲刷混音缓冲；若整段没有任何音频样本，补一小段静音避免空音轨收尾失败。
        for pipeline in pipelines {
            var readyTries = 0
            while !pipeline.input.isReadyForMoreMediaData && readyTries < 20 {
                Thread.sleep(forTimeInterval: 0.01)
                readyTries += 1
            }
            if pipeline.input.isReadyForMoreMediaData {
                var iterations = 0
                while iterations < 64 {
                    guard let chunk = pipeline.mixer.flush(maxFrames: 4800) else { break }
                    let pts = CMTime(seconds: chunk.timestamp, preferredTimescale: CMTimeScale(chunk.sampleRate))
                    if let sb = AudioSampleBufferFactory.makeSampleBuffer(from: chunk, presentationTime: pts),
                       pipeline.input.append(sb) {
                        pipeline.appendedAny = true
                    }
                    iterations += 1
                }
                if !pipeline.appendedAny {
                    let silence = AudioPCMChunk.silence(sampleRate: 48000, channelCount: 2, frames: 1024, timestamp: 0)
                    if let sb = AudioSampleBufferFactory.makeSampleBuffer(from: silence, presentationTime: .zero) {
                        if pipeline.input.append(sb) { pipeline.appendedAny = true }
                    }
                }
            }
        }

        videoInput?.markAsFinished()
        for pipeline in pipelines { pipeline.input.markAsFinished() }
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        if semaphore.wait(timeout: .now() + 3) == .timedOut {
            onLog?("录制 writer 收尾超时（\(writer.outputURL.lastPathComponent)）")
        } else if writer.status == .failed {
            onLog?("录制 writer 收尾失败: \(writer.error?.localizedDescription ?? "unknown")")
        }
    }

    private func appendLocked(image: CGImage) {
        guard let plan,
              let adaptor, let input = writerInput, let writer, writer.status == .writing, input.isReadyForMoreMediaData else { return }
        let width = plan.outputWidth
        let height = plan.outputHeight
        guard let buffer = makePixelBuffer(from: image, width: width, height: height) else { return }
        let seconds = max(0, Date().timeIntervalSince(segmentStartedAt))
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        _ = adaptor.append(buffer, withPresentationTime: time)
    }

    private func makePixelBuffer(from image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let pixelBuffer = buffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }

    private func startMicrophoneLocked(plan: RecordingPlan) {
        // 后台任务录制不主动请求麦克风权限；未授权/未决定时仅跳过麦克风，避免触发 TCC 弹窗。
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            microphoneAvailable = false
            disableMicrophoneAudioLocked()
            onLog?("麦克风录制跳过：未授权或尚未请求（不触发系统权限弹窗；可在语音输入时按需授权，或到权限引导手动开启）")
            return
        }
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            microphoneAvailable = false
            disableMicrophoneAudioLocked()
            onLog?("麦克风录制跳过：输入设备不可用")
            return
        }
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let chunk = AudioPCMChunkAdapter.from(buffer: buffer) else { return }
            self?.queue.async { [weak self] in
                guard let self, self.isRecording else { return }
                self.ingestAudioLocked(chunk, source: .microphone)
            }
        }
        do {
            engine.prepare()
            try engine.start()
            micEngine = engine
            microphoneAvailable = true
            onLog?("麦克风采集已启动（\(Int(format.sampleRate))Hz \(format.channelCount)ch，增益 \(String(format: "%.2f", plan.micGain))）")
        } catch {
            microphoneAvailable = false
            if inputNode.numberOfInputs > 0 {
                inputNode.removeTap(onBus: 0)
            }
            disableMicrophoneAudioLocked()
            onLog?("麦克风录制启动失败: \(error.localizedDescription)")
        }
    }

    private func stopMicrophone() {
        if let micEngine {
            if micEngine.isRunning { micEngine.stop() }
            if micEngine.inputNode.numberOfInputs > 0 {
                micEngine.inputNode.removeTap(onBus: 0)
            }
        }
        micEngine = nil
        microphoneAvailable = false
    }

    private func finishLocked() {
        guard isRecording else { return }
        isRecording = false
        timer?.cancel()
        timer = nil
        pendingStop = nil
        cancelAudioDrainTimerLocked()
        streamActive = false
        if let stream = captureStream {
            captureStream = nil
            Task.detached { try? await stream.stopCapture() }
        }
        stopMicrophone()
        finishVideoSegmentLocked()
        let summary = plan.map { "\($0.audioSummary)，文件=\($0.sessionDirectory.path)" } ?? ""
        onLog?("录制已保存到 \(plan?.sessionDirectory.path ?? "")（\(summary)）")
    }
}
