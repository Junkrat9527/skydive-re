using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using NAudio.Wave;
using SkydiveRE.Core;

namespace SkydiveRE.Windows.Native;

/// <summary>最小可用 AVI (MJPEG) 视频写入器：输出可播放的 .avi，不依赖 Media Foundation 编解码器。</summary>
public sealed class AviMjpegWriter : IDisposable
{
    private readonly FileStream _fs;
    private readonly BinaryWriter _w;
    private readonly int _width;
    private readonly int _height;
    private readonly int _fps;
    private readonly List<(uint Offset, uint Size)> _index = new();
    private readonly long _moviDataStart;
    private long _riffSizePos;
    private long _moviSizePos;
    private long _avihTotalFramesPos;
    private long _strhLengthPos;
    private int _frames;
    private bool _closed;

    public string FilePath { get; }

    public AviMjpegWriter(string path, int width, int height, int fps)
    {
        FilePath = path;
        _width = Math.Max(16, width - width % 2);
        _height = Math.Max(16, height - height % 2);
        _fps = Math.Clamp(fps, 1, 60);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        _fs = new FileStream(path, FileMode.Create, FileAccess.ReadWrite, FileShare.Read);
        _w = new BinaryWriter(_fs, Encoding.ASCII, leaveOpen: true);
        WriteHeaders();
        _moviDataStart = _fs.Position + 4; // after 'movi' fourcc
    }

    private void WriteHeaders()
    {
        _w.Write(Encoding.ASCII.GetBytes("RIFF"));
        _riffSizePos = _fs.Position;
        _w.Write(0u);
        _w.Write(Encoding.ASCII.GetBytes("AVI "));
        _w.Write(Encoding.ASCII.GetBytes("LIST"));
        var hdrlSizePos = _fs.Position;
        _w.Write(0u);
        _w.Write(Encoding.ASCII.GetBytes("hdrl"));

        _w.Write(Encoding.ASCII.GetBytes("avih"));
        _w.Write(56u);
        _w.Write((uint)(1_000_000 / _fps));
        _w.Write((uint)(_width * _height * 3 * _fps / 8));
        _w.Write(0u);
        _w.Write(0x10u); // AVIF_HASINDEX
        _avihTotalFramesPos = _fs.Position;
        _w.Write(0u);
        _w.Write(0u);
        _w.Write(1u);
        _w.Write((uint)(_width * _height * 3));
        _w.Write((uint)_width);
        _w.Write((uint)_height);
        for (var i = 0; i < 4; i++) _w.Write(0u);

        _w.Write(Encoding.ASCII.GetBytes("LIST"));
        var strlSizePos = _fs.Position;
        _w.Write(0u);
        _w.Write(Encoding.ASCII.GetBytes("strl"));
        _w.Write(Encoding.ASCII.GetBytes("strh"));
        _w.Write(56u);
        _w.Write(Encoding.ASCII.GetBytes("vids"));
        _w.Write(Encoding.ASCII.GetBytes("MJPG"));
        _w.Write(0u);
        _w.Write(0u);
        _w.Write(0u);
        _w.Write(1u);
        _w.Write((uint)_fps);
        _w.Write(0u);
        _strhLengthPos = _fs.Position;
        _w.Write(0u);
        _w.Write(0u);
        _w.Write(0xFFFFFFFFu);
        _w.Write(0u);
        _w.Write((ushort)0);
        _w.Write((ushort)0);
        _w.Write((short)0);
        _w.Write((short)0);
        _w.Write((short)_width);
        _w.Write((short)_height);

        _w.Write(Encoding.ASCII.GetBytes("strf"));
        _w.Write(40u);
        _w.Write(40u);
        _w.Write(_width);
        _w.Write(_height);
        _w.Write((ushort)1);
        _w.Write((ushort)24);
        _w.Write(Encoding.ASCII.GetBytes("MJPG"));
        _w.Write((uint)(_width * _height * 3));
        _w.Write(0);
        _w.Write(0);
        _w.Write(0u);
        _w.Write(0u);

        var strlEnd = _fs.Position;
        _fs.Position = strlSizePos;
        _w.Write((uint)(strlEnd - strlSizePos - 4));
        _fs.Position = strlEnd;
        var hdrlEnd = _fs.Position;
        _fs.Position = hdrlSizePos;
        _w.Write((uint)(hdrlEnd - hdrlSizePos - 4));
        _fs.Position = hdrlEnd;

        _w.Write(Encoding.ASCII.GetBytes("LIST"));
        _moviSizePos = _fs.Position;
        _w.Write(0u);
        _w.Write(Encoding.ASCII.GetBytes("movi"));
    }

