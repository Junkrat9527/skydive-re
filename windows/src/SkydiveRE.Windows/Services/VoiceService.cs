using System.Collections.Concurrent;
using System.Speech.Recognition;
using System.Speech.Synthesis;
using NAudio.Wave;
using SkydiveRE.Core;
using SkydiveRE.Windows.Native;
using Windows.Media.SpeechRecognition;
using WinRtSpeechRecognizer = Windows.Media.SpeechRecognition.SpeechRecognizer;
using Action = System.Action;

namespace SkydiveRE.Windows.Services;

/// <summary>
/// 语音输入输出：按住说话（Ctrl+Shift 或按钮）、三种识别模式（关闭 / Windows 系统语音 / OpenAI 兼容批量 HTTP / 流式 WebSocket），
/// 以及基于系统语音合成的关键结果朗读。系统语音识别/合成优先使用 WinRT 公开 API（SpeechRecognizer / SpeechSynthesizer），
/// 不可用时回退 SAPI；麦克风实时采集走 WASAPI/WaveIn，任何异常都转成中文提示，不影响文字输入。
/// </summary>
public sealed class VoiceService : IDisposable
{
    private readonly Func<SkydiveRESettings> _settings;
    private readonly WorkspaceStore _workspace;
    private readonly object _lock = new();
    private WaveInEvent? _waveIn;
    private MemoryStream? _pcm;
    private StreamingASRSession? _streamSession;
    private readonly ConcurrentQueue<string> _streamFinals = new();
    private string _streamPartial = "";
    private SpeechRecognitionEngine? _systemEngine;
    private WinRtSpeechRecognizer? _winrtRecognizer;
    private SpeechContinuousRecognitionSession? _winrtSession;
    private int _systemGeneration;
    private SystemSpeechBackend _systemBackend = SystemSpeechBackend.None;
    private readonly List<string> _systemTexts = new();
    private CancellationTokenSource? _sessionCts;
    private ASRMode _sessionMode = ASRMode.Off;
    private bool _listening;
    private bool _speaking;
    private SpeechSynthesizer? _synthesizer;
    private WinRtTtsPlayer? _ttsPlayer;
    private string _lastSpoken = "";
    private DateTimeOffset _lastSpokenAt = DateTimeOffset.MinValue;

    public bool IsListening { get { lock (_lock) return _listening; } }
    public bool IsSpeaking { get { lock (_lock) return _speaking; } }
    public SystemSpeechBackend LastSystemRecognitionBackend { get { lock (_lock) return _systemBackend; } }
    public event Action<bool>? ListeningChanged;
    public event Action<string>? PartialTranscript;
    public event Action<string>? FinalTranscript;
    public event Action<string>? Error;
    public event Action<string>? Info;

    public VoiceService(Func<SkydiveRESettings> settings, WorkspaceStore workspace)
    {
        _settings = settings;
        _workspace = workspace;
    }

    public bool IsAvailableForMode(ASRMode mode) => mode switch
    {
        ASRMode.Off => false,
        ASRMode.SystemSpeech => SystemSpeechAvailable(),
        ASRMode.BatchHTTP => !string.IsNullOrWhiteSpace(_settings().ASRBaseURL),
        ASRMode.StreamingWS => !string.IsNullOrWhiteSpace(_settings().ASRWSURL),
        _ => false
    };

    private static bool SystemSpeechAvailable()
    {
        if (WinRtSpeechSupport.HasRecognitionLanguage()) return true;
        try
        {
            var installed = SpeechRecognitionEngine.InstalledRecognizers();
            return installed is { Count: > 0 };
        }
        catch { return false; }
    }

    /// <summary>设置/权限窗口显示的系统语音可用性摘要（WinRT 优先，SAPI 回退）。</summary>
    public string DescribeSystemSpeechStatus() =>
        WinRtSpeechSupport.DescribeAvailability(_settings().ASRLanguage);

    public bool WinRtRecognitionAvailable => WinRtSpeechSupport.HasRecognitionLanguage();
    public bool WinRtSynthesisAvailable => WinRtSpeechSupport.HasSynthesisVoice();

