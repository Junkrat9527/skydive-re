import Foundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// 连续感知的时间源抽象：默认系统时钟；离线自测可注入假时钟。
public protocol FrameClock: Sendable {
    func now() -> Date
    func sleep(seconds: TimeInterval) async
}

public struct SystemFrameClock: FrameClock {
    public init() {}
    public func now() -> Date { Date() }
    public func sleep(seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        let nanos = UInt64(min(seconds, 3600) * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanos)
    }
}

/// 连续屏幕采集配置（FPS / 最长边 / JPEG 质量 / 变化阈值），带值域钳制。
public struct ContinuousCaptureConfig: Equatable, Sendable {
    public static let fpsRange: ClosedRange<Int> = 1...10
    public static let maxLongEdgeRange: ClosedRange<Int> = 320...2560
    public static let jpegQualityRange: ClosedRange<Double> = 0.1...1.0
    public static let changeThresholdRange: ClosedRange<Double> = 0...100

    public var fps: Int
    public var maxLongEdge: Int
    public var jpegQuality: Double
    public var changeThreshold: Double

    public init(
        fps: Int = 3,
        maxLongEdge: Int = 1280,
        jpegQuality: Double = 0.7,
        changeThreshold: Double = 6.0
    ) {
        self.fps = fps
        self.maxLongEdge = maxLongEdge
        self.jpegQuality = jpegQuality
        self.changeThreshold = changeThreshold
        normalize()
    }

    public mutating func normalize() {
        fps = max(ContinuousCaptureConfig.fpsRange.lowerBound, min(ContinuousCaptureConfig.fpsRange.upperBound, fps))
        maxLongEdge = max(ContinuousCaptureConfig.maxLongEdgeRange.lowerBound, min(ContinuousCaptureConfig.maxLongEdgeRange.upperBound, maxLongEdge))
        if !jpegQuality.isFinite { jpegQuality = 0.7 }
        jpegQuality = max(ContinuousCaptureConfig.jpegQualityRange.lowerBound, min(ContinuousCaptureConfig.jpegQualityRange.upperBound, jpegQuality))
        if !changeThreshold.isFinite { changeThreshold = 6.0 }
        changeThreshold = max(ContinuousCaptureConfig.changeThresholdRange.lowerBound, min(ContinuousCaptureConfig.changeThresholdRange.upperBound, changeThreshold))
    }

    public func normalized() -> ContinuousCaptureConfig {
        var copy = self
        copy.normalize()
        return copy
    }

    public var frameInterval: TimeInterval {
        1.0 / Double(max(1, fps))
    }
}

/// 连续采集的错误（无权限 / 无显示器 / 枚举失败 / 流启动失败 / 编码失败）。
public enum ContinuousCaptureError: Error, LocalizedError {
    case permissionDenied
    case noDisplay
    case shareableContentFailed(String)
    case streamFailed(String)
    case encodeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得屏幕录制权限，无法启动连续屏幕采集。请在 系统设置 → 隐私与安全性 → 屏幕录制 中授权后重试。"
        case .noDisplay:
            return "没有找到可连续采集的显示器"
        case .shareableContentFailed(let detail):
            return "ScreenCaptureKit 枚举屏幕失败: \(detail)"
        case .streamFailed(let detail):
            return "SCStream 启动失败: \(detail)"
        case .encodeFailed(let detail):
            return "连续帧缩放/JPEG 编码失败: \(detail)"
        }
    }
}

/// 单帧连续流产出的一帧（带序号、时间戳、变化标记与 CapturedImage 元数据）。
public struct StreamFrame: Sendable {
    public let sequence: UInt64
    public let image: CapturedImage
    public let display: DisplayInfo
    public let capturedAt: Date
    public let processedAt: Date
    public let presentationTimeSeconds: Double?
    public let displayGeneration: UInt64
    public let displayID: CGDirectDisplayID
    public let changed: Bool
    public let changeDifference: Double

    public init(
        sequence: UInt64,
        image: CapturedImage,
        display: DisplayInfo,
        capturedAt: Date,
        changed: Bool,
        changeDifference: Double,
        displayGeneration: UInt64 = 0,
        displayID: CGDirectDisplayID? = nil,
        processedAt: Date? = nil,
        presentationTimeSeconds: Double? = nil
    ) {
        self.sequence = sequence
        self.image = image
        self.display = display
        self.capturedAt = capturedAt
        self.processedAt = processedAt ?? capturedAt
        self.presentationTimeSeconds = presentationTimeSeconds
        self.displayGeneration = displayGeneration
        self.displayID = displayID ?? image.displayID
        self.changed = changed
        self.changeDifference = changeDifference
    }
}

/// 轻量变化检测器：比较相邻帧 16x16 亮度指纹，更新上次指纹并返回是否超过阈值。
public struct FrameChangeDetector: Sendable {
    public var threshold: Double
    private var previous: FrameFingerprint?

    public init(threshold: Double = 6.0) {
        self.threshold = max(0, threshold)
    }

    public mutating func reset() {
        previous = nil
    }

    public mutating func evaluate(_ fingerprint: FrameFingerprint) -> (changed: Bool, difference: Double) {
        guard let prev = previous else {
            previous = fingerprint
            return (true, 0)
        }
        let diff = prev.meanAbsoluteDifference(to: fingerprint)
        let changed = fingerprint.isChanged(comparedTo: prev, threshold: threshold)
        previous = fingerprint
        return (changed, diff)
    }
}

