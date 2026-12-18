using System.Runtime.InteropServices;
using SharpGen.Runtime;
using SkydiveRE.Core;
using Vortice.MediaFoundation;

namespace SkydiveRE.Windows.Native;

public enum Mp4AudioTrackKind
{
    Mic,
    System,
    Mixed
}

/// <summary>
/// Media Foundation Sink Writer 封装：把 NV12 视频编码为 H.264/HEVC、PCM16k 音频编码为 AAC，封装进 MP4。
/// 任何初始化/写入失败都会向调用方抛出/返回错误，由录制器回退到 MJPEG AVI + WAV（绝不假装 MP4 成功）。
/// </summary>
public sealed class Mp4SinkWriter : IDisposable
{
    private static readonly object StartupLock = new();
    private static bool _mfStarted;

    private readonly object _sync = new();
    private IMFSinkWriter? _writer;
    private readonly int _videoStream;
    private readonly List<(Mp4AudioTrackKind Kind, int StreamIndex, long SamplesWritten)> _audio = new();
    private readonly int _width;
    private readonly int _height;
    private bool _completed;
    private bool _disposed;

    public string FilePath { get; }
    public RecordingCodec Codec { get; }
    public bool CodecFallbackUsed { get; }
    public string CodecFallbackMessage { get; private set; }
    public string? LastError { get; private set; }
    public int AudioTrackCount => _audio.Count;

    private Mp4SinkWriter(string path, IMFSinkWriter writer, int videoStream,
        List<(Mp4AudioTrackKind Kind, int StreamIndex, long SamplesWritten)> audio,
        int width, int height, RecordingCodec codec, bool fallbackUsed, string fallbackMessage)
    {
        FilePath = path;
        _writer = writer;
        _videoStream = videoStream;
        _audio = audio;
        _width = width;
        _height = height;
        Codec = codec;
        CodecFallbackUsed = fallbackUsed;
        CodecFallbackMessage = fallbackMessage;
    }

    /// <summary>尝试创建 MP4 写入器；HEVC 不可用时自动尝试 H.264，并明确报告回退。</summary>
    public static bool TryCreate(
        Func<RecordingCodec, string> pathSelector,
        int width,
        int height,
        int framesPerSecond,
        double quality,
        RecordingCodec requestedCodec,
        IReadOnlyList<Mp4AudioTrackKind> audioTracks,
        out Mp4SinkWriter? sinkWriter,
        out RecordingCodec actualCodec,
        out bool codecFallbackUsed,
        out string error)
    {
        sinkWriter = null;
        actualCodec = requestedCodec;
        codecFallbackUsed = false;
        error = "";
        width = Math.Max(2, width & ~1);
        height = Math.Max(2, height & ~1);
        framesPerSecond = Math.Clamp(framesPerSecond, 1, 60);
        var fps = framesPerSecond;

        var firstError = "";
        var hevcPath = pathSelector(RecordingCodec.Hevc);
        if (requestedCodec == RecordingCodec.Hevc)
        {
            if (TryCreateInternal(hevcPath, width, height, fps, quality, RecordingCodec.Hevc, audioTracks, out var hevcWriter, out firstError))
            {
                sinkWriter = hevcWriter;
                actualCodec = RecordingCodec.Hevc;
                return true;
            }
            TryDeleteQuietly(hevcPath);
        }

        var h264Path = pathSelector(RecordingCodec.H264);
        if (TryCreateInternal(h264Path, width, height, fps, quality, RecordingCodec.H264, audioTracks, out var h264Writer, out var h264Error))
        {
            sinkWriter = h264Writer;
            actualCodec = RecordingCodec.H264;
            if (requestedCodec == RecordingCodec.Hevc)
            {
                codecFallbackUsed = true;
                var decision = RecordingCodecPolicy.Resolve(RecordingCodec.Hevc, hevcAvailable: false);
                h264Writer!.CodecFallbackMessage = decision.Message + (string.IsNullOrWhiteSpace(firstError) ? "" : "（HEVC 初始化错误：" + AppConfig.SanitizeForLog(firstError) + "）");
            }
            return true;
        }

        error = string.IsNullOrWhiteSpace(h264Error) ? firstError : h264Error;
        TryDeleteQuietly(h264Path);
        return false;
    }

