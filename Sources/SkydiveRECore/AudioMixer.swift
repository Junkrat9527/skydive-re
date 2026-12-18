import Foundation
import AVFoundation
import CoreMedia

/// 未压缩 PCM 音频块（交错 Float32 采样，可离线构造与断言）。
public struct AudioPCMChunk: Equatable, Sendable {
    public var sampleRate: Double
    public var channelCount: Int
    /// 交错排列：L R L R ...（长度 = frameCount * channelCount）。
    public var samples: [Float]
    /// 展示时间戳（秒）；混音输出由帧计数推导，严格单调递增。
    public var timestamp: Double

    public init(sampleRate: Double, channelCount: Int, samples: [Float], timestamp: Double = 0) {
        self.sampleRate = sampleRate
        self.channelCount = max(0, channelCount)
        self.samples = samples
        self.timestamp = timestamp
    }

    public var frameCount: Int {
        channelCount > 0 ? samples.count / channelCount : 0
    }

    public static func silence(sampleRate: Double, channelCount: Int, frames: Int, timestamp: Double = 0) -> AudioPCMChunk {
        AudioPCMChunk(
            sampleRate: sampleRate,
            channelCount: channelCount,
            samples: [Float](repeating: 0, count: max(0, frames) * max(0, channelCount)),
            timestamp: timestamp
        )
    }
}

/// 混音音频源。
public enum AudioMixerSource: String, Hashable, Sendable {
    case microphone
    case system
}

/// 混音器配置：统一转换到 48kHz stereo Float32，按各源增益混合并防削波。
public struct AudioMixerConfiguration: Equatable, Sendable {
    public var sampleRate: Double
    public var channelCount: Int
    public var sources: Set<AudioMixerSource>
    public var micGain: Double
    public var systemGain: Double

    public init(
        sampleRate: Double = 48000,
        channelCount: Int = 2,
        sources: Set<AudioMixerSource>,
        micGain: Double = 1.0,
        systemGain: Double = 1.0
    ) {
        self.sampleRate = max(8000, min(192000, sampleRate))
        self.channelCount = max(1, min(2, channelCount))
        self.sources = sources
        self.micGain = AudioMixerConfiguration.clampGain(micGain)
        self.systemGain = AudioMixerConfiguration.clampGain(systemGain)
    }

    public static func clampGain(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return max(0.0, min(2.0, value))
    }

    public func gain(for source: AudioMixerSource) -> Float {
        Float(source == .microphone ? micGain : systemGain)
    }
}

/// 将任意 PCM 块转换到目标采样率/声道数。
/// 声道映射（单声道→立体声复制、立体声→单声道平均）为确定性实现；
/// 采样率转换使用 AVAudioConverter 做持久流式重采样。
public final class AudioFormatNormalizer {
    public let targetSampleRate: Double
    public let targetChannelCount: Int
    private var converter: AVAudioConverter?
    private var converterSourceRate: Double = 0
    private var converterChannelCount: Int = 0

    public init(targetSampleRate: Double, targetChannelCount: Int) {
        self.targetSampleRate = targetSampleRate
        self.targetChannelCount = max(1, targetChannelCount)
    }

    public func normalize(_ chunk: AudioPCMChunk) -> AudioPCMChunk? {
        guard chunk.sampleRate > 0, chunk.channelCount > 0, chunk.frameCount > 0 else { return nil }
        let mapped = mapChannels(chunk)
        guard let mapped, mapped.frameCount > 0 else { return nil }
        if abs(mapped.sampleRate - targetSampleRate) < 0.001 {
            var result = mapped
            result.timestamp = chunk.timestamp
            return result
        }
        guard let resampled = resample(mapped) else { return nil }
        var result = resampled
        result.timestamp = chunk.timestamp
        return result
    }

    private func mapChannels(_ chunk: AudioPCMChunk) -> AudioPCMChunk? {
        let frames = chunk.frameCount
        let srcChannels = chunk.channelCount
        let dstChannels = targetChannelCount
        if srcChannels == dstChannels {
            return chunk
        }
        var out = [Float](repeating: 0, count: frames * dstChannels)
        if dstChannels == 1 {
            // 下混为单声道：所有声道取平均
            for frame in 0..<frames {
                var sum: Float = 0
                for ch in 0..<srcChannels { sum += chunk.samples[frame * srcChannels + ch] }
                out[frame] = sum / Float(srcChannels)
            }
        } else if dstChannels == 2 {
            if srcChannels == 1 {
                for frame in 0..<frames {
                    let v = chunk.samples[frame]
                    out[frame * 2] = v
                    out[frame * 2 + 1] = v
                }
            } else {
                // 多声道→立体声：取前两个声道；不足补零
                for frame in 0..<frames {
                    out[frame * 2] = chunk.samples[frame * srcChannels]
                    out[frame * 2 + 1] = chunk.samples[frame * srcChannels + 1]
                }
            }
        } else {
            for frame in 0..<frames {
                for ch in 0..<min(srcChannels, dstChannels) {
                    out[frame * dstChannels + ch] = chunk.samples[frame * srcChannels + ch]
                }
            }
        }
        return AudioPCMChunk(sampleRate: chunk.sampleRate, channelCount: dstChannels, samples: out, timestamp: chunk.timestamp)
    }