    public void StartPushToTalk()
    {
        var s = _settings();
        var mode = s.ASRMode ?? ASRMode.Off;
        if (mode == ASRMode.Off)
        {
            Error?.Invoke("语音识别未配置：请在 设置 → 语音识别 选择识别方式；当前仍可直接输入文字。");
            return;
        }
        if (mode == ASRMode.SystemSpeech && !SystemSpeechAvailable())
        {
            Error?.Invoke(SystemSpeechPolicy.UnavailableMessage(true));
            return;
        }
        lock (_lock)
        {
            if (_listening) return;
            _listening = true;
            _sessionMode = mode;
            _streamPartial = "";
            while (_streamFinals.TryDequeue(out _)) { }
            _systemTexts.Clear();
            _sessionCts = new CancellationTokenSource();
        }
        ListeningChanged?.Invoke(true);
        Info?.Invoke(mode switch
        {
            ASRMode.SystemSpeech => "正在启动 Windows 系统语音识别…",
            ASRMode.StreamingWS => "正在连接流式语音识别…",
            _ => "正在录音…"
        });
        _ = Task.Run(() => StartSessionAsync(s, mode));
    }

    private async Task StartSessionAsync(SkydiveRESettings s, ASRMode mode)
    {
        try
        {
            if (mode == ASRMode.SystemSpeech)
            {
                await StartSystemRecognizerAsync(s).ConfigureAwait(false);
                return;
            }
            if (mode == ASRMode.StreamingWS)
            {
                try
                {
                    var streamCfg = new StreamingASRConfig
                    {
                        WSURL = string.IsNullOrWhiteSpace(s.ASRWSURL) ? StreamingASRConfig.DefaultWSURL : s.ASRWSURL,
                        SampleRate = s.ASRSampleRate,
                        Format = s.ASRFormat,
                        Channels = s.ASRChannels,
                        TimeoutSeconds = s.ASRTimeoutSeconds,
                        Model = string.IsNullOrWhiteSpace(s.ASRModel) ? StreamingASRConfig.DefaultModel : s.ASRModel
                    };
                    streamCfg.ValidatedURL();
                    var session = new StreamingASRSession(streamCfg);
                    using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(_sessionCts!.Token);
                    connectCts.CancelAfter(TimeSpan.FromSeconds(Math.Min(8, Math.Max(2, s.ASRTimeoutSeconds))));
                    await session.ConnectAsync(connectCts.Token).ConfigureAwait(false);
                    _streamSession = session;
                    _ = Task.Run(() => PumpStreamAsync(session, _sessionCts!.Token));
                }
                catch (Exception ex)
                {
                    if (s.ASRFallbackEnabled && !string.IsNullOrWhiteSpace(s.ASRBaseURL))
                    {
                        Info?.Invoke("流式识别连接失败，将回退为批量识别：" + AppConfig.SanitizeForLog(ex.Message));
                    }
                    else
                    {
                        Error?.Invoke("流式识别连接失败：" + AppConfig.SanitizeForLog(ex.Message));
                        CancelListeningInternal();
                        return;
                    }
                }
            }
            StartMic(s);
        }
        catch (Exception ex)
        {
            Error?.Invoke("启动语音识别失败：" + AppConfig.SanitizeForLog(ex.Message));
            CancelListeningInternal();
        }
    }