    private static bool TryCreateInternal(
        string path,
        int width,
        int height,
        int fps,
        double quality,
        RecordingCodec codec,
        IReadOnlyList<Mp4AudioTrackKind> audioTracks,
        out Mp4SinkWriter? sinkWriter,
        out string error)
    {
        sinkWriter = null;
        error = "";
        IMFMediaType? videoOut = null, videoIn = null;
        IMFAttributes? writerAttributes = null;
        var audioTypes = new List<(Mp4AudioTrackKind Kind, IMFMediaType OutType, IMFMediaType InType)>();
        try
        {
            EnsureMediaFoundation();
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            TryDeleteQuietly(path);

            writerAttributes = MediaFactory.MFCreateAttributes(2);
            writerAttributes.Set(SinkWriterAttributeKeys.ReadwriteEnableHardwareTransforms, true).CheckError();
            writerAttributes.Set(SinkWriterAttributeKeys.LowLatency, false).CheckError();

            var writer = MediaFactory.MFCreateSinkWriterFromURL(path, null, writerAttributes);
            try
            {
                var bitRate = RecordingVideoSpec.ComputeBitRate(quality, width, height, codec);
                videoOut = CreateVideoOutputType(width, height, fps, bitRate, codec);
                videoIn = CreateVideoInputType(width, height, fps);
                var videoStream = writer.AddStream(videoOut);
                writer.SetInputMediaType(videoStream, videoIn, null);

                // 输入/输出类型在 SetInputMediaType 后由 SinkWriter 内部保留引用，可安全释放。
                videoOut.Dispose();
                videoOut = null;
                videoIn.Dispose();
                videoIn = null;

                var audioStreams = new List<(Mp4AudioTrackKind Kind, int StreamIndex, long SamplesWritten)>();
                foreach (var kind in audioTracks)
                {
                    var outType = CreateAudioOutputType();
                    var inType = CreateAudioInputType();
                    audioTypes.Add((kind, outType, inType));
                    var index = writer.AddStream(outType);
                    writer.SetInputMediaType(index, inType, null);
                    audioStreams.Add((kind, index, 0));
                }

                writer.BeginWriting();
                sinkWriter = new Mp4SinkWriter(path, writer, videoStream, audioStreams, width, height, codec, false, "");
                return true;
            }
            catch
            {
                try { writer.Dispose(); } catch { }
                throw;
            }
        }
        catch (Exception ex)
        {
            error = ex.Message;
            return false;
        }
        finally
        {
            videoOut?.Dispose();
            videoIn?.Dispose();
            writerAttributes?.Dispose();
            foreach (var (_, outType, inType) in audioTypes)
            {
                try { outType.Dispose(); } catch { }
                try { inType.Dispose(); } catch { }
            }
        }
    }

    private static void EnsureMediaFoundation()
    {
        lock (StartupLock)
        {
            if (_mfStarted) return;
            MediaFactory.MFStartup(false).CheckError();
            _mfStarted = true;
        }
    }

    private static IMFMediaType CreateVideoOutputType(int width, int height, int fps, int bitRate, RecordingCodec codec)
    {
        var type = MediaFactory.MFCreateMediaType();
        var subtype = codec == RecordingCodec.Hevc ? VideoFormatGuids.Hevc : VideoFormatGuids.H264;
        type.Set(MediaTypeAttributeKeys.MajorType, MediaTypeGuids.Video).CheckError();
        type.Set(MediaTypeAttributeKeys.Subtype, subtype).CheckError();
        type.Set(MediaTypeAttributeKeys.AvgBitrate, (uint)Math.Max(100_000, bitRate)).CheckError();
        type.Set(MediaTypeAttributeKeys.InterlaceMode, (uint)2).CheckError(); // Progressive
        MediaFactory.MFSetAttributeSize(type, MediaTypeAttributeKeys.FrameSize, (uint)width, (uint)height).CheckError();
        MediaFactory.MFSetAttributeRatio(type, MediaTypeAttributeKeys.FrameRate, (uint)fps, 1).CheckError();
        MediaFactory.MFSetAttributeRatio(type, MediaTypeAttributeKeys.PixelAspectRatio, 1, 1).CheckError();
        return type;
    }