/// 帧源抽象：真实实现是 `ContinuousScreenCapture`；离线自测可注入 fake。
public protocol ScreenFrameSource: Sendable {
    func start(request: DisplaySelectionRequest, config: ContinuousCaptureConfig) async throws
    func stop() async
    func isActive() async -> Bool
    func latestFrame(maxAge: TimeInterval?) async -> StreamFrame?
    func nextFrame(after sequence: UInt64, minTimestamp: Date?, timeout: TimeInterval) async -> StreamFrame?
    /// 当前连续流世代与显示器；同步读取，供采样器/执行前新鲜度校验使用。
    var currentCaptureIdentity: CaptureIdentity? { get }
}

public extension ScreenFrameSource {
    var currentCaptureIdentity: CaptureIdentity? { nil }
}

/// 单帧 fallback 抽象：默认走现有 `ScreenCaptureService.captureJPEG`（SCScreenshotManager）。
public protocol SingleFrameCapturing: Sendable {
    func captureSingleFrame(request: DisplaySelectionRequest, maxLongEdge: Int, jpegQuality: Double) async throws -> CapturedImage
}

public struct ScreenCaptureSingleFrameProvider: SingleFrameCapturing {
    public init() {}

    public func captureSingleFrame(request: DisplaySelectionRequest, maxLongEdge: Int, jpegQuality: Double) async throws -> CapturedImage {
        try await ScreenCaptureService.captureJPEG(
            maxLongEdge: maxLongEdge,
            jpegQuality: jpegQuality,
            requestPermissionIfNeeded: false,
            request: request
        )
    }
}

/// 最新帧小缓存（默认保留 2 帧）：只保留当前世代/显示器的帧；超时不满足条件的旧帧一律返回 nil。
public actor StreamFrameBuffer {
    private var frames: [StreamFrame] = []
    private let capacity: Int
    private var identity: CaptureIdentity?

    public init(capacity: Int = 2) {
        self.capacity = max(1, capacity)
    }

    public func setIdentity(_ newIdentity: CaptureIdentity?) {
        if identity != newIdentity {
            frames.removeAll()
        }
        identity = newIdentity
    }

    public func currentIdentity() -> CaptureIdentity? { identity }

    public func insert(_ frame: StreamFrame) {
        guard matches(frame, identity: identity) else { return }
        frames.append(frame)
        if frames.count > capacity {
            frames.removeFirst(frames.count - capacity)
        }
    }

    public func latest(
        maxAge: TimeInterval? = nil,
        now: Date? = nil,
        identity: CaptureIdentity? = nil
    ) -> StreamFrame? {
        let effectiveIdentity = identity ?? self.identity
        guard let last = frames.last(where: { matches($0, identity: effectiveIdentity) }) else { return nil }
        if let maxAge {
            let current = now ?? Date()
            if current.timeIntervalSince(last.capturedAt) > maxAge { return nil }
        }
        return last
    }

    public func snapshot() -> [StreamFrame] { frames }

    public func removeAll() { frames.removeAll() }

    /// 等待序号 > sequence、时间 >= minTimestamp 且匹配当前世代/显示器的新帧。
    /// 超时仅在最新帧仍同时满足全部条件时返回，否则返回 nil（绝不回退旧帧）。
    public func nextFrame(
        after sequence: UInt64,
        minTimestamp: Date? = nil,
        timeout: TimeInterval,
        clock: FrameClock = SystemFrameClock(),
        pollInterval: TimeInterval = 0.015,
        identity: CaptureIdentity? = nil
    ) async -> StreamFrame? {
        let effectiveIdentity = identity ?? self.identity
        func isMatch(_ frame: StreamFrame) -> Bool {
            frame.sequence > sequence
                && (minTimestamp == nil || frame.capturedAt >= minTimestamp!)
                && matches(frame, identity: effectiveIdentity)
        }
        let deadline = clock.now().addingTimeInterval(max(0, timeout))
        let poll = max(0.001, pollInterval)
        while true {
            if let match = frames.last(where: isMatch) {
                return match
            }
            let now = clock.now()
            if now >= deadline {
                guard let last = frames.last, isMatch(last) else { return nil }
                return last
            }
            let remaining = deadline.timeIntervalSince(now)
            await clock.sleep(seconds: min(poll, max(0.001, remaining)))
        }
    }

    private func matches(_ frame: StreamFrame, identity: CaptureIdentity?) -> Bool {
        guard let identity else { return true }
        return frame.displayGeneration == identity.generation && frame.displayID == identity.displayID
    }
}

/// 单串行采样邮箱：同一时刻最多 1 个样本在处理 + 1 个待处理；新样本覆盖待处理旧样本。
public final class LatestPendingMailbox<Item>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Item?
    private var draining = false

    public init() {}

    /// 放入/覆盖待处理样本；返回 true 表示当前没有消费循环，调用方应启动一个 drain 循环。
    public func offer(_ item: Item) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        pending = item
        if draining { return false }
        draining = true
        return true
    }

    /// 取出最新待处理样本；取空时结束消费循环，允许下一次 offer 重新启动。
    public func next() -> Item? {
        lock.lock()
        defer { lock.unlock() }
        if let item = pending {
            pending = nil
            return item
        }
        draining = false
        return nil
    }

    public var hasPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending != nil
    }
}

/// 显示器切换判定器（纯逻辑、可注入 fake displays/now）：复用 `DisplaySelectionStabilizer`，
/// 仅在策略解析结果变化时返回新显示器（actor 据此重建 SCStream）。
public struct ContinuousDisplayMonitor: Sendable {
    private var stabilizer: DisplaySelectionStabilizer
    private var currentDisplayID: CGDirectDisplayID?