    public void AddFrame(byte[] jpeg)
    {
        if (_closed) return;
        if (jpeg.Length == 0) return;
        var chunkPos = _fs.Position;
        _w.Write(Encoding.ASCII.GetBytes("00dc"));
        _w.Write((uint)jpeg.Length);
        _w.Write(jpeg);
        if ((jpeg.Length & 1) == 1) _w.Write((byte)0);
        _index.Add(((uint)(chunkPos - _moviDataStart), (uint)jpeg.Length));
        _frames++;
    }

    public void Dispose()
    {
        if (_closed) return;
        _closed = true;
        var moviEnd = _fs.Position;
        _fs.Position = _moviSizePos;
        _w.Write((uint)(moviEnd - _moviSizePos - 4));
        _fs.Position = moviEnd;

        _w.Write(Encoding.ASCII.GetBytes("idx1"));
        _w.Write((uint)(_index.Count * 16));
        foreach (var (offset, size) in _index)
        {
            _w.Write(Encoding.ASCII.GetBytes("00dc"));
            _w.Write(0x10u);
            _w.Write(offset);
            _w.Write(size);
        }
        var end = _fs.Position;
        _fs.Position = _riffSizePos;
        _w.Write((uint)(end - 8));
        _fs.Position = _avihTotalFramesPos;
        _w.Write((uint)_frames);
        _fs.Position = _strhLengthPos;
        _w.Write((uint)_frames);
        _fs.Flush();
        _w.Dispose();
        _fs.Dispose();
    }
}

/// <summary>麦克风 / 系统回环音频采集，混音为 16k 单声道 16-bit PCM 并写 WAV。</summary>
public sealed class AudioCapture : IDisposable
{
    private WaveInEvent? _mic;
    private WasapiLoopbackCapture? _loopback;
    private readonly object _mixLock = new();
    private readonly List<float> _micSamples = new();
    private readonly List<float> _systemSamples = new();
    private readonly List<float> _mixSamples = new();
    private readonly List<float> _micLive = new();
    private readonly List<float> _sysLive = new();
    private int _micLiveOffset;
    private int _sysLiveOffset;
    private const int LiveQueueCapSamples = 16000 * 10;
    private bool _running;
    public double MicGain { get; set; } = 1.0;
    public double SystemGain { get; set; } = 1.0;
    public bool MixToSingle { get; set; } = true;
    public bool IncludeMic { get; set; }
    public bool IncludeSystem { get; set; }
    public string? Error { get; private set; }

    public void Start(bool includeMic, bool includeSystem, double micGain, double systemGain, bool mixToSingle, string? preferredMicName = null)
    {
        Stop();
        IncludeMic = includeMic;
        IncludeSystem = includeSystem;
        MicGain = Math.Clamp(micGain, 0, 2);
        SystemGain = Math.Clamp(systemGain, 0, 2);
        MixToSingle = mixToSingle;
        Error = null;
        lock (_mixLock)
        {
            _micSamples.Clear();
            _systemSamples.Clear();
            _mixSamples.Clear();
            _micLive.Clear();
            _sysLive.Clear();
            _micLiveOffset = 0;
            _sysLiveOffset = 0;
        }
        if (!includeMic && !includeSystem) return;
        _running = true;
        if (includeMic)
        {
            try
            {
                var deviceNumber = FindInputDevice(preferredMicName);
                _mic = new WaveInEvent
                {
                    WaveFormat = new WaveFormat(16000, 16, 1),
                    BufferMilliseconds = 50,
                    NumberOfBuffers = 4,
                    DeviceNumber = deviceNumber
                };
                _mic.DataAvailable += (_, e) =>
                {
                    var samples = Pcm16ToFloat(e.Buffer, e.BytesRecorded);
                    lock (_mixLock)
                    {
                        foreach (var s in samples)
                        {
                            var v = s * (float)MicGain;
                            _micSamples.Add(v);
                            if (MixToSingle) _mixSamples.Add(v);
                            _micLive.Add(v);
                        }
                        if (_micLive.Count - _micLiveOffset > LiveQueueCapSamples)
                            _micLiveOffset = _micLive.Count - LiveQueueCapSamples;
                    }
                };
                _mic.StartRecording();
            }
            catch (Exception ex)
            {
                Error = "麦克风采集启动失败：" + ex.Message;
                _mic?.Dispose();
                _mic = null;
            }
        }
        if (includeSystem)
        {
            try
            {
                _loopback = new WasapiLoopbackCapture();
                var inFormat = _loopback.WaveFormat;
                _loopback.DataAvailable += (_, e) =>
                {
                    var converted = ConvertLoopbackTo16kMono(e.Buffer, e.BytesRecorded, inFormat);
                    lock (_mixLock)
                    {
                        foreach (var s in converted)
                        {
                            var v = s * (float)SystemGain;
                            _systemSamples.Add(v);
                            if (MixToSingle) _mixSamples.Add(v);
                            _sysLive.Add(v);
                        }
                        if (_sysLive.Count - _sysLiveOffset > LiveQueueCapSamples)
                            _sysLiveOffset = _sysLive.Count - LiveQueueCapSamples;
                    }
                };
                _loopback.StartRecording();
            }
            catch (Exception ex)
            {
                Error = (Error is null ? "" : Error + "；") + "系统声音采集启动失败：" + ex.Message;
                _loopback?.Dispose();
                _loopback = null;
            }
        }
    }