    private static IMFMediaType CreateVideoInputType(int width, int height, int fps)
    {
        var type = MediaFactory.MFCreateMediaType();
        type.Set(MediaTypeAttributeKeys.MajorType, MediaTypeGuids.Video).CheckError();
        type.Set(MediaTypeAttributeKeys.Subtype, VideoFormatGuids.NV12).CheckError();
        type.Set(MediaTypeAttributeKeys.InterlaceMode, (uint)2).CheckError();
        MediaFactory.MFSetAttributeSize(type, MediaTypeAttributeKeys.FrameSize, (uint)width, (uint)height).CheckError();
        MediaFactory.MFSetAttributeRatio(type, MediaTypeAttributeKeys.FrameRate, (uint)fps, 1).CheckError();
        MediaFactory.MFSetAttributeRatio(type, MediaTypeAttributeKeys.PixelAspectRatio, 1, 1).CheckError();
        type.Set(MediaTypeAttributeKeys.DefaultStride, (uint)width).CheckError();
        return type;
    }

    // AAC 编码器对 44.1/48kHz 支持最稳妥；调用方传入 16kHz 单声道 PCM16，写入前升采样为 48kHz 双声道。
    private const int AudioSampleRate = 48000;
    private const int AudioChannels = 2;
    private const int AudioBitsPerSample = 16;