    public init(debounceSeconds: TimeInterval = 0.25) {
        self.stabilizer = DisplaySelectionStabilizer(debounceSeconds: debounceSeconds)
    }

    public var currentID: CGDirectDisplayID? { currentDisplayID }

    public mutating func reset() {
        stabilizer.reset()
        currentDisplayID = nil
    }

    public mutating func forceDisplay(_ id: CGDirectDisplayID?) {
        currentDisplayID = id
    }

    /// 返回需要切换到的显示器；无变化返回 nil（首次调用返回解析出的显示器）。
    public mutating func update(
        displays: [DisplayInfo],
        request: DisplaySelectionRequest,
        pointer: CGPoint,
        mainDisplayID: CGDirectDisplayID,
        now: Date = Date()
    ) -> DisplayInfo? {
        if let currentID = currentDisplayID, !displays.contains(where: { $0.displayID == currentID }) {
            stabilizer.reset()
            currentDisplayID = nil
        }
        guard let resolved = stabilizer.resolve(
            displays: displays,
            request: request,
            pointer: pointer,
            mainDisplayID: mainDisplayID,
            now: now
        ) else {
            return nil
        }
        if currentDisplayID == resolved.displayID { return nil }
        currentDisplayID = resolved.displayID
        return resolved
    }
}