    private void StartMic(SkydiveRESettings s)
    {
        var deviceNumber = -1;
        if (!string.IsNullOrWhiteSpace(s.AudioInputDevice))
        {
            for (var i = 0; i < WaveIn.DeviceCount; i++)
            {
                if (WaveInEvent.GetCapabilities(i).ProductName == s.AudioInputDevice) { deviceNumber = i; break; }
            }
        }
        var waveIn = new WaveInEvent
        {
            WaveFormat = new WaveFormat(s.ASRSampleRate, 16, s.ASRChannels),
            BufferMilliseconds = 100,
            DeviceNumber = deviceNumber
        };
        _pcm = new MemoryStream();
        waveIn.DataAvailable += (_, e) =>
        {
            if (e.BytesRecorded <= 0) return;
            lock (_lock) _pcm?.Write(e.Buffer, 0, e.BytesRecorded);
            var session = _streamSession;
            if (session is not null)
            {
                var chunk = new byte[e.BytesRecorded];
                Buffer.BlockCopy(e.Buffer, 0, chunk, 0, e.BytesRecorded);
                _ = Task.Run(async () =>
                {
                    try { await session.SendAudioAsync(chunk).ConfigureAwait(false); }
                    catch { }
                });
            }
        };
        waveIn.RecordingStopped += (_, e) =>
        {
            if (e.Exception is not null) Error?.Invoke("麦克风录音停止：" + AppConfig.SanitizeForLog(e.Exception.Message));
        };
        _waveIn = waveIn;
        try
        {
            waveIn.StartRecording();
            Info?.Invoke("麦克风已开始采集（" + s.ASRSampleRate + "Hz / " + s.ASRChannels + "ch）");
        }
        catch (Exception ex)
        {
            Error?.Invoke("无法打开麦克风（请检查 Windows 隐私设置 → 麦克风权限）：" + AppConfig.SanitizeForLog(ex.Message));
            CancelListeningInternal();
        }
    }

    private async Task StartSystemRecognizerAsync(SkydiveRESettings s)
    {
        string winrtError = "";
        try
        {
            if (WinRtSpeechSupport.TryCreateRecognizer(s.ASRLanguage, out var recognizer, out var languageTag, out winrtError) &&
                recognizer is not null)
            {
                var compile = await recognizer.CompileConstraintsAsync();
                if (compile.Status != SpeechRecognitionResultStatus.Success)
                {
                    winrtError = "听写约束编译失败：" + DescribeRecognitionStatus(compile.Status);
                }
                else
                {
                    var gen = Interlocked.Increment(ref _systemGeneration);
                    var session = recognizer.ContinuousRecognitionSession;
                    var captureGen = gen;
                    session.ResultGenerated += (_, args) => OnWinRtResultGenerated(captureGen, args);
                    session.Completed += (_, args) => OnWinRtCompleted(captureGen, args);
                    lock (_lock)
                    {
                        _winrtRecognizer = recognizer;
                        _winrtSession = session;
                        _systemBackend = SystemSpeechBackend.WinRt;
                    }
                    try
                    {
                        await session.StartAsync();
                    }
                    catch (Exception ex)
                    {
                        winrtError = "WinRT 连续识别启动失败：" + AppConfig.SanitizeForLog(ex.Message);
                        lock (_lock)
                        {
                            if (ReferenceEquals(_winrtRecognizer, recognizer))
                            {
                                _winrtRecognizer = null;
                                _winrtSession = null;
                                _systemBackend = SystemSpeechBackend.None;
                            }
                        }
                        try { recognizer.Dispose(); } catch { }
                        recognizer = null;
                    }
                    if (recognizer is null)
                    {
                        // WinRT 失败 → 落到下方 SAPI 回退
                    }
                    else
                    {
                        if (!IsListening)
                        {
                            await StopWinRtSessionAsync(session).ConfigureAwait(false);
                            Interlocked.Increment(ref _systemGeneration);
                            lock (_lock)
                            {
                                if (ReferenceEquals(_winrtRecognizer, recognizer))
                                {
                                    _winrtRecognizer = null;
                                    _winrtSession = null;
                                    _systemBackend = SystemSpeechBackend.None;
                                }
                            }
                            try { recognizer.Dispose(); } catch { }
                            return;
                        }
                        _workspace.AppendConnectionLog("asr", $"系统语音识别使用 WinRT（{languageTag}）");
                        Info?.Invoke($"正在使用 Windows 系统语音识别（WinRT，{languageTag}）监听…");
                        return;
                    }
                }
                try { recognizer.Dispose(); } catch { }
            }
        }
        catch (Exception ex)
        {
            winrtError = AppConfig.SanitizeForLog(ex.Message);
            lock (_lock)
            {
                var stale = _winrtRecognizer;
                _winrtRecognizer = null;
                _winrtSession = null;
                _systemBackend = SystemSpeechBackend.None;
                try { stale?.Dispose(); } catch { }
            }
        }

        // WinRT 不可用 → SAPI 回退
        try
        {
            StartSapiRecognizer(s);
            if (!string.IsNullOrWhiteSpace(winrtError))
            {
                _workspace.AppendConnectionLog("asr", "WinRT 系统语音识别不可用，已回退 SAPI：" + AppConfig.SanitizeForLog(winrtError));
                Info?.Invoke("WinRT 系统语音识别不可用，已回退 SAPI：" + AppConfig.SanitizeForLog(winrtError));
            }
            else
            {
                _workspace.AppendConnectionLog("asr", "系统语音识别使用 SAPI 回退");
                Info?.Invoke("正在使用 Windows 系统语音识别（SAPI 回退）监听…");
            }
        }
        catch (Exception ex)
        {
            var detail = string.IsNullOrWhiteSpace(winrtError)
                ? AppConfig.SanitizeForLog(ex.Message)
                : AppConfig.SanitizeForLog(winrtError + "；SAPI：" + ex.Message);
            Error?.Invoke(SystemSpeechPolicy.UnavailableMessage(true) + "（" + detail + "）");
            CancelListeningInternal();
        }
    }