    private func resample(_ chunk: AudioPCMChunk) -> AudioPCMChunk? {
        let channels = targetChannelCount
        guard let inFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: chunk.sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: true
        ), let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: true
        ) else { return nil }

        if converter == nil || abs(converterSourceRate - chunk.sampleRate) > 0.001 || converterChannelCount != channels {
            converter = AVAudioConverter(from: inFormat, to: outFormat)
            converterSourceRate = chunk.sampleRate
            converterChannelCount = channels
        }
        guard let converter,
              let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(chunk.frameCount)) else {
            return nil
        }
        inBuffer.frameLength = AVAudioFrameCount(chunk.frameCount)
        if let dst = inBuffer.floatChannelData?[0] {
            chunk.samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    dst.update(from: base, count: chunk.samples.count)
                }
            }
        }
        let ratio = targetSampleRate / chunk.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(chunk.frameCount) * ratio)) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: outBuffer, error: &conversionError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inBuffer
        }
        if conversionError != nil { return nil }
        switch status {
        case .haveData, .inputRanDry, .endOfStream:
            break
        case .error:
            return nil
        @unknown default:
            return nil
        }
        let outFrames = Int(outBuffer.frameLength)
        guard outFrames > 0, let ptr = outBuffer.floatChannelData?[0] else { return nil }
        let samples = Array(UnsafeBufferPointer(start: ptr, count: outFrames * channels))
        return AudioPCMChunk(sampleRate: targetSampleRate, channelCount: channels, samples: samples)
    }
}

/// 软件混音器：多路 PCM 入队（各自归一化到 48k stereo），按帧对齐混合、按增益缩放、硬限幅防削波。
/// 输出时间戳由已输出帧数推导（0, n/sr, 2n/sr...），严格单调递增。
public final class AudioMixer {
    public let configuration: AudioMixerConfiguration
    private var expectedSources: Set<AudioMixerSource>
    private var queues: [AudioMixerSource: [Float]] = [:]
    private var normalizers: [AudioMixerSource: AudioFormatNormalizer] = [:]
    private var outputFrameCursor: Int = 0
    /// 单路队列最多保留约 30 秒，防止上游卡死导致内存无限增长。
    private let maxQueuedFrames: Int
    private let lock = NSLock()

    public init(configuration: AudioMixerConfiguration) {
        self.configuration = configuration
        self.expectedSources = configuration.sources
        self.maxQueuedFrames = Int(configuration.sampleRate * 30)
    }

    public var activeSources: Set<AudioMixerSource> {
        lock.lock()
        defer { lock.unlock() }
        return expectedSources
    }

