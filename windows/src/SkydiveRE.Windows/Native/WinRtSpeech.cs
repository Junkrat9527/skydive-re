using System.Runtime.InteropServices;
using NAudio.Wave;
using SkydiveRE.Core;
using Windows.Globalization;
using Windows.Media.SpeechRecognition;
using Windows.Media.SpeechSynthesis;
using Windows.Storage.Streams;

namespace SkydiveRE.Windows.Native;

public readonly record struct WinRtTtsResult(bool Started, bool Cancelled, string Error);

/// <summary>Windows.Media.SpeechRecognition / SpeechSynthesis 公开 WinRT API 封装（不依赖额外 WinRT 包）。</summary>
public static class WinRtSpeechSupport
{
    /// <summary>按偏好语言 → 系统语言 → 首个可用语言选择 Topic 语言，创建 SpeechRecognizer 并添加听写约束。</summary>
    public static bool TryCreateRecognizer(string? preferredLanguage, out SpeechRecognizer? recognizer, out string chosenLanguage, out string error)
    {
        recognizer = null;
        chosenLanguage = "";
        error = "";
        try
        {
            IReadOnlyList<Language> supported;
            try { supported = SpeechRecognizer.SupportedTopicLanguages; }
            catch { supported = SpeechRecognizer.SupportedGrammarLanguages; }
            if (supported is null || supported.Count == 0)
            {
                error = "系统未安装 WinRT 语音识别语言包";
                return false;
            }

            Language? chosen = null;
            var want = (preferredLanguage ?? "").Trim();
            if (want.Length > 0)
            {
                chosen = supported.FirstOrDefault(l => l.LanguageTag.Equals(want, StringComparison.OrdinalIgnoreCase));
                if (chosen is null)
                {
                    var prefix = want.Split('-')[0];
                    chosen = supported.FirstOrDefault(l => l.LanguageTag.StartsWith(prefix + "-", StringComparison.OrdinalIgnoreCase) ||
                                                           l.LanguageTag.Equals(prefix, StringComparison.OrdinalIgnoreCase));
                }
            }
            if (chosen is null)
            {
                try
                {
                    var system = SpeechRecognizer.SystemSpeechLanguage;
                    if (system is not null)
                        chosen = supported.FirstOrDefault(l => l.LanguageTag.Equals(system.LanguageTag, StringComparison.OrdinalIgnoreCase));
                }
                catch { }
            }
            chosen ??= supported[0];

            var rec = new SpeechRecognizer(chosen);
            rec.Constraints.Add(new SpeechRecognitionTopicConstraint(SpeechRecognitionScenario.Dictation, "dictation"));
            recognizer = rec;
            chosenLanguage = chosen.LanguageTag;
            return true;
        }
        catch (Exception ex)
        {
            error = AppConfig.SanitizeForLog(ex.Message);
            return false;
        }
    }

    public static bool TryCreateSynthesizer(string? preferredVoice, out SpeechSynthesizer? synthesizer, out VoiceInformation? voice, out string error)
    {
        synthesizer = null;
        voice = null;
        error = "";
        try
        {
            var voices = SpeechSynthesizer.AllVoices;
            if (voices is null || voices.Count == 0)
            {
                error = "系统未安装 WinRT 语音合成语音包";
                return false;
            }
            VoiceInformation? chosen = null;
            if (!string.IsNullOrWhiteSpace(preferredVoice))
            {
                chosen = voices.FirstOrDefault(v =>
                    v.DisplayName.Equals(preferredVoice, StringComparison.OrdinalIgnoreCase) ||
                    v.Id.Equals(preferredVoice, StringComparison.OrdinalIgnoreCase) ||
                    v.DisplayName.Contains(preferredVoice, StringComparison.OrdinalIgnoreCase));
            }
            chosen ??= voices.FirstOrDefault(v => v.Language.StartsWith("zh", StringComparison.OrdinalIgnoreCase));
            chosen ??= SpeechSynthesizer.DefaultVoice ?? voices[0];
            var synth = new SpeechSynthesizer();
            synth.Voice = chosen;
            synthesizer = synth;
            voice = chosen;
            return true;
        }
        catch (Exception ex)
        {
            error = AppConfig.SanitizeForLog(ex.Message);
            return false;
        }
    }

    public static bool HasRecognitionLanguage()
    {
        try { return SpeechRecognizer.SupportedTopicLanguages is { Count: > 0 }; }
        catch { return false; }
    }

    public static bool HasSynthesisVoice()
    {
        try { return SpeechSynthesizer.AllVoices is { Count: > 0 }; }
        catch { return false; }
    }