    private void OnWinRtResultGenerated(int generation, SpeechContinuousRecognitionResultGeneratedEventArgs args)
    {
        if (generation != Volatile.Read(ref _systemGeneration)) return;
        var result = args.Result;
        if (result is null) return;
        if (result.Status != SpeechRecognitionResultStatus.Success)
        {
            if (result.Status is SpeechRecognitionResultStatus.MicrophoneUnavailable or SpeechRecognitionResultStatus.NetworkFailure)
                Error?.Invoke("系统语音识别错误：" + DescribeRecognitionStatus(result.Status));
            return;
        }
        var text = result.Text?.Trim();
        if (string.IsNullOrWhiteSpace(text)) return;
        string joined;
        lock (_lock)
        {
            if (generation != _systemGeneration) return;
            _systemTexts.Add(text);
            joined = string.Join("", _systemTexts);
        }
        PartialTranscript?.Invoke(joined);
    }

    private void OnWinRtCompleted(int generation, SpeechContinuousRecognitionCompletedEventArgs args)
    {
        if (generation != Volatile.Read(ref _systemGeneration)) return;
        if (args.Status is SpeechRecognitionResultStatus.Success or SpeechRecognitionResultStatus.UserCanceled) return;
        Error?.Invoke("系统语音识别结束：" + DescribeRecognitionStatus(args.Status));
    }

    private static async Task StopWinRtSessionAsync(SpeechContinuousRecognitionSession session)
    {
        var stopTask = Task.Run(async () =>
        {
            try { await session.StopAsync(); } catch { }
        });
        if (await Task.WhenAny(stopTask, Task.Delay(2000)).ConfigureAwait(false) != stopTask)
        {
            try { await session.CancelAsync(); } catch { }
        }
    }

    private static string DescribeRecognitionStatus(SpeechRecognitionResultStatus status) => status switch
    {
        SpeechRecognitionResultStatus.Success => "成功",
        SpeechRecognitionResultStatus.TopicLanguageNotSupported => "系统语音包不支持所选语言",
        SpeechRecognitionResultStatus.GrammarLanguageMismatch => "语法语言不匹配",
        SpeechRecognitionResultStatus.GrammarCompilationFailure => "约束编译失败",
        SpeechRecognitionResultStatus.AudioQualityFailure => "音频质量不足",
        SpeechRecognitionResultStatus.UserCanceled => "已取消",
        SpeechRecognitionResultStatus.TimeoutExceeded => "识别超时",
        SpeechRecognitionResultStatus.NetworkFailure => "在线语音服务网络失败（可检查网络或安装离线语音包）",
        SpeechRecognitionResultStatus.MicrophoneUnavailable => "麦克风不可用（请检查 Windows 隐私设置 → 麦克风）",
        _ => status.ToString()
    };