/// 持久 SCStream 连续屏幕采集（actor 线程安全）：
/// - 按选中显示器持续出帧，配置 FPS/最长边/JPEG 质量/showsCursor；
/// - 输出进入 `StreamFrameBuffer`（最近 2 帧），带序号、时间戳、变化标记和 CapturedImage 元数据；
/// - 跟随鼠标模式检测到换屏时在后台重建流；
/// - 无权限/启动失败/流中断记录清晰错误，由上层 TaskFrameSampler 回退单帧抓屏；
/// - stop 时移除 output、停止流、取消监控任务并清理缓存。
public actor ContinuousScreenCapture: ScreenFrameSource {
    private let buffer: StreamFrameBuffer
    private let clock: FrameClock
    private let onLog: (@Sendable (String) -> Void)?
    private let onIdentityChange: (@Sendable (CaptureIdentity?) -> Void)?
    private let identityBox = LockedBox<CaptureIdentity?>(nil)
    private let ciContext = CIContext()

    private var config = ContinuousCaptureConfig()
    private var request = DisplaySelectionRequest()
    private var stream: SCStream?
    private var outputProxy: StreamOutputProxy?
    private var currentDisplay: DisplayInfo?
    private var monitorTask: Task<Void, Never>?
    private var displayMonitor = ContinuousDisplayMonitor(debounceSeconds: 0.25)
    private var sequence: UInt64 = 0
    private var generation: UInt64 = 0
    private var changeDetector = FrameChangeDetector()
    private var lastError: String?
    private var didLogInvalidPTS = false

    public init(
        clock: FrameClock = SystemFrameClock(),
        bufferCapacity: Int = 2,
        onLog: (@Sendable (String) -> Void)? = nil,
        onIdentityChange: (@Sendable (CaptureIdentity?) -> Void)? = nil
    ) {
        self.clock = clock
        self.buffer = StreamFrameBuffer(capacity: bufferCapacity)
        self.onLog = onLog
        self.onIdentityChange = onIdentityChange
    }

    deinit {
        monitorTask?.cancel()
    }

    public func start(request: DisplaySelectionRequest, config: ContinuousCaptureConfig) async throws {
        await stopInternal(clearBuffer: true, log: false)
        guard ScreenCaptureService.preflightPermission() else {
            let error = ContinuousCaptureError.permissionDenied
            lastError = error.localizedDescription
            onLog?("连续抓屏失败：\(error.localizedDescription)")
            throw error
        }
        self.request = request
        self.config = config.normalized()
        self.displayMonitor = ContinuousDisplayMonitor(debounceSeconds: 0.25)
        lastError = nil

        let displays = ScreenCaptureService.onlineDisplays()
        guard !displays.isEmpty else {
            let error = ContinuousCaptureError.noDisplay
            lastError = error.localizedDescription
            onLog?("连续抓屏失败：\(error.localizedDescription)")
            throw error
        }
        let pointer = ScreenCaptureService.pointerLocation()
        let selected = displayMonitor.update(
            displays: displays,
            request: request,
            pointer: pointer,
            mainDisplayID: ScreenCaptureService.mainDisplayID(),
            now: clock.now()
        ) ?? displays.first
        guard let selected else {
            let error = ContinuousCaptureError.noDisplay
            lastError = error.localizedDescription
            throw error
        }
        do {
            let content = try await fetchShareableContent()
            try await startStream(display: selected, content: content)
        } catch {
            lastError = error.localizedDescription
            onLog?("连续抓屏启动失败：\(error.localizedDescription)")
            await stopInternal(clearBuffer: false, log: false)
            throw error
        }
        startMonitorTask()
        onLog?("连续抓屏已启动：displayID=\(selected.displayID) fps=\(self.config.fps) maxEdge=\(self.config.maxLongEdge) quality=\(String(format: "%.2f", self.config.jpegQuality)) showsCursor=\(request.showsCursor)")
    }

    public func stop() async {
        await stopInternal(clearBuffer: true, log: true)
    }

    public func isActive() async -> Bool {
        stream != nil
    }

    /// 线程安全同步读取当前流世代/显示器；teardown/流中断时发布 nil。
    nonisolated public var currentCaptureIdentity: CaptureIdentity? {
        identityBox.get()
    }

    public func latestFrame(maxAge: TimeInterval?) async -> StreamFrame? {
        guard let identity = currentCaptureIdentity else { return nil }
        return await buffer.latest(maxAge: maxAge, now: clock.now(), identity: identity)
    }

    public func nextFrame(after sequence: UInt64, minTimestamp: Date?, timeout: TimeInterval) async -> StreamFrame? {
        guard let identity = currentCaptureIdentity else { return nil }
        return await buffer.nextFrame(after: sequence, minTimestamp: minTimestamp, timeout: timeout, clock: clock, identity: identity)
    }

    public func currentDisplayID() -> CGDirectDisplayID? {
        currentDisplay?.displayID
    }

    public func lastErrorMessage() -> String? {
        lastError
    }

    // MARK: - 生命周期

    private func stopInternal(clearBuffer: Bool, log: Bool) async {
        monitorTask?.cancel()
        monitorTask = nil
        await teardownCurrentStream()
        currentDisplay = nil
        if clearBuffer {
            await buffer.removeAll()
        }
        if log {
            onLog?("连续抓屏已停止")
        }
    }

    private func teardownCurrentStream() async {
        let oldStream = stream
        let oldProxy = outputProxy
        let hadStream = oldStream != nil || oldProxy != nil
        stream = nil
        outputProxy = nil
        currentDisplay = nil
        generation &+= 1
        await buffer.removeAll()
        await buffer.setIdentity(nil)
        if hadStream, self.stream == nil {
            publishIdentity(nil)
        }
        if let oldStream, let oldProxy {
            do {
                try oldStream.removeStreamOutput(oldProxy, type: .screen)
            } catch {
                // 流已停止时移除可能抛错，忽略但继续 stopCapture。
            }
        }
        if let oldStream {
            try? await oldStream.stopCapture()
        }
    }

    private func startMonitorTask() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.checkDisplaySelection()
            }
        }
    }

    private func checkDisplaySelection() async {
        guard stream != nil, currentDisplay != nil else { return }
        let displays = ScreenCaptureService.onlineDisplays()
        guard !displays.isEmpty else { return }
        let pointer = ScreenCaptureService.pointerLocation()
        guard let target = displayMonitor.update(
            displays: displays,
            request: request,
            pointer: pointer,
            mainDisplayID: ScreenCaptureService.mainDisplayID(),
            now: clock.now()
        ) else { return }
        guard target.displayID != currentDisplay?.displayID else { return }
        await rebuildStream(for: target)
    }

    private func rebuildStream(for display: DisplayInfo) async {
        let previousID = currentDisplay?.displayID
        await teardownCurrentStream()
        do {
            let content = try await fetchShareableContent()
            try await startStream(display: display, content: content)
            lastError = nil
            onLog?("显示器切换重建 SCStream：\(previousID.map(String.init) ?? "-") -> \(display.displayID)")
        } catch {
            lastError = error.localizedDescription
            await teardownCurrentStream()
            onLog?("显示器切换重建 SCStream 失败：\(error.localizedDescription)，将回退单帧抓屏")
        }
    }

    private func fetchShareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ContinuousCaptureError.shareableContentFailed(error.localizedDescription)
        }
    }

    private func startStream(display: DisplayInfo, content: SCShareableContent) async throws {
        let scDisplay = content.displays.first(where: { $0.displayID == display.displayID }) ?? content.displays.first
        guard let scDisplay else { throw ContinuousCaptureError.noDisplay }
        let includeSelf = ProcessInfo.processInfo.environment["SKYDIVE_CAPTURE_INCLUDE_SELF"] == "1"
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownApps = includeSelf ? [] : content.applications.filter { app in
            guard let ownBundleID else { return false }
            return app.bundleIdentifier == ownBundleID
        }
        let filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        let srcW = max(1, display.pixelWidth)
        let srcH = max(1, display.pixelHeight)
        let scale = min(1.0, Double(self.config.maxLongEdge) / Double(max(srcW, srcH)))
        config.width = max(2, Int((Double(srcW) * scale).rounded()))
        config.height = max(2, Int((Double(srcH) * scale).rounded()))
        config.minimumFrameInterval = CMTime(seconds: self.config.frameInterval, preferredTimescale: 600)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 3
        config.capturesAudio = false
        config.showsCursor = request.showsCursor

        generation &+= 1
        let gen = generation
        let queue = DispatchQueue(label: "io.github.cleanroom.skydive-re.continuous.\(gen)")
        let proxy = StreamOutputProxy(queue: queue)
        let mailbox = LatestPendingMailbox<SampleEnvelope>()
        proxy.onSample = { [weak self] sampleBuffer in
            guard let self else { return }
            if mailbox.offer(SampleEnvelope(sampleBuffer: sampleBuffer, generation: gen)) {
                Task { [weak self] in
                    guard let self else { return }
                    while let item = mailbox.next() {
                        await self.handleSampleBuffer(item.sampleBuffer, generation: item.generation)
                    }
                }
            }
        }
        proxy.onStop = { [weak self] error in
            guard let self else { return }
            Task { await self.handleStreamStopped(error: error, generation: gen) }
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: proxy)
        try stream.addStreamOutput(proxy, type: .screen, sampleHandlerQueue: queue)
        do {
            try await stream.startCapture()
        } catch {
            try? stream.removeStreamOutput(proxy, type: .screen)
            throw ContinuousCaptureError.streamFailed(error.localizedDescription)
        }
        guard gen == generation, self.stream == nil else {
            try? stream.removeStreamOutput(proxy, type: .screen)
            try? await stream.stopCapture()
            return
        }
        self.stream = stream
        self.outputProxy = proxy
        self.currentDisplay = display
        self.changeDetector = FrameChangeDetector(threshold: self.config.changeThreshold)
        didLogInvalidPTS = false
        let identity = CaptureIdentity(generation: gen, displayID: display.displayID)
        await buffer.setIdentity(identity)
        guard gen == generation, self.stream != nil else { return }
        publishIdentity(identity)
    }

    // MARK: - 帧处理

    private func handleSampleBuffer(_ sampleBuffer: CMSampleBuffer, generation gen: UInt64) async {
        guard gen == generation, stream != nil, let display = currentDisplay else { return }
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer),
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let processedAt = clock.now()
        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        let timestamps = StreamFrameTimestamps.resolve(
            presentationTime: presentationTime,
            hostNow: hostNow,
            wallNow: processedAt
        )
        if timestamps.presentationTimeSeconds == nil, !didLogInvalidPTS {
            didLogInvalidPTS = true
            onLog?("连续抓屏样本 PTS 无效或非有限，capturedAt 回退处理时刻")
        }
        let capturedAt = timestamps.capturedAt
        let cursor = ScreenCaptureService.pointerLocation()
        let displays = ScreenCaptureService.onlineDisplays()
        let nextSequence = sequence + 1
        let frame = Self.makeStreamFrame(
            imageBuffer: imageBuffer,
            display: display,
            config: config,
            cursor: cursor,
            displays: displays,
            capturedAt: capturedAt,
            processedAt: processedAt,
            presentationTimeSeconds: timestamps.presentationTimeSeconds,
            displayGeneration: gen,
            displayID: display.displayID,
            sequence: nextSequence,
            ciContext: ciContext,
            detector: &changeDetector
        )
        guard let frame else { return }
        guard gen == generation, stream != nil, currentDisplay?.displayID == display.displayID else { return }
        sequence = nextSequence
        await buffer.insert(frame)
    }

    private static func makeStreamFrame(
        imageBuffer: CVPixelBuffer,
        display: DisplayInfo,
        config: ContinuousCaptureConfig,
        cursor: CGPoint,
        displays: [DisplayInfo],
        capturedAt: Date,
        processedAt: Date,
        presentationTimeSeconds: Double?,
        displayGeneration: UInt64,
        displayID: CGDirectDisplayID,
        sequence: UInt64,
        ciContext: CIContext,
        detector: inout FrameChangeDetector
    ) -> StreamFrame? {
        let ciImage = CIImage(cvPixelBuffer: imageBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        let encoded: (data: Data, width: Int, height: Int)
        do {
            encoded = try ScreenCaptureService.encodeJPEG(
                cgImage: cgImage,
                maxLongEdge: config.maxLongEdge,
                quality: config.jpegQuality
            )
        } catch {
            return nil
        }
        let fingerprint = FrameFingerprint.compute(from: cgImage)
        let change = detector.evaluate(fingerprint)
        let cursorDisplayID = DisplaySelector.displayID(containing: cursor, in: displays)
        let image = CapturedImage(
            jpegData: encoded.data,
            pixelWidth: encoded.width,
            pixelHeight: encoded.height,
            originalWidth: cgImage.width,
            originalHeight: cgImage.height,
            displayID: display.displayID,
            displayBounds: display.bounds,
            capturedAt: capturedAt,
            fingerprint: fingerprint,
            displayUUID: display.uuid,
            displayScale: display.scale,
            displayPixelWidth: display.pixelWidth,
            displayPixelHeight: display.pixelHeight,
            cursorLocation: cursor,
            cursorDisplayID: cursorDisplayID,
            cursorOnSelectedDisplay: cursorDisplayID == display.displayID
        )
        return StreamFrame(
            sequence: sequence,
            image: image,
            display: display,
            capturedAt: capturedAt,
            changed: change.changed,
            changeDifference: change.difference,
            displayGeneration: displayGeneration,
            displayID: displayID,
            processedAt: processedAt,
            presentationTimeSeconds: presentationTimeSeconds
        )
    }

    private func handleStreamStopped(error: Error, generation gen: UInt64) async {
        guard gen == generation, stream != nil else { return }
        let oldStream = stream
        let oldProxy = outputProxy
        stream = nil
        outputProxy = nil
        currentDisplay = nil
        generation &+= 1
        await buffer.removeAll()
        await buffer.setIdentity(nil)
        if self.stream == nil {
            publishIdentity(nil)
        }
        if let oldStream, let oldProxy {
            try? oldStream.removeStreamOutput(oldProxy, type: .screen)
        }
        lastError = error.localizedDescription
        onLog?("SCStream 中断：\(error.localizedDescription)，将回退单帧抓屏")
    }

    private func publishIdentity(_ newIdentity: CaptureIdentity?) {
        identityBox.set(newIdentity)
        onIdentityChange?(newIdentity)
    }
}