    public var pendingFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        return expectedSources.map { (queues[$0]?.count ?? 0) / configuration.channelCount }.min() ?? 0
    }

    public func queuedFrames(for source: AudioMixerSource) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return (queues[source]?.count ?? 0) / configuration.channelCount
    }

    /// 入队一个音频块。空块/未启用的源会被忽略并返回 false。
    @discardableResult
    public func ingest(_ chunk: AudioPCMChunk, source: AudioMixerSource) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard expectedSources.contains(source) else { return false }
        guard chunk.frameCount > 0 else { return false }
        let normalizer = normalizers[source] ?? AudioFormatNormalizer(
            targetSampleRate: configuration.sampleRate,
            targetChannelCount: configuration.channelCount
        )
        normalizers[source] = normalizer
        guard let normalized = normalizer.normalize(chunk), normalized.frameCount > 0 else { return false }
        var queue = queues[source] ?? []
        queue.append(contentsOf: normalized.samples)
        if queue.count / configuration.channelCount > maxQueuedFrames {
            let dropFrames = queue.count / configuration.channelCount - maxQueuedFrames
            queue.removeFirst(min(queue.count, dropFrames * configuration.channelCount))
        }
        queues[source] = queue
        return true
    }

    /// 禁用某个源（例如系统音频启动失败时让麦克风继续单独输出）；同时清空该源缓冲。
    public func disableSource(_ source: AudioMixerSource) {
        lock.lock()
        defer { lock.unlock() }
        expectedSources.remove(source)
        queues.removeValue(forKey: source)
    }

    /// 严格取块：所有启用的源都必须有数据才出块（用于实时双源对齐）。
    public func drain(maxFrames: Int = 4096) -> AudioPCMChunk? {
        lock.lock()
        defer { lock.unlock() }
        return drainLocked(maxFrames: maxFrames, allowUnderrun: false)
    }

    /// 收尾取块：允许某个源缺数据时用静音补齐，直到至少一个源还有余量。
    public func flush(maxFrames: Int = 4096) -> AudioPCMChunk? {
        lock.lock()
        defer { lock.unlock() }
        return drainLocked(maxFrames: maxFrames, allowUnderrun: true)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        queues.removeAll()
        normalizers.removeAll()
        outputFrameCursor = 0
    }

    private func drainLocked(maxFrames: Int, allowUnderrun: Bool) -> AudioPCMChunk? {
        let channels = configuration.channelCount
        guard !expectedSources.isEmpty else { return nil }
        var minAvailable = Int.max
        var maxAvailable = 0
        for source in expectedSources {
            let available = (queues[source]?.count ?? 0) / channels
            minAvailable = min(minAvailable, available)
            maxAvailable = max(maxAvailable, available)
        }
        let frames: Int
        if allowUnderrun {
            guard maxAvailable > 0 else { return nil }
            frames = min(max(1, maxFrames), maxAvailable)
        } else {
            guard minAvailable > 0 else { return nil }
            frames = min(max(1, maxFrames), minAvailable)
        }
        var out = [Float](repeating: 0, count: frames * channels)
        for source in expectedSources {
            let gain = configuration.gain(for: source)
            let queue = queues[source] ?? []
            let available = queue.count / channels
            let takeFrames = min(frames, available)
            let takeCount = takeFrames * channels
            if takeCount > 0 {
                if gain != 1.0 {
                    for i in 0..<takeCount { out[i] += queue[i] * gain }
                } else {
                    for i in 0..<takeCount { out[i] += queue[i] }
                }
                if takeCount >= queue.count {
                    queues[source] = []
                } else {
                    queues[source] = Array(queue.dropFirst(takeCount))
                }
            }
        }
        for i in out.indices {
            if out[i] > 1.0 { out[i] = 1.0 }
            else if out[i] < -1.0 { out[i] = -1.0 }
        }
        let timestamp = Double(outputFrameCursor) / configuration.sampleRate
        outputFrameCursor += frames
        return AudioPCMChunk(
            sampleRate: configuration.sampleRate,
            channelCount: channels,
            samples: out,
            timestamp: timestamp
        )
    }
}

// MARK: - 系统/麦克风采集格式适配