    private void StartSapiRecognizer(SkydiveRESettings s)
    {
        var installed = SpeechRecognitionEngine.InstalledRecognizers();
        var culture = TryCulture(s.ASRLanguage);
        var info = installed.FirstOrDefault(r => culture is not null && r.Culture.Name.Equals(culture.Name, StringComparison.OrdinalIgnoreCase))
            ?? installed.FirstOrDefault(r => r.Culture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
            ?? installed.FirstOrDefault();
        if (info is null)
        {
            throw new InvalidOperationException("系统未安装可用的 SAPI 语音识别语言包");
        }
        var engine = new SpeechRecognitionEngine(info);
        engine.LoadGrammar(new DictationGrammar());
        engine.SpeechRecognized += (_, e) =>
        {
            var text = e.Result?.Text?.Trim();
            if (!string.IsNullOrWhiteSpace(text))
            {
                string joined;
                lock (_lock)
                {
                    _systemTexts.Add(text);
                    joined = string.Join("", _systemTexts);
                }
                PartialTranscript?.Invoke(joined);
            }
        };
        engine.RecognizeCompleted += (_, e) =>
        {
            if (e.Error is not null) Error?.Invoke("系统语音识别错误：" + e.Error.Message);
        };
        engine.SetInputToDefaultAudioDevice();
        engine.RecognizeAsync(RecognizeMode.Multiple);
        lock (_lock)
        {
            _systemEngine = engine;
            _systemBackend = SystemSpeechBackend.Sapi;
        }
    }

    private async Task PumpStreamAsync(StreamingASRSession session, CancellationToken ct)
    {
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var ev = await session.ReceiveEventAsync(ct).ConfigureAwait(false);
                if (ev is null) break;
                switch (ev.Kind)
                {
                    case StreamingASREventKind.Partial:
                        if (!string.IsNullOrEmpty(ev.Text))
                        {
                            _streamPartial = TranscriptMerger.MergePartial(_streamPartial, ev.Text);
                            PartialTranscript?.Invoke(TranscriptMerger.Merge(string.Join("", _streamFinals), _streamPartial));
                        }
                        break;
                    case StreamingASREventKind.Final:
                        if (!string.IsNullOrEmpty(ev.Text))
                        {
                            _streamFinals.Enqueue(ev.Text);
                            _streamPartial = "";
                            PartialTranscript?.Invoke(TranscriptMerger.Merge(string.Join("", _streamFinals), ""));
                        }
                        break;
                    case StreamingASREventKind.Error:
                        Error?.Invoke("流式识别返回错误：" + (ev.Message ?? "未知错误"));
                        break;
                }
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            if (!ct.IsCancellationRequested)
                Info?.Invoke("流式识别连接中断：" + AppConfig.SanitizeForLog(ex.Message));
        }
    }