private struct SampleEnvelope: @unchecked Sendable {
    let sampleBuffer: CMSampleBuffer
    let generation: UInt64
}

/// SCStream 回调代理：把 sample buffer / 停止事件转发给 actor，避免 actor 直接继承 NSObject。
private final class StreamOutputProxy: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue: DispatchQueue
    var onSample: ((CMSampleBuffer) -> Void)?
    var onStop: ((Error) -> Void)?

    init(queue: DispatchQueue) {
        self.queue = queue
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard outputType == .screen else { return }
        onSample?(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStop?(error)
    }
}

/// 一次可发送给模型的帧：来自连续流或单帧 fallback。
public enum CaptureSource: String, Sendable {
    case continuousStream = "stream"
    case screenshotFallback = "screenshot_fallback"

    public var displayName: String {
        switch self {
        case .continuousStream: return "stream"
        case .screenshotFallback: return "fallback"
        }
    }
}

/// 把 SCStream 样本的主机时钟 PTS 换算为 wall-clock 采集时刻；无效/非有限时回退处理时刻并标记 nil。
public enum StreamFrameTimestamps {
    public static func resolve(
        presentationTime: CMTime,
        hostNow: CMTime,
        wallNow: Date
    ) -> (capturedAt: Date, presentationTimeSeconds: Double?) {
        let ptsSeconds = CMTimeGetSeconds(presentationTime)
        let hostSeconds = CMTimeGetSeconds(hostNow)
        guard presentationTime.isValid,
              !presentationTime.isIndefinite,
              presentationTime.value >= 0,
              ptsSeconds.isFinite,
              ptsSeconds >= 0,
              hostNow.isValid,
              !hostNow.isIndefinite,
              hostSeconds.isFinite else {
            return (wallNow, nil)
        }
        let latency = hostSeconds - ptsSeconds
        guard latency.isFinite else {
            return (wallNow, nil)
        }
        return (wallNow.addingTimeInterval(-latency), ptsSeconds)
    }
}

