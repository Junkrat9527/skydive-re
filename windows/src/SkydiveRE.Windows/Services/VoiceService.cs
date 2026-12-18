using System.Collections.Concurrent;
using System.Speech.Recognition;
using System.Speech.Synthesis;
using NAudio.Wave;
using Action = System.Action;
using SkydiveRE.Core;

namespace SkydiveRE.Windows.Services;

/// <summary>
/// 语音输入输出：按住说话（Ctrl+Shift 或按钮）、三种识别模式（关闭 / Windows 系统语音 / OpenAI 兼容批量 HTTP / 流式 WebSocket），
/// 以及基于系统语音合成的关键结果朗读。任何异常都转成可读中文提示，不影响文字输入。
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
    private readonly List<string> _systemTexts = new();
    private CancellationTokenSource? _sessionCts;
    private ASRMode _sessionMode = ASRMode.Off;
    private bool _listening;
    private bool _speaking;
    private SpeechSynthesizer? _synthesizer;
    private string _lastSpoken = "";
    private DateTimeOffset _lastSpokenAt = DateTimeOffset.MinValue;

    public bool IsListening { get { lock (_lock) return _listening; } }
    public bool IsSpeaking { get { lock (_lock) return _speaking; } }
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
        try
        {
            var installed = SpeechRecognitionEngine.InstalledRecognizers();
            return installed is { Count: > 0 };
        }
        catch { return false; }
    }

    public void StartPushToTalk()
    {
        var s = _settings();
        var mode = s.ASRMode ?? ASRMode.Off;
        if (mode == ASRMode.Off)
        {
            Error?.Invoke("语音识别未配置：请在 设置 → 语音识别 选择识别方式；当前仍可直接输入文字。");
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
            ASRMode.SystemSpeech => "正在使用 Windows 系统语音识别监听…",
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
                StartSystemRecognizer(s);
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
        try { waveIn.StartRecording(); }
        catch (Exception ex)
        {
            Error?.Invoke("无法打开麦克风（请检查 Windows 隐私设置 → 麦克风权限）：" + AppConfig.SanitizeForLog(ex.Message));
            CancelListeningInternal();
        }
    }

    private void StartSystemRecognizer(SkydiveRESettings s)
    {
        try
        {
            var installed = SpeechRecognitionEngine.InstalledRecognizers();
            var culture = TryCulture(s.ASRLanguage);
            var info = installed.FirstOrDefault(r => culture is not null && r.Culture.Name.Equals(culture.Name, StringComparison.OrdinalIgnoreCase))
                ?? installed.FirstOrDefault();
            if (info is null)
            {
                Error?.Invoke("系统未安装可用的 Windows 语音识别语言包，请在 设置 → 时间和语言 → 语音 安装后再试。");
                CancelListeningInternal();
                return;
            }
            var engine = new SpeechRecognitionEngine(info);
            engine.LoadGrammar(new DictationGrammar());
            engine.SpeechRecognized += (_, e) =>
            {
                var text = e.Result?.Text?.Trim();
                if (!string.IsNullOrWhiteSpace(text))
                {
                    lock (_lock) _systemTexts.Add(text);
                    PartialTranscript?.Invoke(string.Join("", _systemTexts));
                }
            };
            engine.RecognizeCompleted += (_, e) =>
            {
                if (e.Error is not null) Error?.Invoke("系统语音识别错误：" + e.Error.Message);
            };
            engine.SetInputToDefaultAudioDevice();
            engine.RecognizeAsync(RecognizeMode.Multiple);
            _systemEngine = engine;
        }
        catch (Exception ex)
        {
            Error?.Invoke("Windows 系统语音识别不可用：" + AppConfig.SanitizeForLog(ex.Message) + "。请在系统设置安装语音语言包，或改用批量/流式识别。");
            CancelListeningInternal();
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
            pcm = _pcm; _pcm = null;
            cts = _sessionCts; _sessionCts = null;
        }
        ListeningChanged?.Invoke(false);
        try
        {
            if (mode == ASRMode.SystemSpeech)
            {
                if (systemEngine is not null)
                {
                    try
                    {
                        systemEngine.RecognizeAsyncStop();
                        await Task.Delay(350).ConfigureAwait(false);
                    }
                    catch { }
                    try { systemEngine.Dispose(); } catch { }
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
        lock (_lock)
        {
            _listening = false;
            try { _waveIn?.StopRecording(); _waveIn?.Dispose(); } catch { }
            _waveIn = null;
            _pcm?.Dispose(); _pcm = null;
            try { _systemEngine?.Dispose(); } catch { }
            _systemEngine = null;
            try { _sessionCts?.Cancel(); } catch { }
            _sessionCts?.Dispose(); _sessionCts = null;
            if (_streamSession is not null) { try { _streamSession.Close(); } catch { } _streamSession = null; }
        }
        ListeningChanged?.Invoke(false);
    }

    private static System.Globalization.CultureInfo? TryCulture(string? name)
    {
        try { return string.IsNullOrWhiteSpace(name) ? null : System.Globalization.CultureInfo.GetCultureInfo(name); }
        catch { return null; }
    }

    public void StopSpeaking()
    {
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
        try
        {
            if (_synthesizer is null)
            {
                _synthesizer = new SpeechSynthesizer();
                _synthesizer.SetOutputToDefaultAudioDevice();
            }
            try
            {
                var voices = _synthesizer.GetInstalledVoices();
                if (!string.IsNullOrWhiteSpace(s.SpeechVoice) && voices.Any(v => v.VoiceInfo.Name == s.SpeechVoice))
                    _synthesizer.SelectVoice(s.SpeechVoice);
                else
                {
                    var zh = voices.FirstOrDefault(v => v.Enabled && (v.VoiceInfo.Culture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase)));
                    if (zh is not null) _synthesizer.SelectVoice(zh.VoiceInfo.Name);
                }
            }
            catch { }
            _synthesizer.Volume = (int)Math.Round(Math.Clamp(s.SpeechVolume, 0, 1) * 100);
            _synthesizer.Rate = (int)Math.Round(Math.Clamp((s.SpeechRate - 0.5) * 4, -3, 3));
            _synthesizer.SpeakAsyncCancelAll();
            lock (_lock) _speaking = true;
            _synthesizer.SpeakCompleted += (_, _) => { lock (_lock) _speaking = false; };
            _synthesizer.SpeakAsync(text);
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
        try { _synthesizer?.Dispose(); } catch { }
        _synthesizer = null;
    }
}