    /// <summary>供设置/权限窗口显示的当前可用性摘要（不实际触发录音或朗读）。</summary>
    public static string DescribeAvailability(string? preferredLanguage)
    {
        var parts = new List<string>();
        try
        {
            var topic = SpeechRecognizer.SupportedTopicLanguages;
            parts.Add(topic is { Count: > 0 }
                ? $"WinRT 语音识别可用（{topic.Count} 种语言：" + string.Join(",", topic.Take(4).Select(l => l.LanguageTag)) + "）"
                : "WinRT 语音识别语言包未安装");
        }
        catch (Exception ex)
        {
            parts.Add("WinRT 语音识别不可用：" + AppConfig.SanitizeForLog(ex.Message));
        }
        try
        {
            var voices = SpeechSynthesizer.AllVoices;
            var zh = voices?.FirstOrDefault(v => v.Language.StartsWith("zh", StringComparison.OrdinalIgnoreCase));
            parts.Add(voices is { Count: > 0 }
                ? (zh is not null ? $"WinRT 语音合成可用（中文语音：{zh.DisplayName}）" : $"WinRT 语音合成可用（无中文语音，共 {voices.Count} 个）")
                : "WinRT 语音合成语音包未安装");
        }
        catch (Exception ex)
        {
            parts.Add("WinRT 语音合成不可用：" + AppConfig.SanitizeForLog(ex.Message));
        }
        try
        {
            var installed = System.Speech.Recognition.SpeechRecognitionEngine.InstalledRecognizers();
            parts.Add(installed is { Count: > 0 } ? "SAPI 语音识别回退可用" : "SAPI 语音识别回退不可用");
        }
        catch { parts.Add("SAPI 语音识别回退不可用"); }
        try
        {
            using var sapi = new System.Speech.Synthesis.SpeechSynthesizer();
            parts.Add(sapi.GetInstalledVoices().Count > 0 ? "SAPI 语音合成回退可用" : "SAPI 语音合成回退不可用");
        }
        catch { parts.Add("SAPI 语音合成回退不可用"); }
        return string.Join("；", parts);
    }
}

/// <summary>WinRT SpeechSynthesizer 合成 SSML → WAV → NAudio 播放，支持停止/打断与音量语速。</summary>
public sealed class WinRtTtsPlayer : IDisposable
{
    private readonly object _lock = new();
    private WaveOutEvent? _player;
    private WaveFileReader? _reader;
    private int _generation;
    private bool _speaking;

    public bool IsSpeaking { get { lock (_lock) return _speaking; } }
    public event System.Action? Completed;
    public event System.Action<string>? Failed;

    public async Task<WinRtTtsResult> SpeakAsync(string text, double speechRate, double volume, string? preferredVoice)
    {
        Stop();
        var gen = Interlocked.Increment(ref _generation);
        if (string.IsNullOrWhiteSpace(text)) return new WinRtTtsResult(false, false, "文本为空");
        try
        {
            if (!WinRtSpeechSupport.TryCreateSynthesizer(preferredVoice, out var synth, out var voice, out var error) || synth is null)
                return new WinRtTtsResult(false, false, error);
            try
            {
                var language = voice?.Language ?? "zh-CN";
                var ssml = SystemSpeechPolicy.BuildSsml(text, speechRate, language, null);
                var stream = await synth.SynthesizeSsmlToStreamAsync(ssml);
                if (stream is null) return new WinRtTtsResult(false, false, "WinRT 语音合成返回空流");
                byte[] wav;
                using (stream)
                {
                    var size = stream.Size;
                    if (size == 0 || size > 50_000_000)
                        return new WinRtTtsResult(false, false, $"WinRT 语音合成流大小异常：{size}");
                    using var reader = new DataReader(stream.GetInputStreamAt(0));
                    await reader.LoadAsync((uint)size);
                    wav = new byte[(int)size];
                    reader.ReadBytes(wav);
                }
                if (gen != Volatile.Read(ref _generation))
                    return new WinRtTtsResult(false, true, "");
                if (!IsRiffWav(wav))
                    return new WinRtTtsResult(false, false, "WinRT 语音合成结果不是 WAV 数据");
                var wavReader = new WaveFileReader(new MemoryStream(wav));
                var player = new WaveOutEvent { Volume = (float)Math.Clamp(volume, 0, 1) };
                player.Init(wavReader);
                player.PlaybackStopped += (_, e) =>
                {
                    var current = gen == Volatile.Read(ref _generation);
                    lock (_lock)
                    {
                        if (current) _speaking = false;
                    }
                    if (!current) return;
                    if (e.Exception is not null) Failed?.Invoke(AppConfig.SanitizeForLog(e.Exception.Message));
                    else Completed?.Invoke();
                };
                lock (_lock)
                {
                    if (gen != Volatile.Read(ref _generation))
                    {
                        try { wavReader.Dispose(); } catch { }
                        try { player.Dispose(); } catch { }
                        return new WinRtTtsResult(false, true, "");
                    }
                    _player = player;
                    _reader = wavReader;
                    _speaking = true;
                }
                player.Play();
                return new WinRtTtsResult(true, false, "");
            }
            finally
            {
                try { synth.Dispose(); } catch { }
            }
        }
        catch (Exception ex)
        {
            return new WinRtTtsResult(false, false, AppConfig.SanitizeForLog(ex.Message));
        }
    }

    private static bool IsRiffWav(byte[] data) =>
        data.Length > 44 && data[0] == (byte)'R' && data[1] == (byte)'I' && data[2] == (byte)'F' && data[3] == (byte)'F' &&
        data[8] == (byte)'W' && data[9] == (byte)'A' && data[10] == (byte)'V' && data[11] == (byte)'E';

    public void Stop()
    {
        Interlocked.Increment(ref _generation);
        WaveOutEvent? player;
        WaveFileReader? reader;
        lock (_lock)
        {
            _speaking = false;
            player = _player;
            reader = _reader;
            _player = null;
            _reader = null;
        }
        try { player?.Stop(); } catch { }
        try { player?.Dispose(); } catch { }
        try { reader?.Dispose(); } catch { }
    }

    public void Dispose() => Stop();
}