public enum FreshnessDecision: Equatable, Sendable {
    case fresh
    case stale(reason: String)
}

/// 执行前帧新鲜度策略：当前世代、显示器与采集年龄（严格大于 maxAgeSeconds 视为过期）。
public struct FrameFreshnessPolicy: Equatable, Sendable {
    public static let defaultMaxAgeSeconds: TimeInterval = 10.0

    public let maxAgeSeconds: TimeInterval

    public init(maxAgeSeconds: TimeInterval = FrameFreshnessPolicy.defaultMaxAgeSeconds) {
        let normalized = maxAgeSeconds.isFinite ? maxAgeSeconds : FrameFreshnessPolicy.defaultMaxAgeSeconds
        self.maxAgeSeconds = max(0, normalized)
    }

    public func evaluate(token: FrameToken, current: CaptureIdentity?, now: Date) -> FreshnessDecision {
        guard let current else {
            return .stale(reason: "无法确认当前显示器世代")
        }
        if token.displayGeneration != current.generation {
            return .stale(reason: "显示器世代已变化")
        }
        if token.displayID != current.displayID {
            return .stale(reason: "截图显示器与当前流不一致")
        }
        let age = now.timeIntervalSince(token.capturedAt)
        if age > maxAgeSeconds {
            return .stale(reason: "截图已过期（\(String(format: "%.1f", age))s）")
        }
        return .fresh
    }
}

/// 线程安全的当前显示器世代/ID 持有盒，供执行器同步闭包读取。
public final class FrameFreshnessMonitor: @unchecked Sendable {
    private let box: LockedBox<CaptureIdentity?>

    public init(_ identity: CaptureIdentity? = nil) {
        self.box = LockedBox(identity)
    }

    public func update(_ identity: CaptureIdentity?) {
        box.set(identity)
    }

    public func current() -> CaptureIdentity? {
        box.get()
    }
}

public struct AcquiredFrame: Sendable {
    public let image: CapturedImage
    public let source: CaptureSource
    /// 连续流序号（fallback 帧沿用当前已知序号，便于之后等待更新的流帧）。
    public let sequence: UInt64
    public let changed: Bool
    public let changeDifference: Double
    public let displayGeneration: UInt64
    public let displayID: CGDirectDisplayID
    public let processedAt: Date
    public let presentationTimeSeconds: Double?

    public init(
        image: CapturedImage,
        source: CaptureSource,
        sequence: UInt64,
        changed: Bool,
        changeDifference: Double,
        displayGeneration: UInt64 = 0,
        displayID: CGDirectDisplayID? = nil,
        processedAt: Date? = nil,
        presentationTimeSeconds: Double? = nil
    ) {
        self.image = image
        self.source = source
        self.sequence = sequence
        self.changed = changed
        self.changeDifference = changeDifference
        self.displayGeneration = displayGeneration
        self.displayID = displayID ?? image.displayID
        self.processedAt = processedAt ?? image.capturedAt
        self.presentationTimeSeconds = presentationTimeSeconds
    }

    public var token: FrameToken {
        FrameToken(
            sequence: sequence,
            displayGeneration: displayGeneration,
            displayID: displayID,
            capturedAt: image.capturedAt,
            processedAt: processedAt,
            source: source
        )
    }
}

public enum FrameWaitOutcome: Sendable {
    case changed(AcquiredFrame)
    case unchanged(AcquiredFrame?)
    case interrupted
    case failed(String)
}