    /// <summary>结束按住说话，完成识别并回调最终文本。</summary>
    public async Task StopPushToTalkAsync()
    {
        ASRMode mode;
        WaveInEvent? waveIn;
        StreamingASRSession? streamSession;
        SpeechRecognitionEngine? systemEngine;
        WinRtSpeechRecognizer? winrtRecognizer;
        SpeechContinuousRecognitionSession? winrtSession;
        MemoryStream? pcm;
        CancellationTokenSource? cts;
        lock (_lock)
        {
            if (!_listening) return;
            _listening = false;
            mode = _sessionMode;
            waveIn = _waveIn; _waveIn = null;
            streamSession = _streamSession; _streamSession = null;
            systemEngine = _systemEngine; _systemEngine = null;
            winrtRecognizer = _winrtRecognizer; _winrtRecognizer = null;
            winrtSession = _winrtSession; _winrtSession = null;
            pcm = _pcm; _pcm = null;
            cts = _sessionCts; _sessionCts = null;
        }
        ListeningChanged?.Invoke(false);
        try
        {
            if (mode == ASRMode.SystemSpeech)
            {
                if (winrtSession is not null)
                {
                    await StopWinRtSessionAsync(winrtSession).ConfigureAwait(false);
                    // 给 WinRT 留一点时间投递最后一条识别结果
                    await Task.Delay(250).ConfigureAwait(false);
                }
                if (winrtRecognizer is not null || winrtSession is not null)
                {
                    Interlocked.Increment(ref _systemGeneration);
                    lock (_lock) _systemBackend = SystemSpeechBackend.None;
                    try { winrtRecognizer?.Dispose(); } catch { }
                }
                if (systemEngine is not null)
                {
                    try
                    {
                        systemEngine.RecognizeAsyncStop();
                        await Task.Delay(350).ConfigureAwait(false);
                    }
                    catch { }
                    try { systemEngine.Dispose(); } catch { }
                    lock (_lock) _systemBackend = SystemSpeechBackend.None;
                }
                string text;
                lock (_lock) text = string.Join("", _systemTexts).Trim();
                if (text.Length == 0)
                {
                    Error?.Invoke("没有识别到语音内容，请靠近麦克风再试一次。");
                    return;
                }
                FinalTranscript?.Invoke(text);
                return;
            }

            try { waveIn?.StopRecording(); } catch { }
            try { waveIn?.Dispose(); } catch { }

            var s = _settings();
            var pcmBytes = pcm?.ToArray() ?? Array.Empty<byte>();
            try { pcm?.Dispose(); } catch { }

            if (mode == ASRMode.StreamingWS && streamSession is not null)
            {
                try
                {
                    using var endCts = new CancellationTokenSource(TimeSpan.FromSeconds(Math.Clamp(s.ASRTimeoutSeconds, 2, 30)));
                    await streamSession.SendEndAsync(endCts.Token).ConfigureAwait(false);
                    // 等待收尾事件，最多到超时
                    var deadline = DateTimeOffset.UtcNow.AddSeconds(Math.Clamp(s.ASRTimeoutSeconds, 2, 30));
                    while (DateTimeOffset.UtcNow < deadline)
                    {
                        if (cts is not null && cts.IsCancellationRequested) break;
                        _streamPartial = _streamPartial.Trim();
                        if (_streamFinals.Count > 0 && string.IsNullOrEmpty(_streamPartial)) break;
                        try { await Task.Delay(120).ConfigureAwait(false); } catch { break; }
                    }
                }
                catch { }
                try { await streamSession.DisposeAsync().ConfigureAwait(false); } catch { }
                var merged = TranscriptMerger.Merge(string.Join("", _streamFinals), _streamPartial).Trim();
                if (merged.Length > 0)
                {
                    FinalTranscript?.Invoke(merged);
                    return;
                }
                if (!s.ASRFallbackEnabled || string.IsNullOrWhiteSpace(s.ASRBaseURL))
                {
                    Error?.Invoke("流式识别没有返回文本，且未启用批量回退。");
                    return;
                }
                Info?.Invoke("流式识别未返回结果，正在回退批量识别…");
            }

            if (mode == ASRMode.BatchHTTP || mode == ASRMode.StreamingWS)
            {
                await TranscribeBatchAsync(s, pcmBytes).ConfigureAwait(false);
            }
        }
        finally
        {
            try { cts?.Cancel(); cts?.Dispose(); } catch { }
        }
    }