    public void Stop()
    {
        _running = false;
        try { _mic?.StopRecording(); } catch { }
        try { _loopback?.StopRecording(); } catch { }
        _mic?.Dispose();
        _loopback?.Dispose();
        _mic = null;
        _loopback = null;
    }

    /// <summary>
    /// 实时读取固定帧数（16k 单声道 PCM16）供 MP4 音频编码线程使用；同时启用 mic/system 时按采样点对齐混音，
    /// 任一轨不足则补静音。与 WAV 的离线输出互不影响。
    /// </summary>
    public byte[] ReadLivePcm16k(int sampleCount, bool mic, bool system)
    {
        sampleCount = Math.Max(0, sampleCount);
        var pcm = new byte[sampleCount * 2];
        if (sampleCount == 0) return pcm;
        lock (_mixLock)
        {
            for (var i = 0; i < sampleCount; i++)
            {
                var sum = 0f;
                if (mic && _micLiveOffset < _micLive.Count) sum += _micLive[_micLiveOffset++];
                if (system && _sysLiveOffset < _sysLive.Count) sum += _sysLive[_sysLiveOffset++];
                var v = (short)Math.Clamp((int)Math.Round(sum * 32767f), short.MinValue, short.MaxValue);
                pcm[i * 2] = (byte)(v & 0xFF);
                pcm[i * 2 + 1] = (byte)((v >> 8) & 0xFF);
            }
            if (_micLiveOffset > 16000)
            {
                _micLive.RemoveRange(0, _micLiveOffset);
                _micLiveOffset = 0;
            }
            if (_sysLiveOffset > 16000)
            {
                _sysLive.RemoveRange(0, _sysLiveOffset);
                _sysLiveOffset = 0;
            }
        }
        return pcm;
    }

    public int LiveBufferedCount(bool mic, bool system)
    {
        lock (_mixLock)
        {
            var micLeft = mic ? Math.Max(0, _micLive.Count - _micLiveOffset) : 0;
            var sysLeft = system ? Math.Max(0, _sysLive.Count - _sysLiveOffset) : 0;
            return Math.Max(micLeft, sysLeft);
        }
    }

    public byte[] GetMixedPcm16k()
    {
        lock (_mixLock)
        {
            var source = MixToSingle ? _mixSamples : (_micSamples.Count >= _systemSamples.Count ? _micSamples : _systemSamples);
            var pcm = new byte[source.Count * 2];
            for (var i = 0; i < source.Count; i++)
            {
                var v = (short)Math.Clamp((int)Math.Round(source[i] * 32767), short.MinValue, short.MaxValue);
                pcm[i * 2] = (byte)(v & 0xFF);
                pcm[i * 2 + 1] = (byte)((v >> 8) & 0xFF);
            }
            return pcm;
        }
    }

    public IReadOnlyList<(string Label, byte[] Wav)> BuildWavOutputs()
    {
        var result = new List<(string, byte[])>();
        lock (_mixLock)
        {
            if (MixToSingle)
            {
                if (_mixSamples.Count > 0) result.Add(("mix", WAVBuilder.Wav16kMono(ToPcm(_mixSamples))));
            }
            else
            {
                if (IncludeMic && _micSamples.Count > 0) result.Add(("mic", WAVBuilder.Wav16kMono(ToPcm(_micSamples))));
                if (IncludeSystem && _systemSamples.Count > 0) result.Add(("system", WAVBuilder.Wav16kMono(ToPcm(_systemSamples))));
            }
        }
        return result;
    }

    private static byte[] ToPcm(List<float> samples)
    {
        var pcm = new byte[samples.Count * 2];
        for (var i = 0; i < samples.Count; i++)
        {
            var v = (short)Math.Clamp((int)Math.Round(samples[i] * 32767), short.MinValue, short.MaxValue);
            pcm[i * 2] = (byte)(v & 0xFF);
            pcm[i * 2 + 1] = (byte)((v >> 8) & 0xFF);
        }
        return pcm;
    }

