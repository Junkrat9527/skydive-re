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
                        }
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
                        }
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

/// <summary>屏幕录制：按设置帧率抓帧生成 MJPEG AVI，可选同步录制麦克风/系统音频为 WAV（按分段时长切分）。</summary>
public sealed class ScreenRecorder : IDisposable
{
    private readonly ScreenCaptureService _capture;
    private CancellationTokenSource? _cts;
    private Task? _task;
    private AviMjpegWriter? _writer;
    private AudioCapture? _audio;
    private readonly List<string> _outputs = new();
    private DateTimeOffset _startedAt;
    public bool IsRecording => _task is { IsCompleted: false };
    public string LastStatus { get; private set; } = "";
    public event Action<string>? StatusChanged;
    public IReadOnlyList<string> Outputs => _outputs;

    public ScreenRecorder(ScreenCaptureService capture) => _capture = capture;

    public void Start(SkydiveRESettings settings)
    {
        if (IsRecording) return;
        var dir = settings.EffectiveRecordingsDirectory;
        Directory.CreateDirectory(dir);
        var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
        _outputs.Clear();
        var fps = Math.Clamp(settings.RecordFPS, 1, 60);
        var mode = settings.DisplaySelectionMode;
        var uuid = settings.DisplayUUID;
        var includeCursor = settings.CompositeVideoCursor;
        var quality = Math.Clamp(settings.RecordQuality, 0.1, 1.0);
        var longEdge = settings.RecordingResolution.TargetLongEdge();
        if (longEdge == 0) longEdge = 4096;
        var rotation = settings.SplitLongRecordings ? TimeSpan.FromMinutes(Math.Max(1, settings.RecordingRotationMinutes)) : TimeSpan.MaxValue;
        var audioMode = settings.RecordingAudioMode;
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        _startedAt = DateTimeOffset.UtcNow;
        StatusChanged?.Invoke("录制启动中…");
        _task = Task.Run(async () =>
        {
            try
            {
                var segment = 1;
                while (!ct.IsCancellationRequested)
                {
                    var videoPath = Path.Combine(dir, $"screen-{stamp}-{segment:00}.avi");
                    CaptureFrame? firstFrame = null;
                    try { firstFrame = _capture.Capture(mode, uuid, includeCursor, longEdge, quality); } catch { }
                    if (firstFrame is null || firstFrame.Jpeg.Length == 0)
                    {
                        LastStatus = "录制失败：无法抓取屏幕";
                        StatusChanged?.Invoke(LastStatus);
                        break;
                    }
                    using var writer = new AviMjpegWriter(videoPath, firstFrame.PixelWidth, firstFrame.PixelHeight, fps);
                    _writer = writer;
                    writer.AddFrame(firstFrame.Jpeg);
                    AudioCapture? audio = null;
                    try
                    {
                        if (audioMode != RecordingAudioMode.None)
                        {
                            audio = new AudioCapture { MixToSingle = settings.RecordingMixToSingleTrack };
                            audio.Start(audioMode.IncludesMicrophone(), audioMode.IncludesSystem(),
                                settings.RecordingMicGain, settings.RecordingSystemGain, settings.RecordingMixToSingleTrack,
                                settings.AudioInputDevice);
                            _audio = audio;
                        }
                        var frameInterval = TimeSpan.FromSeconds(1.0 / fps);
                        var segStart = DateTimeOffset.UtcNow;
                        while (!ct.IsCancellationRequested && DateTimeOffset.UtcNow - segStart < rotation)
                        {
                            var tick = DateTimeOffset.UtcNow;
                            var frame = _capture.Capture(mode, uuid, includeCursor, longEdge, quality);
                            if (frame.PixelWidth != firstFrame.PixelWidth || frame.PixelHeight != firstFrame.PixelHeight)
                            {
                                // 显示模式切换导致尺寸变化：结束当前段重新开文件
                                break;
                            }
                            writer.AddFrame(frame.Jpeg);
                            var elapsed = DateTimeOffset.UtcNow - tick;
                            var wait = frameInterval - elapsed;
                            if (wait > TimeSpan.Zero) await Task.Delay(wait, ct).ConfigureAwait(false);
                        }
                    }
                    finally
                    {
                        audio?.Stop();
                        writer.Dispose();
                        if (audio is not null)
                        {
                            foreach (var (label, wav) in audio.BuildWavOutputs())
                            {
                                var wavPath = Path.Combine(dir, $"screen-{stamp}-{segment:00}-{label}.wav");
                                File.WriteAllBytes(wavPath, wav);
                                _outputs.Add(wavPath);
                            }
                            audio.Dispose();
                            _audio = null;
                        }
                        _writer = null;
                    }
                    _outputs.Add(videoPath);
                    LastStatus = $"已保存视频 {videoPath}" + (audioMode == RecordingAudioMode.None ? "" : "（音频为并排 WAV，尚未封装 H.264/AAC MP4）");
                    StatusChanged?.Invoke(LastStatus);
                    segment++;
                    if (!settings.SplitLongRecordings) break;
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                LastStatus = "录制失败：" + ex.Message;
                StatusChanged?.Invoke(LastStatus);
            }
        }, ct);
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
        _audio?.Dispose();
    }
}