    private async Task TranscribeBatchAsync(SkydiveRESettings s, byte[] pcm)
    {
        if (pcm.Length < 320)
        {
            Error?.Invoke("录音时间太短，没有可识别的语音。");
            return;
        }
        if (string.IsNullOrWhiteSpace(s.ASRBaseURL))
        {
            Error?.Invoke("未配置批量识别接口地址（设置 → 语音识别 → Base URL）。");
            return;
        }
        try
        {
            var cfg = new ASRConfig
            {
                BaseURL = s.ASRBaseURL,
                Model = s.ASRModel,
                APIKey = string.IsNullOrWhiteSpace(s.ASRAPIKey) ? null : s.ASRAPIKey,
                Language = s.ASRLanguage,
                TimeoutSeconds = s.ASRTimeoutSeconds
            };
            cfg.ValidateBaseURL();
            if (string.IsNullOrWhiteSpace(cfg.Model))
            {
                Error?.Invoke("未配置 ASR 模型名称（设置 → 语音识别 → 模型）。");
                return;
            }
            var wav = WAVBuilder.Wav(pcm, s.ASRSampleRate, s.ASRChannels, 16);
            var client = new ASRClient(cfg);
            var result = await client.TranscribeAsync(wav).ConfigureAwait(false);
            var text = result.Text.Trim();
            if (text.Length == 0)
            {
                Error?.Invoke("语音识别返回空文本。");
                return;
            }
            var elapsedText = result.Elapsed.HasValue ? result.Elapsed.Value.ToString("F2", System.Globalization.CultureInfo.InvariantCulture) : "?";
            _workspace.AppendConnectionLog("asr", $"批量识别成功 {result.Text.Length} 字 ({elapsedText}s)");
            FinalTranscript?.Invoke(text);
        }
        catch (OperationCanceledException)
        {
            Error?.Invoke("语音识别超时或已取消。");
        }
        catch (Exception ex)
        {
            var msg = AppConfig.SanitizeForLog(ex.Message, s.ASRAPIKey);
            _workspace.AppendConnectionLog("asr", "批量识别失败：" + msg);
            Error?.Invoke("语音识别失败：" + msg);
        }
    }

    private void CancelListeningInternal()
    {
        WinRtSpeechRecognizer? winrtRecognizer = null;
        SpeechContinuousRecognitionSession? winrtSession = null;
        lock (_lock)
        {
            _listening = false;
            try { _waveIn?.StopRecording(); _waveIn?.Dispose(); } catch { }
            _waveIn = null;
            _pcm?.Dispose(); _pcm = null;
            try { _systemEngine?.Dispose(); } catch { }
            _systemEngine = null;
            winrtRecognizer = _winrtRecognizer;
            winrtSession = _winrtSession;
            _winrtRecognizer = null;
            _winrtSession = null;
            _systemBackend = SystemSpeechBackend.None;
            Interlocked.Increment(ref _systemGeneration);
            try { _sessionCts?.Cancel(); } catch { }
            _sessionCts?.Dispose(); _sessionCts = null;
            if (_streamSession is not null) { try { _streamSession.Close(); } catch { } _streamSession = null; }
        }
        if (winrtSession is not null)
        {
            _ = Task.Run(async () =>
            {
                try { await winrtSession.CancelAsync(); } catch { }
            });
        }
        try { winrtRecognizer?.Dispose(); } catch { }
        ListeningChanged?.Invoke(false);
    }

    private static System.Globalization.CultureInfo? TryCulture(string? name)
    {
        try { return string.IsNullOrWhiteSpace(name) ? null : System.Globalization.CultureInfo.GetCultureInfo(name); }
        catch { return null; }
    }

    public void StopSpeaking()
    {
        try { _ttsPlayer?.Stop(); } catch { }
        try { _synthesizer?.SpeakAsyncCancelAll(); } catch { }
        lock (_lock) _speaking = false;
    }

    /// <summary>按策略朗读任务最终结果；只朗读清洗后的关键文本，不朗读动作协议/JSON。</summary>
    public void SpeakTaskResult(string taskStatus, string? finalMessage, SpeechTaskOrigin origin)
    {
        var s = _settings();
        var kind = SpeechEventClassifier.Classify(taskStatus, finalMessage);
        if (kind is null) return;
        var decision = SpeechOutputPolicyEvaluator.Decide(s.SpeechOutputPolicy, origin, kind.Value, IsListening, false);
        if (!decision.ShouldSpeak)
        {
            _workspace.AppendAudit("speech-skip", $"未朗读：{decision.SkipReason?.DisplayText()}");
            return;
        }
        SpeakText(SpeechTextSanitizer.Sanitize(finalMessage, s.SpeechMaxChars), s, force: true);
    }