    private static float[] Pcm16ToFloat(byte[] buffer, int bytes)
    {
        var count = bytes / 2;
        var result = new float[count];
        for (var i = 0; i < count; i++)
        {
            var s = (short)(buffer[i * 2] | (buffer[i * 2 + 1] << 8));
            result[i] = s / 32768f;
        }
        return result;
    }

    /// <summary>把任意 WASAPI 混音格式下混/线性重采样为 16k 单声道 float。</summary>
    private static float[] ConvertLoopbackTo16kMono(byte[] buffer, int bytes, WaveFormat format)
    {
        var channels = Math.Max(1, format.Channels);
        var bits = format.BitsPerSample;
        var bytesPerSample = Math.Max(1, bits / 8);
        var frameSize = bytesPerSample * channels;
        if (frameSize <= 0) return Array.Empty<float>();
        var frames = bytes / frameSize;
        if (frames == 0) return Array.Empty<float>();
        var mono = new float[frames];
        for (var i = 0; i < frames; i++)
        {
            double sum = 0;
            for (var ch = 0; ch < channels; ch++)
            {
                var offset = i * frameSize + ch * bytesPerSample;
                if (format.Encoding == WaveFormatEncoding.IeeeFloat && bits == 32)
                    sum += BitConverter.ToSingle(buffer, offset);
                else if (bits == 16)
                    sum += (short)(buffer[offset] | (buffer[offset + 1] << 8)) / 32768.0;
                else if (bits == 32)
                    sum += BitConverter.ToInt32(buffer, offset) / 2147483648.0;
                else sum += 0;
            }
            mono[i] = (float)(sum / channels);
        }
        var srcRate = Math.Max(8000, format.SampleRate);
        if (srcRate == 16000) return mono;
        var ratio = (double)srcRate / 16000.0;
        var outCount = Math.Max(1, (int)Math.Round(mono.Length / ratio));
        var output = new float[outCount];
        for (var i = 0; i < outCount; i++)
        {
            var srcPos = i * ratio;
            var i0 = (int)Math.Floor(srcPos);
            var i1 = Math.Min(mono.Length - 1, i0 + 1);
            if (i0 >= mono.Length) { output[i] = 0; continue; }
            var t = (float)(srcPos - i0);
            output[i] = mono[i0] * (1 - t) + mono[Math.Min(mono.Length - 1, i1)] * t;
        }
        return output;
    }

    private static int FindInputDevice(string? preferred)
    {
        if (string.IsNullOrWhiteSpace(preferred)) return 0;
        try
        {
            for (var i = 0; i < WaveIn.DeviceCount; i++)
            {
                var caps = WaveIn.GetCapabilities(i);
                if (caps.ProductName.Contains(preferred, StringComparison.OrdinalIgnoreCase)) return i;
            }
        }
        catch { }
        return 0;
    }

    public void Dispose() => Stop();
}

/// <summary>
/// 屏幕录制：优先 Media Foundation Sink Writer 输出 MP4（H.264/HEVC + AAC，支持麦克风/系统声音混音或双音轨、
/// 分辨率/帧率/码率/分片/自动保存）；HEVC 不可用自动回退 H.264 并提示；MP4 初始化失败回退 MJPEG AVI + 并排 WAV。
/// </summary>
public sealed class ScreenRecorder : IDisposable
{
    private readonly ScreenCaptureService _capture;
    private CancellationTokenSource? _cts;
    private Task? _task;
    private AviMjpegWriter? _writer;
    private Mp4SinkWriter? _mp4;
    private AudioCapture? _audio;
    private readonly List<string> _outputs = new();
    private readonly object _outputsLock = new();
    private DateTimeOffset _startedAt;

    public bool IsRecording => _task is { IsCompleted: false };
    public string LastStatus { get; private set; } = "";
    public string LastFallbackMessage { get; private set; } = "";
    public bool LastUsedMp4 { get; private set; }
    public RecordingCodec LastCodec { get; private set; } = RecordingCodec.H264;
    public event Action<string>? StatusChanged;
    public IReadOnlyList<string> Outputs
    {
        get { lock (_outputsLock) return _outputs.ToList(); }
    }

    public ScreenRecorder(ScreenCaptureService capture) => _capture = capture;

    public void Start(SkydiveRESettings settings)
    {
        if (IsRecording) return;
        var dir = settings.EffectiveRecordingsDirectory;
        Directory.CreateDirectory(dir);
        lock (_outputsLock) _outputs.Clear();
        LastFallbackMessage = "";
        LastUsedMp4 = false;
        LastCodec = settings.RecordingCodec;
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        _startedAt = DateTimeOffset.Now;
        SetStatus("录制启动中…");
        _task = Task.Run(() => RunAsync(settings, _startedAt, ct), ct);
    }