public enum AudioPCMChunkAdapter {
    /// 从 CMSampleBuffer（SCStream `.audio` 输出）提取交错 Float32 PCM。
    public static func from(sampleBuffer: CMSampleBuffer) -> AudioPCMChunk? {
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return nil }
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return nil }
        let asbd = asbdPtr.pointee
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        let channels = Int(asbd.mChannelsPerFrame)
        guard frames > 0, channels > 0, asbd.mSampleRate > 0 else { return nil }
        let bits = Int(asbd.mBitsPerChannel)
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let supported: Bool
        if isFloat {
            supported = (bits == 32 || bits == 64)
        } else {
            supported = (bits == 16 || bits == 32)
        }
        guard supported else { return nil }

        var needed = 0
        let queryStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &needed,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: nil
        )
        guard queryStatus == noErr, needed > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: needed, alignment: 16)
        defer { raw.deallocate() }
        let ablPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var retainedBlock: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: needed,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &retainedBlock
        )
        guard status == noErr else { return nil }
        let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
        var samples = [Float](repeating: 0, count: frames * channels)
        let bytesPerSample = max(1, bits / 8)
        if isNonInterleaved {
            for (channel, buffer) in abl.enumerated() where channel < channels {
                guard let data = buffer.mData else { continue }
                let count = min(frames, Int(buffer.mDataByteSize) / bytesPerSample)
                for i in 0..<count {
                    samples[i * channels + channel] = decodeSample(data: data, index: i, isFloat: isFloat, bits: bits)
                }
            }
        } else {
            guard let buffer = abl.first, let data = buffer.mData else { return nil }
            let count = min(frames * channels, Int(buffer.mDataByteSize) / bytesPerSample)
            for i in 0..<count {
                samples[i] = decodeSample(data: data, index: i, isFloat: isFloat, bits: bits)
            }
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        return AudioPCMChunk(
            sampleRate: asbd.mSampleRate,
            channelCount: channels,
            samples: samples,
            timestamp: pts.isFinite ? pts : 0
        )
    }

    /// 从 AVAudioEngine tap 的 AVAudioPCMBuffer 提取交错 Float32 PCM。
    public static func from(buffer: AVAudioPCMBuffer) -> AudioPCMChunk? {
        let frames = Int(buffer.frameLength)
        let format = buffer.format
        let channels = Int(format.channelCount)
        guard frames > 0, channels > 0, format.sampleRate > 0 else { return nil }
        var samples = [Float](repeating: 0, count: frames * channels)
        let interleaved = format.isInterleaved
        switch format.commonFormat {
        case .pcmFormatFloat32:
            guard let data = buffer.floatChannelData else { return nil }
            if interleaved {
                let count = frames * channels
                samples.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress?.update(from: data[0], count: count)
                }
            } else {
                for ch in 0..<channels {
                    for i in 0..<frames { samples[i * channels + ch] = data[ch][i] }
                }
            }
        case .pcmFormatInt16:
            guard let data = buffer.int16ChannelData else { return nil }
            if interleaved {
                for i in 0..<frames {
                    for ch in 0..<channels {
                        samples[i * channels + ch] = Float(data[0][i * channels + ch]) / 32768.0
                    }
                }
            } else {
                for ch in 0..<channels {
                    for i in 0..<frames {
                        samples[i * channels + ch] = Float(data[ch][i]) / 32768.0
                    }
                }
            }
        case .pcmFormatInt32:
            guard let data = buffer.int32ChannelData else { return nil }
            if interleaved {
                for i in 0..<frames {
                    for ch in 0..<channels {
                        samples[i * channels + ch] = Float(data[0][i * channels + ch]) / 2147483648.0
                    }
                }
            } else {
                for ch in 0..<channels {
                    for i in 0..<frames {
                        samples[i * channels + ch] = Float(data[ch][i]) / 2147483648.0
                    }
                }
            }
        default:
            return nil
        }
        return AudioPCMChunk(sampleRate: format.sampleRate, channelCount: channels, samples: samples)
    }

    private static func decodeSample(data: UnsafeMutableRawPointer, index: Int, isFloat: Bool, bits: Int) -> Float {
        if isFloat {
            if bits == 32 {
                return data.assumingMemoryBound(to: Float32.self)[index]
            }
            return Float(data.assumingMemoryBound(to: Float64.self)[index])
        }
        if bits == 16 {
            return Float(data.assumingMemoryBound(to: Int16.self)[index]) / 32768.0
        }
        return Float(data.assumingMemoryBound(to: Int32.self)[index]) / 2147483648.0
    }
}

public enum AudioSampleBufferFactory {
    /// 把统一格式（交错 Float32）PCM 块封装成 CMSampleBuffer，供 AVAssetWriterInput（AAC 输出）追加。
    public static func makeSampleBuffer(
        from chunk: AudioPCMChunk,
        presentationTime: CMTime,
        formatDescription: CMAudioFormatDescription? = nil
    ) -> CMSampleBuffer? {
        let frames = chunk.frameCount
        guard frames > 0, chunk.channelCount > 0, chunk.sampleRate > 0 else { return nil }
        let channels = chunk.channelCount
        let sampleRate = chunk.sampleRate
        let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        let formatDesc: CMAudioFormatDescription?
        if let formatDescription {
            formatDesc = formatDescription
        } else {
            formatDesc = makeFormatDescription(sampleRate: sampleRate, channels: channels)
        }
        guard let formatDesc else { return nil }
        let byteCount = chunk.samples.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }
        let copyStatus = chunk.samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard copyStatus == noErr else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleSize = Int(bytesPerFrame)
        var sampleBuffer: CMSampleBuffer?
        let timingStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: frames,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard timingStatus == noErr else { return nil }
        return sampleBuffer
    }

    public static func makeFormatDescription(sampleRate: Double, channels: Int) -> CMAudioFormatDescription? {
        guard channels > 0, sampleRate > 0 else { return nil }
        let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        var description: CMAudioFormatDescription?
        let status: OSStatus = withUnsafePointer(to: &asbd) { asbdPtr in
            withUnsafePointer(to: &layout) { layoutPtr in
                CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    asbd: asbdPtr,
                    layoutSize: MemoryLayout<AudioChannelLayout>.size,
                    layout: layoutPtr,
                    magicCookieSize: 0,
                    magicCookie: nil,
                    extensions: nil,
                    formatDescriptionOut: &description
                )
            }
        }
        guard status == noErr else { return nil }
        return description
    }
}