    public void SpeakNotification(string text)
    {
        var s = _settings();
        if (s.SpeechOutputPolicy == SpeechOutputPolicy.Off) return;
        SpeakText(SpeechTextSanitizer.Sanitize(text, s.SpeechMaxChars), s, force: false);
    }

    private void SpeakText(string text, SkydiveRESettings s, bool force)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        if (!force && SpeechOutputPolicyEvaluator.Decide(s.SpeechOutputPolicy, SpeechTaskOrigin.Text, SpeechEventKind.FinalAnswer, IsListening, false).ShouldSpeak == false)
            return;
        var now = DateTimeOffset.UtcNow;
        if (text == _lastSpoken && now - _lastSpokenAt < TimeSpan.FromSeconds(3)) return;
        _lastSpoken = text;
        _lastSpokenAt = now;
        _ = SpeakTextAsync(text, s);
    }

    private async Task SpeakTextAsync(string text, SkydiveRESettings s)
    {
        try
        {
            if (_ttsPlayer is null)
            {
                _ttsPlayer = new WinRtTtsPlayer();
                _ttsPlayer.Completed += () => { lock (_lock) _speaking = false; };
                _ttsPlayer.Failed += msg =>
                {
                    lock (_lock) _speaking = false;
                    _workspace.AppendAudit("speech-error", "朗读失败：" + msg);
                };
            }
            lock (_lock) _speaking = true;
            var result = await _ttsPlayer.SpeakAsync(text, s.SpeechRate, s.SpeechVolume, s.SpeechVoice).ConfigureAwait(false);
            if (result.Started) return;
            if (result.Cancelled)
            {
                lock (_lock) _speaking = false;
                return;
            }
            // WinRT TTS 不可用/失败 → SAPI 回退
            SpeakWithSapi(text, s, result.Error);
        }
        catch (Exception ex)
        {
            SpeakWithSapi(text, s, AppConfig.SanitizeForLog(ex.Message));
        }
    }

    private void SpeakWithSapi(string text, SkydiveRESettings s, string? winrtError)
    {
        try
        {
            if (_synthesizer is null)
            {
                _synthesizer = new SpeechSynthesizer();
                _synthesizer.SetOutputToDefaultAudioDevice();
                _synthesizer.SpeakCompleted += (_, _) => { lock (_lock) _speaking = false; };
            }
            try
            {
                var voices = _synthesizer.GetInstalledVoices();
                if (!string.IsNullOrWhiteSpace(s.SpeechVoice) && voices.Any(v => v.VoiceInfo.Name == s.SpeechVoice))
                    _synthesizer.SelectVoice(s.SpeechVoice);
                else
                {
                    var zh = voices.FirstOrDefault(v => v.Enabled && v.VoiceInfo.Culture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase));
                    if (zh is not null) _synthesizer.SelectVoice(zh.VoiceInfo.Name);
                }
            }
            catch { }
            _synthesizer.Volume = SystemSpeechPolicy.SapiVolume(s.SpeechVolume);
            _synthesizer.Rate = SystemSpeechPolicy.SapiRate(s.SpeechRate);
            _synthesizer.SpeakAsyncCancelAll();
            lock (_lock) _speaking = true;
            _synthesizer.SpeakAsync(text);
            if (!string.IsNullOrWhiteSpace(winrtError))
            {
                _workspace.AppendConnectionLog("speech", "WinRT 语音合成不可用，已回退 SAPI：" + AppConfig.SanitizeForLog(winrtError));
            }
        }
        catch (Exception ex)
        {
            lock (_lock) _speaking = false;
            _workspace.AppendAudit("speech-error", "朗读失败：" + AppConfig.SanitizeForLog(ex.Message));
        }
    }

    public void Dispose()
    {
        CancelListeningInternal();
        try { _ttsPlayer?.Dispose(); } catch { }
        _ttsPlayer = null;
        try { _synthesizer?.Dispose(); } catch { }
        _synthesizer = null;
    }
}