    private void SetStatus(string status)
    {
        LastStatus = status;
        StatusChanged?.Invoke(status);
    }

    private void AddOutput(string path)
    {
        lock (_outputsLock) _outputs.Add(path);
    }

    private async Task RunAsync(SkydiveRESettings settings, DateTimeOffset started, CancellationToken ct)
    {
        try
        {
            var mode = settings.DisplaySelectionMode;
            var uuid = settings.DisplayUUID;
            var includeCursor = settings.CompositeVideoCursor;
            var fps = Math.Clamp(settings.RecordFPS, 1, 60);
            var quality = Math.Clamp(settings.RecordQuality, 0.1, 1.0);
            var rotationMinutes = settings.SplitLongRecordings ? Math.Max(1, settings.RecordingRotationMinutes) : 0;
            var audioMode = settings.RecordingAudioMode;
            var audioKinds = BuildAudioKinds(audioMode, settings.RecordingMixToSingleTrack);
            var forceAvi = false;
            var fallbackReason = "";
            var segment = 1;

            while (!ct.IsCancellationRequested)
            {
                var segmentStart = DateTimeOffset.UtcNow;
                var dimensionChanged = false;

                if (!forceAvi)
                {
                    if (!_capture.TryCaptureBgra(mode, uuid, includeCursor, out var raw, out var rawW, out var rawH))
                    {
                        forceAvi = true;
                        fallbackReason = RecordingCodecPolicy.Mp4UnavailableMessage(new InvalidOperationException("无法抓取屏幕原始像素"));
                    }
                    else
                    {
                        var basePlan = RecordingPlan.FromSettings(settings, rawW, rawH, started);
                        Mp4SinkWriter? mp4 = null;
                        RecordingCodec actualCodec = settings.RecordingCodec;
                        var codecFallback = false;
                        string mp4Error;
                        var created = Mp4SinkWriter.TryCreate(
                            codec => (basePlan with { Codec = codec }).Mp4Path(segment),
                            basePlan.OutputWidth,
                            basePlan.OutputHeight,
                            fps,
                            quality,
                            settings.RecordingCodec,
                            audioKinds,
                            out mp4,
                            out actualCodec,
                            out codecFallback,
                            out mp4Error);

                        if (!created || mp4 is null)
                        {
                            forceAvi = true;
                            fallbackReason = RecordingCodecPolicy.Mp4UnavailableMessage(new Exception(string.IsNullOrWhiteSpace(mp4Error) ? "未知错误" : mp4Error));
                            SetStatus(fallbackReason);
                        }
                        else
                        {
                            _mp4 = mp4;
                            var effectivePlan = basePlan with { Codec = actualCodec };
                            var note = effectivePlan.Summary;
                            if (codecFallback)
                            {
                                LastFallbackMessage = mp4.CodecFallbackMessage;
                                note += "；" + mp4.CodecFallbackMessage;
                            }
                            SetStatus("正在录制 MP4：" + note);

                            AudioCapture? audio = null;
                            CancellationTokenSource? segmentCts = null;
                            Task? pump = null;
                            var failed = false;
                            string failure = "";
                            try
                            {
                                if (audioMode != RecordingAudioMode.None)
                                {
                                    audio = new AudioCapture { MixToSingle = settings.RecordingMixToSingleTrack };
                                    audio.Start(audioMode.IncludesMicrophone(), audioMode.IncludesSystem(),
                                        settings.RecordingMicGain, settings.RecordingSystemGain,
                                        settings.RecordingMixToSingleTrack, settings.AudioInputDevice);
                                    _audio = audio;
                                }
                                segmentCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                                if (audio is not null)
                                {
                                    var capture = audio;
                                    var writer = mp4;
                                    pump = Task.Run(() => AudioPumpAsync(writer, capture, audioKinds, segmentCts.Token), CancellationToken.None);
                                }

                                var outW = effectivePlan.OutputWidth;
                                var outH = effectivePlan.OutputHeight;
                                var duration = Math.Max(1, 10_000_000L / fps);
                                var scaled = ScaleBgra(raw, rawW, rawH, outW, outH);
                                var nv12 = Nv12Converter.BgraToNv12(scaled, outW, outH);
                                mp4.WriteVideo(nv12, 0, duration);

                                var sw = Stopwatch.StartNew();
                                long frameIndex = 1;
                                var captureFailures = 0;
                                while (!ct.IsCancellationRequested)
                                {
                                    if (settings.SplitLongRecordings &&
                                        RecordingPlan.ShouldRotate(segmentStart, DateTimeOffset.UtcNow, rotationMinutes))
                                    {
                                        break;
                                    }
                                    var targetTicks = frameIndex * (Stopwatch.Frequency / fps);
                                    var waitTicks = targetTicks - sw.ElapsedTicks;
                                    if (waitTicks > 0)
                                    {
                                        var waitMs = (int)Math.Max(1, Math.Min(1000, waitTicks * 1000 / Stopwatch.Frequency));
                                        await Task.Delay(waitMs, ct).ConfigureAwait(false);
                                    }
                                    if (ct.IsCancellationRequested) break;
                                    if (!_capture.TryCaptureBgra(mode, uuid, includeCursor, out var nextRaw, out var nextW, out var nextH))
                                    {
                                        captureFailures++;
                                        if (captureFailures >= Math.Max(3, fps * 2))
                                        {
                                            failed = true;
                                            failure = "连续抓屏失败，停止当前 MP4 段";
                                            break;
                                        }
                                        frameIndex++;
                                        continue;
                                    }
                                    captureFailures = 0;
                                    if (nextW != rawW || nextH != rawH)
                                    {
                                        dimensionChanged = true;
                                        break;
                                    }
                                    var timestamp = frameIndex * duration;
                                    var frameBgra = ScaleBgra(nextRaw, nextW, nextH, outW, outH);
                                    var frameNv12 = Nv12Converter.BgraToNv12(frameBgra, outW, outH);
                                    mp4.WriteVideo(frameNv12, timestamp, duration);
                                    frameIndex++;
                                }
                            }
                            catch (OperationCanceledException) { }
                            catch (Exception ex)
                            {
                                failed = true;
                                failure = AppConfig.SanitizeForLog(ex.Message);
                                mp4.Fail(failure);
                            }
                            finally
                            {
                                try { segmentCts?.Cancel(); } catch { }
                                // 先停采集，让剩余采样进入队列，再让泵把尾部写完
                                try { audio?.Stop(); } catch { }
                                if (pump is not null)
                                {
                                    try { await pump.ConfigureAwait(false); } catch { }
                                }
                                audio?.Dispose();
                                _audio = null;
                                var ok = mp4.Complete(out var closeError);
                                if (!ok)
                                {
                                    failed = true;
                                    failure = string.IsNullOrWhiteSpace(closeError) ? "MP4 封装收尾失败" : closeError;
                                }
                                mp4.Dispose();
                                _mp4 = null;
                                segmentCts?.Dispose();
                            }

                            if (!failed)
                            {
                                LastUsedMp4 = true;
                                LastCodec = actualCodec;
                                var path = mp4.FilePath;
                                AddOutput(path);
                                var status = $"已保存 MP4（{actualCodec.DisplayName()} + AAC）：{path}";
                                if (codecFallback) status += "；" + mp4.CodecFallbackMessage;
                                if (audio is not null && !string.IsNullOrWhiteSpace(audio.Error)) status += "；音频警告：" + audio.Error;
                                SetStatus(status);
                            }
                            else
                            {
                                LastFallbackMessage = "MP4 录制失败：" + failure + "；后续段落回退为 MJPEG AVI + 并排 WAV。";
                                SetStatus(LastFallbackMessage);
                                forceAvi = true;
                                fallbackReason = LastFallbackMessage;
                                try { if (File.Exists(mp4.FilePath)) File.Delete(mp4.FilePath); } catch { }
                                if (!ct.IsCancellationRequested) { segment++; continue; }
                            }
                        }
                    }
                }

                if (forceAvi)
                {
                    if (ct.IsCancellationRequested) break;
                    var result = await RunAviSegmentAsync(settings, started, segment, ct, fallbackReason).ConfigureAwait(false);
                    if (result.Cancelled) break;
                    dimensionChanged = result.DimensionChanged;
                    if (!result.Ok) break;
                    segment++;
                    if (!settings.SplitLongRecordings && !dimensionChanged) break;
                    continue;
                }

                if (ct.IsCancellationRequested) break;
                if (dimensionChanged) { segment++; continue; }
                if (settings.SplitLongRecordings &&
                    RecordingPlan.ShouldRotate(segmentStart, DateTimeOffset.UtcNow, rotationMinutes))
                {
                    segment++;
                    continue;
                }
                break;
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            SetStatus("录制失败：" + AppConfig.SanitizeForLog(ex.Message));
        }
    }

    private async Task AudioPumpAsync(Mp4SinkWriter writer, AudioCapture audio,
        IReadOnlyList<Mp4AudioTrackKind> kinds, CancellationToken ct)
    {
        const int framesPerChunk = 800; // 50ms @ 16kHz
        const long duration = framesPerChunk * 10_000_000L / 16000;
        var written = new Dictionary<Mp4AudioTrackKind, long>();
        foreach (var kind in kinds) written[kind] = 0;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                try { await Task.Delay(50, ct).ConfigureAwait(false); }
                catch (OperationCanceledException) { break; }
                WriteAudioChunk(writer, audio, kinds, framesPerChunk, duration, written);
            }
            // 收尾：把采集队列剩余采样再写最多 20 个块（约 1 秒），避免截掉尾音
            for (var i = 0; i < 20; i++)
            {
                var any = false;
                foreach (var kind in kinds)
                {
                    var (hasData, _, _) = LiveAvailable(audio, kind);
                    if (hasData) { any = true; break; }
                }
                if (!any) break;
                WriteAudioChunk(writer, audio, kinds, framesPerChunk, duration, written);
            }
        }
        catch (ObjectDisposedException) { }
        catch (Exception ex)
        {
            writer.Fail("音频编码失败：" + AppConfig.SanitizeForLog(ex.Message));
        }
    }

    private static (bool HasData, bool Mic, bool System) LiveAvailable(AudioCapture audio, Mp4AudioTrackKind kind) => kind switch
    {
        Mp4AudioTrackKind.Mic => (audio.LiveBufferedCount(true, false) > 0, true, false),
        Mp4AudioTrackKind.System => (audio.LiveBufferedCount(false, true) > 0, false, true),
        _ => (audio.LiveBufferedCount(true, true) > 0, true, true)
    };

    private static void WriteAudioChunk(Mp4SinkWriter writer, AudioCapture audio, IReadOnlyList<Mp4AudioTrackKind> kinds,
        int framesPerChunk, long duration, Dictionary<Mp4AudioTrackKind, long> written)
    {
        foreach (var kind in kinds)
        {
            var (mic, system) = kind switch
            {
                Mp4AudioTrackKind.Mic => (true, false),
                Mp4AudioTrackKind.System => (false, true),
                _ => (true, true)
            };
            var pcm = audio.ReadLivePcm16k(framesPerChunk, mic, system);
            var count = written.TryGetValue(kind, out var value) ? value : 0;
            var timestamp = count * 10_000_000L / 16000;
            writer.WriteAudio(kind, pcm, timestamp, duration);
            written[kind] = count + framesPerChunk;
        }
    }

    private static List<Mp4AudioTrackKind> BuildAudioKinds(RecordingAudioMode mode, bool mixToSingle)
    {
        if (mode == RecordingAudioMode.None) return new List<Mp4AudioTrackKind>();
        if (mode == RecordingAudioMode.Microphone) return new List<Mp4AudioTrackKind> { Mp4AudioTrackKind.Mic };
        if (mode == RecordingAudioMode.System) return new List<Mp4AudioTrackKind> { Mp4AudioTrackKind.System };
        return mixToSingle
            ? new List<Mp4AudioTrackKind> { Mp4AudioTrackKind.Mixed }
            : new List<Mp4AudioTrackKind> { Mp4AudioTrackKind.Mic, Mp4AudioTrackKind.System };
    }

    private sealed record AviSegmentResult(bool Ok, bool Cancelled, bool DimensionChanged);

    private async Task<AviSegmentResult> RunAviSegmentAsync(SkydiveRESettings settings, DateTimeOffset started,
        int segment, CancellationToken ct, string fallbackMessage)
    {
        var mode = settings.DisplaySelectionMode;
        var uuid = settings.DisplayUUID;
        var includeCursor = settings.CompositeVideoCursor;
        var fps = Math.Clamp(settings.RecordFPS, 1, 60);
        var quality = Math.Clamp(settings.RecordQuality, 0.1, 1.0);
        var audioMode = settings.RecordingAudioMode;
        var longEdge = settings.RecordingResolution.TargetLongEdge();
        if (longEdge <= 0) longEdge = 4096;

        CaptureFrame? firstFrame = null;
        try { firstFrame = _capture.Capture(mode, uuid, includeCursor, longEdge, quality); } catch { }
        if (firstFrame is null || firstFrame.Jpeg.Length == 0)
        {
            SetStatus("录制失败：无法抓取屏幕");
            return new AviSegmentResult(false, false, false);
        }

        var plan = RecordingPlan.FromSettings(settings, firstFrame.PixelWidth, firstFrame.PixelHeight, started);
        Directory.CreateDirectory(plan.SessionDirectory);
        var videoPath = plan.AviPath(segment);
        var dimensionChanged = false;
        var rotationMinutes = settings.SplitLongRecordings ? Math.Max(1, settings.RecordingRotationMinutes) : 0;

        using var writer = new AviMjpegWriter(videoPath, firstFrame.PixelWidth, firstFrame.PixelHeight, fps);
        _writer = writer;
        writer.AddFrame(firstFrame.Jpeg);
        AudioCapture? audio = null;
        string? audioError = null;
        try
        {
            if (audioMode != RecordingAudioMode.None)
            {
                audio = new AudioCapture { MixToSingle = settings.RecordingMixToSingleTrack };
                audio.Start(audioMode.IncludesMicrophone(), audioMode.IncludesSystem(),
                    settings.RecordingMicGain, settings.RecordingSystemGain,
                    settings.RecordingMixToSingleTrack, settings.AudioInputDevice);
                _audio = audio;
                audioError = audio.Error;
            }
            var frameInterval = TimeSpan.FromSeconds(1.0 / fps);
            var segStart = DateTimeOffset.UtcNow;
            while (!ct.IsCancellationRequested)
            {
                if (settings.SplitLongRecordings &&
                    RecordingPlan.ShouldRotate(segStart, DateTimeOffset.UtcNow, rotationMinutes))
                {
                    break;
                }
                var tick = DateTimeOffset.UtcNow;
                var frame = _capture.Capture(mode, uuid, includeCursor, longEdge, quality);
                if (frame.PixelWidth != firstFrame.PixelWidth || frame.PixelHeight != firstFrame.PixelHeight)
                {
                    dimensionChanged = true;
                    break;
                }
                writer.AddFrame(frame.Jpeg);
                var elapsed = DateTimeOffset.UtcNow - tick;
                var wait = frameInterval - elapsed;
                if (wait > TimeSpan.Zero) await Task.Delay(wait, ct).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            SetStatus("AVI 录制失败：" + AppConfig.SanitizeForLog(ex.Message));
            return new AviSegmentResult(false, false, dimensionChanged);
        }
        finally
        {
            audio?.Stop();
            writer.Dispose();
            if (audio is not null)
            {
                foreach (var (label, wav) in audio.BuildWavOutputs())
                {
                    var wavPath = plan.WavPath(segment, label);
                    File.WriteAllBytes(wavPath, wav);
                    AddOutput(wavPath);
                }
                audio.Dispose();
                _audio = null;
            }
            _writer = null;
        }

        AddOutput(videoPath);
        var status = $"已保存 AVI（MJPEG）：{videoPath}";
        if (!string.IsNullOrWhiteSpace(fallbackMessage)) status += "；" + fallbackMessage;
        if (!string.IsNullOrWhiteSpace(audioError)) status += "；音频警告：" + audioError;
        SetStatus(status);
        return new AviSegmentResult(true, ct.IsCancellationRequested, dimensionChanged);
    }

    private static byte[] ScaleBgra(byte[] bgra, int srcW, int srcH, int dstW, int dstH)
    {
        if (srcW == dstW && srcH == dstH) return bgra;
        using var src = new Bitmap(srcW, srcH, PixelFormat.Format32bppRgb);
        var srcRect = new Rectangle(0, 0, srcW, srcH);
        var srcData = src.LockBits(srcRect, ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
        try
        {
            var rowBytes = srcW * 4;
            for (var y = 0; y < srcH; y++)
                Marshal.Copy(bgra, y * rowBytes, srcData.Scan0 + y * srcData.Stride, rowBytes);
        }
        finally { src.UnlockBits(srcData); }

        using var dst = new Bitmap(dstW, dstH, PixelFormat.Format32bppRgb);
        using (var g = Graphics.FromImage(dst))
        {
            g.InterpolationMode = InterpolationMode.Bilinear;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(src, new Rectangle(0, 0, dstW, dstH));
        }
        var result = new byte[dstW * dstH * 4];
        var dstRect = new Rectangle(0, 0, dstW, dstH);
        var dstData = dst.LockBits(dstRect, ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
        try
        {
            var rowBytes = dstW * 4;
            for (var y = 0; y < dstH; y++)
                Marshal.Copy(dstData.Scan0 + y * dstData.Stride, result, y * rowBytes, rowBytes);
        }
        finally { dst.UnlockBits(dstData); }
        return result;
    }

    public async Task StopAsync()
    {
        if (_cts is null) return;
        _cts.Cancel();
        try { if (_task is not null) await _task.ConfigureAwait(false); } catch { }
        _cts.Dispose();
        _cts = null;
        _task = null;
        StatusChanged?.Invoke("录制已停止");
    }

    public void Dispose()
    {
        try { _cts?.Cancel(); } catch { }
        _cts?.Dispose();
        _writer?.Dispose();
        _mp4?.Dispose();
        _audio?.Dispose();
    }
}