    private static IMFMediaType CreateAudioOutputType()
    {
        var type = MediaFactory.MFCreateMediaType();
        type.Set(MediaTypeAttributeKeys.MajorType, MediaTypeGuids.Audio).CheckError();
        type.Set(MediaTypeAttributeKeys.Subtype, AudioFormatGuids.Aac).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioSamplesPerSecond, (uint)AudioSampleRate).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioNumChannels, (uint)AudioChannels).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioBitsPerSample, (uint)AudioBitsPerSample).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioBlockAlignment, (uint)(AudioChannels * AudioBitsPerSample / 8)).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioAvgBytesPerSecond, (uint)24000).CheckError(); // ~192 kbps AAC
        return type;
    }

    private static IMFMediaType CreateAudioInputType()
    {
        var type = MediaFactory.MFCreateMediaType();
        type.Set(MediaTypeAttributeKeys.MajorType, MediaTypeGuids.Audio).CheckError();
        type.Set(MediaTypeAttributeKeys.Subtype, AudioFormatGuids.Pcm).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioSamplesPerSecond, (uint)AudioSampleRate).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioNumChannels, (uint)AudioChannels).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioBitsPerSample, (uint)AudioBitsPerSample).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioBlockAlignment, (uint)(AudioChannels * AudioBitsPerSample / 8)).CheckError();
        type.Set(MediaTypeAttributeKeys.AudioAvgBytesPerSecond, (uint)(AudioSampleRate * AudioChannels * AudioBitsPerSample / 8)).CheckError();
        return type;
    }

    public void WriteVideo(byte[] nv12, long timestamp100ns, long duration100ns)
    {
        if (_disposed) throw new ObjectDisposedException(nameof(Mp4SinkWriter));
        var expected = _width * _height * 3 / 2;
        if (nv12.Length < expected)
            throw new ArgumentException($"NV12 帧长度不足：{nv12.Length} < {expected}", nameof(nv12));
        lock (_sync)
        {
            var writer = _writer ?? throw new InvalidOperationException("MP4 写入器已关闭");
            using var sample = MediaFactory.MFCreateSample();
            using var buffer = MediaFactory.MFCreateMemoryBuffer(expected);
            CopyToBuffer(buffer, nv12, expected);
            sample.AddBuffer(buffer);
            sample.SampleTime = timestamp100ns;
            sample.SampleDuration = duration100ns;
            writer.WriteSample(_videoStream, sample);
        }
    }

    public void WriteAudio(Mp4AudioTrackKind kind, byte[] pcm16, long timestamp100ns, long duration100ns)
    {
        if (_disposed) throw new ObjectDisposedException(nameof(Mp4SinkWriter));
        if (pcm16.Length == 0) return;
        lock (_sync)
        {
            var writer = _writer ?? throw new InvalidOperationException("MP4 写入器已关闭");
            var found = false;
            for (var i = 0; i < _audio.Count; i++)
            {
                if (_audio[i].Kind != kind) continue;
                found = true;
                var pcm48kStereo = Upsample16kMonoTo48kStereo(pcm16);
                using var sample = MediaFactory.MFCreateSample();
                using var buffer = MediaFactory.MFCreateMemoryBuffer(pcm48kStereo.Length);
                CopyToBuffer(buffer, pcm48kStereo, pcm48kStereo.Length);
                sample.AddBuffer(buffer);
                sample.SampleTime = timestamp100ns;
                sample.SampleDuration = duration100ns;
                writer.WriteSample(_audio[i].StreamIndex, sample);
                _audio[i] = (_audio[i].Kind, _audio[i].StreamIndex, _audio[i].SamplesWritten + pcm48kStereo.Length / (AudioChannels * AudioBitsPerSample / 8));
                break;
            }
            if (!found)
                throw new InvalidOperationException($"MP4 写入器没有音频轨道 {kind}");
        }
    }

    /// <summary>把 16kHz 单声道 PCM16 线性升采样为 48kHz 双声道（供 AAC 编码器稳定初始化）。</summary>
    public static byte[] Upsample16kMonoTo48kStereo(byte[] pcm16)
    {
        var samples = pcm16.Length / 2;
        var output = new byte[samples * 3 * 2 * 2];
        var o = 0;
        for (var i = 0; i < samples; i++)
        {
            var cur = (short)(pcm16[i * 2] | (pcm16[i * 2 + 1] << 8));
            var next = i + 1 < samples ? (short)(pcm16[(i + 1) * 2] | (pcm16[(i + 1) * 2 + 1] << 8)) : cur;
            for (var k = 0; k < 3; k++)
            {
                var value = k == 0 ? cur : k == 1 ? (short)((2 * cur + next) / 3) : (short)((cur + 2 * next) / 3);
                output[o++] = (byte)(value & 0xFF);
                output[o++] = (byte)((value >> 8) & 0xFF);
                output[o++] = (byte)(value & 0xFF);
                output[o++] = (byte)((value >> 8) & 0xFF);
            }
        }
        return output;
    }

    private static void CopyToBuffer(IMFMediaBuffer buffer, byte[] data, int length)
    {
        buffer.Lock(out var ptr, out _, out _);
        try
        {
            Marshal.Copy(data, 0, ptr, length);
        }
        finally
        {
            buffer.Unlock();
        }
        buffer.CurrentLength = length;
    }

    /// <summary>收尾写文件索引；失败会记录 LastError 并返回 false。</summary>
    public bool Complete(out string error)
    {
        lock (_sync)
        {
            if (_completed)
            {
                error = LastError ?? "";
                return string.IsNullOrEmpty(LastError);
            }
            _completed = true;
            try
            {
                if (_writer is null) throw new InvalidOperationException("MP4 写入器未创建");
                _writer.Finalize();
                _writer.Dispose();
                _writer = null;
                if (!string.IsNullOrEmpty(LastError))
                {
                    error = LastError;
                    return false;
                }
                error = "";
                return true;
            }
            catch (Exception ex)
            {
                LastError = AppConfig.SanitizeForLog(ex.Message);
                error = LastError;
                try { _writer?.Dispose(); } catch { }
                _writer = null;
                return false;
            }
        }
    }

    /// <summary>录制线程写坏时标记失败，阻止 Complete 误报成功。</summary>
    public void Fail(string reason)
    {
        lock (_sync)
        {
            if (string.IsNullOrEmpty(LastError)) LastError = AppConfig.SanitizeForLog(reason);
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        if (!_completed)
        {
            var ok = Complete(out _);
            if (!ok)
            {
                try { if (File.Exists(FilePath)) File.Delete(FilePath); } catch { }
            }
        }
    }

    private static void TryDeleteQuietly(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }
}