/// 任务循环可测帧采集器：优先连续流（latest/nextFrame），流不可用/超时自动回退单帧抓屏。
public actor TaskFrameSampler {
    private let source: any ScreenFrameSource
    private let fallback: any SingleFrameCapturing
    private let request: DisplaySelectionRequest
    private let config: ContinuousCaptureConfig
    private let clock: FrameClock

    private var continuousAvailable = false
    private var lastStreamSequence: UInt64 = 0
    private var lastStreamIdentity: CaptureIdentity?
    private var lastStreamFailure: String?

    public init(
        source: any ScreenFrameSource,
        fallback: any SingleFrameCapturing = ScreenCaptureSingleFrameProvider(),
        request: DisplaySelectionRequest,
        config: ContinuousCaptureConfig,
        clock: FrameClock = SystemFrameClock()
    ) {
        self.source = source
        self.fallback = fallback
        self.request = request
        self.config = config.normalized()
        self.clock = clock
    }

    public var streamFailureReason: String? { lastStreamFailure }
    public var isContinuousAvailable: Bool { continuousAvailable }
    public var lastCaptureIdentity: CaptureIdentity? { lastStreamIdentity }

    @discardableResult
    public func startContinuous() async -> Bool {
        do {
            try await source.start(request: request, config: config)
            continuousAvailable = true
            lastStreamFailure = nil
            return true
        } catch {
            continuousAvailable = false
            lastStreamFailure = error.localizedDescription
            return false
        }
    }

    public func stop() async {
        await source.stop()
        continuousAvailable = false
    }

    /// 动作完成时读取流的最新序号，供下一轮 minSequence 使用（不等待新帧）。
    public func currentStreamSequence() async -> UInt64 {
        guard continuousAvailable else { return lastStreamSequence }
        let expectedIdentity = source.currentCaptureIdentity
        if let latest = await source.latestFrame(maxAge: nil),
           matchesIdentity(latest, expected: expectedIdentity) {
            lastStreamSequence = max(lastStreamSequence, latest.sequence)
            lastStreamIdentity = CaptureIdentity(
                generation: latest.displayGeneration,
                displayID: latest.displayID
            )
        }
        return lastStreamSequence
    }

    /// 首轮/无缓存帧：取新鲜流帧 -> 等首帧 -> 回退单帧抓屏。
    /// 流帧必须匹配当前世代/显示器，且满足序号严格更新与 `capturedAt >= minTimestamp`。
    public func acquireInitialFrame(
        maxAge: TimeInterval = 1.0,
        timeout: TimeInterval = 0.75,
        minSequence: UInt64? = nil,
        minTimestamp: Date? = nil
    ) async throws -> AcquiredFrame {
        if continuousAvailable {
            let expectedIdentity = source.currentCaptureIdentity
            if let latest = await source.latestFrame(maxAge: maxAge),
               (minSequence == nil || latest.sequence > minSequence!),
               (minTimestamp == nil || latest.capturedAt >= minTimestamp!),
               matchesIdentity(latest, expected: expectedIdentity) {
                return recordStreamFrame(latest)
            }
            let nextCursor = max(lastStreamSequence, minSequence ?? 0)
            if timeout > 0,
               let next = await source.nextFrame(after: nextCursor, minTimestamp: minTimestamp, timeout: timeout),
               next.sequence > nextCursor,
               (minTimestamp == nil || next.capturedAt >= minTimestamp!),
               clock.now().timeIntervalSince(next.capturedAt) <= maxAge,
               matchesIdentity(next, expected: expectedIdentity) {
                return recordStreamFrame(next)
            }
            let active = await source.isActive()
            if !active {
                continuousAvailable = false
                if lastStreamFailure == nil { lastStreamFailure = "连续抓屏流已中断" }
            }
        }
        let captureStart = clock.now()
        let image = try await fallback.captureSingleFrame(
            request: request,
            maxLongEdge: config.maxLongEdge,
            jpegQuality: config.jpegQuality
        )
        let normalizedImage: CapturedImage
        if image.capturedAt < captureStart {
            let capturedAt = max(clock.now(), captureStart)
            normalizedImage = CapturedImage(
                jpegData: image.jpegData,
                pixelWidth: image.pixelWidth,
                pixelHeight: image.pixelHeight,
                originalWidth: image.originalWidth,
                originalHeight: image.originalHeight,
                displayID: image.displayID,
                displayBounds: image.displayBounds,
                capturedAt: capturedAt,
                fingerprint: image.fingerprint,
                displayUUID: image.displayUUID,
                displayScale: image.displayScale,
                displayPixelWidth: image.displayPixelWidth,
                displayPixelHeight: image.displayPixelHeight,
                cursorLocation: image.cursorLocation,
                cursorDisplayID: image.cursorDisplayID,
                cursorOnSelectedDisplay: image.cursorOnSelectedDisplay
            )
        } else {
            normalizedImage = image
        }
        return await makeFallbackFrame(image: normalizedImage, changed: true, difference: 0)
    }

    /// 动作后等待新画面：优先流帧（须晚于 settle 且指纹变化），超时/中断回退单帧抓屏。
    /// interruptCheck 返回 true（例如新的 steering 到达）时立即提前返回 .interrupted，不再空等完整 timeout。
    public func waitForFrameChange(
        after previous: AcquiredFrame,
        timeout: TimeInterval = 2.0,
        settle: TimeInterval? = nil,
        threshold: Double? = nil,
        minTimestamp: Date? = nil,
        interruptCheck: (@Sendable () -> Bool)? = nil
    ) async -> FrameWaitOutcome {
        let effectiveThreshold = threshold ?? config.changeThreshold
        let effectiveSettle = max(0, settle ?? min(0.35, max(0.1, config.frameInterval)))
        let reference = previous.image.fingerprint
        let start = clock.now()
        let deadline = start.addingTimeInterval(max(0, timeout))
        let settleUntil = start.addingTimeInterval(effectiveSettle)
        let effectiveMinTimestamp = minTimestamp.map { max($0, settleUntil) } ?? settleUntil

        if continuousAvailable {
            var cursorSequence = previous.sequence
            while clock.now() < deadline {
                if Task.isCancelled || interruptCheck?() == true { return .interrupted }
                let remaining = deadline.timeIntervalSince(clock.now())
                guard remaining > 0 else { break }
                // 以 ≤50ms 分片轮询，保证新 steering/取消能即时唤醒；真实帧缓冲/超时仍推进时钟。
                let slice = min(remaining, 0.05)
                let callStart = clock.now()
                let expectedIdentity = source.currentCaptureIdentity
                let frame = await source.nextFrame(after: cursorSequence, minTimestamp: effectiveMinTimestamp, timeout: slice)
                let progressed = clock.now() > callStart
                if let frame {
                    let valid = frame.sequence > cursorSequence
                        && frame.capturedAt >= effectiveMinTimestamp
                        && matchesIdentity(frame, expected: expectedIdentity)
                    if !valid {
                        // 分片超时只拿到旧帧/旧世代帧：继续等待直到 deadline；若无时钟推进（离线 fake）则退出避免空转。
                        if !progressed || remaining <= 0.05 { break }
                        continue
                    }
                    cursorSequence = frame.sequence
                    let acquired = recordStreamFrame(frame)
                    let diff = reference.meanAbsoluteDifference(to: frame.image.fingerprint)
                    if frame.image.fingerprint.isChanged(comparedTo: reference, threshold: effectiveThreshold) {
                        return .changed(AcquiredFrame(
                            image: frame.image,
                            source: .continuousStream,
                            sequence: frame.sequence,
                            changed: true,
                            changeDifference: diff,
                            displayGeneration: acquired.displayGeneration,
                            displayID: acquired.displayID,
                            processedAt: acquired.processedAt,
                            presentationTimeSeconds: acquired.presentationTimeSeconds
                        ))
                    }
                    if remaining <= 0.05 { break }
                } else {
                    if !progressed || remaining <= 0.05 { break }
                }
            }
            let active = await source.isActive()
            if !active {
                continuousAvailable = false
                if lastStreamFailure == nil { lastStreamFailure = "连续抓屏流已中断" }
            }
        }

        var settleLeft = min(effectiveSettle, max(0, deadline.timeIntervalSince(clock.now())))
        while settleLeft > 0 {
            if Task.isCancelled || interruptCheck?() == true { return .interrupted }
            let step = min(0.05, settleLeft)
            await clock.sleep(seconds: step)
            settleLeft -= step
        }
        if Task.isCancelled || interruptCheck?() == true { return .interrupted }
        do {
            let captureStart = clock.now()
            let image = try await fallback.captureSingleFrame(
                request: request,
                maxLongEdge: config.maxLongEdge,
                jpegQuality: config.jpegQuality
            )
            let normalizedImage: CapturedImage
            if image.capturedAt < captureStart {
                let capturedAt = max(clock.now(), captureStart)
                normalizedImage = CapturedImage(
                    jpegData: image.jpegData,
                    pixelWidth: image.pixelWidth,
                    pixelHeight: image.pixelHeight,
                    originalWidth: image.originalWidth,
                    originalHeight: image.originalHeight,
                    displayID: image.displayID,
                    displayBounds: image.displayBounds,
                    capturedAt: capturedAt,
                    fingerprint: image.fingerprint,
                    displayUUID: image.displayUUID,
                    displayScale: image.displayScale,
                    displayPixelWidth: image.displayPixelWidth,
                    displayPixelHeight: image.displayPixelHeight,
                    cursorLocation: image.cursorLocation,
                    cursorDisplayID: image.cursorDisplayID,
                    cursorOnSelectedDisplay: image.cursorOnSelectedDisplay
                )
            } else {
                normalizedImage = image
            }
            let diff = reference.meanAbsoluteDifference(to: normalizedImage.fingerprint)
            let changed = normalizedImage.fingerprint.isChanged(comparedTo: reference, threshold: effectiveThreshold)
            let acquired = await makeFallbackFrame(image: normalizedImage, changed: changed, difference: diff)
            return changed ? .changed(acquired) : .unchanged(acquired)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func makeFallbackFrame(image: CapturedImage, changed: Bool, difference: Double) async -> AcquiredFrame {
        var identity: CaptureIdentity?
        if continuousAvailable {
            let expectedIdentity = source.currentCaptureIdentity
            if let latest = await source.latestFrame(maxAge: nil),
               matchesIdentity(latest, expected: expectedIdentity) {
                lastStreamSequence = max(lastStreamSequence, latest.sequence)
                let frameIdentity = CaptureIdentity(
                    generation: latest.displayGeneration,
                    displayID: latest.displayID
                )
                lastStreamIdentity = frameIdentity
                identity = frameIdentity
            } else if let expectedIdentity {
                identity = expectedIdentity
            }
        }
        let resolvedIdentity = identity ?? CaptureIdentity(generation: 0, displayID: image.displayID)
        lastStreamIdentity = resolvedIdentity
        return AcquiredFrame(
            image: image,
            source: .screenshotFallback,
            sequence: lastStreamSequence,
            changed: changed,
            changeDifference: difference,
            displayGeneration: resolvedIdentity.generation,
            displayID: resolvedIdentity.displayID,
            processedAt: clock.now(),
            presentationTimeSeconds: nil
        )
    }

    private func recordStreamFrame(_ frame: StreamFrame) -> AcquiredFrame {
        lastStreamSequence = max(lastStreamSequence, frame.sequence)
        lastStreamIdentity = CaptureIdentity(
            generation: frame.displayGeneration,
            displayID: frame.displayID
        )
        return AcquiredFrame(
            image: frame.image,
            source: .continuousStream,
            sequence: frame.sequence,
            changed: frame.changed,
            changeDifference: frame.changeDifference,
            displayGeneration: frame.displayGeneration,
            displayID: frame.displayID,
            processedAt: frame.processedAt,
            presentationTimeSeconds: frame.presentationTimeSeconds
        )
    }

    private func matchesIdentity(_ frame: StreamFrame, expected: CaptureIdentity?) -> Bool {
        guard let expected else { return true }
        return frame.displayGeneration == expected.generation && frame.displayID == expected.displayID
    }
}
