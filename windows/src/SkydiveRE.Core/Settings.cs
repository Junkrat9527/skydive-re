using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SkydiveRE.Core;

public enum ModelSpeed
{
    Instant,
    Low,
    Medium,
    High,
    ExtraHigh,
    Max,
    Pro,
    Unlimited
}

public enum ReasoningEffort
{
    Default,
    None,
    Low,
    Medium,
    High,
    XHigh
}

public enum RecordingResolution { P720, P1080, Source }

public enum RecordingCodec { H264, Hevc }

public enum RecordingAudioMode { None, Microphone, System, Both }

public enum DisplaySelectionMode { FollowMouse, Specific, Main }

public enum SpeechOutputPolicy { Off, VoiceOnly, Always }

public enum SafetyReviewStrictness { Standard, Strict }

public enum ASRMode { Off, SystemSpeech, BatchHTTP, StreamingWS }

public enum CaptureBackend { Auto, Wgc, Gdi }

public static class SettingsDisplay
{
    public static string DisplayName(this ModelSpeed speed) => speed switch
    {
        ModelSpeed.Instant => "瞬间",
        ModelSpeed.Low => "低",
        ModelSpeed.Medium => "中",
        ModelSpeed.High => "高",
        ModelSpeed.ExtraHigh => "极高",
        ModelSpeed.Max => "最高",
        ModelSpeed.Pro => "专业",
        ModelSpeed.Unlimited => "不限轮数",
        _ => speed.ToString()
    };

    public static string Guidance(this ModelSpeed speed) => speed switch
    {
        ModelSpeed.Instant => "每轮只做一个最小动作，快速闭环",
        ModelSpeed.Low => "尽量合并简单操作，少等待",
        ModelSpeed.Medium => "平衡速度与稳妥",
        ModelSpeed.High => "稳定优先，动作后确认关键界面",
        ModelSpeed.ExtraHigh => "多观察、多确认后再操作",
        ModelSpeed.Max => "谨慎细拆每一步，必要时先检查再动作",
        ModelSpeed.Pro => "按专业流程验证结果，避免返工",
        ModelSpeed.Unlimited => "不设固定轮数，持续推进直到任务完整结束",
        _ => ""
    };

    public static int DefaultMaxSteps(this ModelSpeed speed) => speed switch
    {
        ModelSpeed.Instant => 6,
        ModelSpeed.Low => 10,
        ModelSpeed.Medium => 16,
        ModelSpeed.High => 24,
        ModelSpeed.ExtraHigh => 32,
        ModelSpeed.Max => 40,
        ModelSpeed.Pro => 50,
        ModelSpeed.Unlimited => int.MaxValue,
        _ => 24
    };

    public static string DisplayName(this ReasoningEffort effort) => effort switch
    {
        ReasoningEffort.Default => "默认（不发送）",
        ReasoningEffort.None => "关闭思考",
        ReasoningEffort.Low => "低",
        ReasoningEffort.Medium => "中",
        ReasoningEffort.High => "高",
        ReasoningEffort.XHigh => "极高",
        _ => effort.ToString()
    };

    public static string? RequestValue(this ReasoningEffort effort) => effort switch
    {
        ReasoningEffort.Default => null,
        ReasoningEffort.None => "none",
        ReasoningEffort.Low => "low",
        ReasoningEffort.Medium => "medium",
        ReasoningEffort.High => "high",
        ReasoningEffort.XHigh => "xhigh",
        _ => null
    };

    public static string DisplayName(this RecordingResolution r) => r switch
    {
        RecordingResolution.P720 => "720p",
        RecordingResolution.P1080 => "1080p",
        RecordingResolution.Source => "原始分辨率",
        _ => r.ToString()
    };

    public static int TargetLongEdge(this RecordingResolution r) => r switch
    {
        RecordingResolution.P720 => 1280,
        RecordingResolution.P1080 => 1920,
        _ => 0
    };

    public static string DisplayName(this RecordingCodec c) => c == RecordingCodec.Hevc ? "HEVC (H.265)" : "H.264";
    public static string FileExtension(this RecordingCodec c) => c == RecordingCodec.Hevc ? ".hevc.mp4" : ".mp4";

    public static string DisplayName(this RecordingAudioMode a) => a switch
    {
        RecordingAudioMode.None => "不录音频",
        RecordingAudioMode.Microphone => "仅麦克风",
        RecordingAudioMode.System => "仅系统声音",
        RecordingAudioMode.Both => "麦克风 + 系统声音",
        _ => a.ToString()
    };

    public static bool IncludesMicrophone(this RecordingAudioMode a) =>
        a == RecordingAudioMode.Microphone || a == RecordingAudioMode.Both;

    public static bool IncludesSystem(this RecordingAudioMode a) =>
        a == RecordingAudioMode.System || a == RecordingAudioMode.Both;

    public static string DisplayName(this DisplaySelectionMode m) => m switch
    {
        DisplaySelectionMode.FollowMouse => "跟随鼠标",
        DisplaySelectionMode.Specific => "指定显示器",
        DisplaySelectionMode.Main => "主显示器",
        _ => m.ToString()
    };

    public static string DisplayName(this SpeechOutputPolicy p) => p switch
    {
        SpeechOutputPolicy.Off => "关闭朗读",
        SpeechOutputPolicy.VoiceOnly => "仅语音任务关键回复",
        SpeechOutputPolicy.Always => "所有关键回复",
        _ => p.ToString()
    };

    public static string DisplayName(this SafetyReviewStrictness s) => s == SafetyReviewStrictness.Strict ? "严格（高风险直接阻断）" : "标准（高风险需允许一次）";

    public static string DisplayName(this ASRMode m) => m switch
    {
        ASRMode.Off => "关闭语音识别",
        ASRMode.SystemSpeech => "Windows 系统语音识别（WinRT 优先，SAPI 回退）",
        ASRMode.BatchHTTP => "兼容接口整段转写",
        ASRMode.StreamingWS => "流式 WebSocket 转写",
        _ => m.ToString()
    };

    public static string DisplayName(this CaptureBackend b) => b switch
    {
        CaptureBackend.Auto => "自动（WGC 优先，失败回退 GDI）",
        CaptureBackend.Wgc => "Windows Graphics Capture（失败回退 GDI）",
        CaptureBackend.Gdi => "GDI BitBlt（兼容模式）",
        _ => b.ToString()
    };
}

public static class AppPaths
{
    public static string RoamingRoot
    {
        get
        {
            var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            if (string.IsNullOrWhiteSpace(appData))
                appData = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config");
            return Path.Combine(appData, "SkydiveRE");
        }
    }

    public static string LocalRoot
    {
        get
        {
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (string.IsNullOrWhiteSpace(local))
                local = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share");
            return Path.Combine(local, "SkydiveRE");
        }
    }

    public static string SettingsFile => Path.Combine(RoamingRoot, "settings.json");
    public static string WorkspaceDir => Path.Combine(RoamingRoot, "workspace");
    public static string DefaultConfigFile => Path.Combine(RoamingRoot, "config.json");
    public static string NotesDir => Path.Combine(LocalRoot, "notes");
    public static string RecordingsDir => Path.Combine(LocalRoot, "recordings");
    public static string LogsDir => Path.Combine(LocalRoot, "logs");
    public static string InkDir => Path.Combine(LocalRoot, "ink");
    public static string StateDir => Path.Combine(LocalRoot, "state");
    public static string CheckpointsFile => Path.Combine(StateDir, "task_checkpoints.json");

    public static void EnsureDirectories()
    {
        foreach (var path in new[] { RoamingRoot, LocalRoot, WorkspaceDir, NotesDir, RecordingsDir, LogsDir, InkDir, StateDir })
            Directory.CreateDirectory(path);
    }
}

/// <summary>本机密钥保护抽象；Windows 实现使用 DPAPI（ProtectedData）。</summary>
public interface ISecretProtector
{
    string ProtectorName { get; }
    string Protect(string plaintext);
    string Unprotect(string protectedValue);
}

/// <summary>无系统保护时的可逆编码仅用于不支持 DPAPI 的测试环境，并明确标注非加密。</summary>
public sealed class Base64SecretProtector : ISecretProtector
{
    public string ProtectorName => "base64-dev-only";
    public string Protect(string plaintext) => "b64:" + Convert.ToBase64String(Encoding.UTF8.GetBytes(plaintext));
    public string Unprotect(string protectedValue) =>
        protectedValue.StartsWith("b64:", StringComparison.Ordinal)
            ? Encoding.UTF8.GetString(Convert.FromBase64String(protectedValue[4..]))
            : protectedValue;
}

public sealed class SecretProtectionException : Exception
{
    public SecretProtectionException(string message) : base(message) { }
}

public sealed record SkydiveRESettings
{
    public const double DefaultASRTimeoutSeconds = 15;
    public const int DefaultSampleRate = 16000;
    public const string DefaultFormat = "pcm_s16le";
    public const int DefaultChannels = 1;

    public string CustomInstructions { get; set; } = "";
    public string ModelBaseURL { get; set; } = "";
    public string ModelName { get; set; } = "";
    public string ModelAPIKey { get; set; } = "";
    public double ModelTimeoutSeconds { get; set; } = AppConfig.DefaultTimeoutSeconds;
    public int ModelMaxRetries { get; set; } = AppConfig.DefaultMaxRetries;

    public ASRMode? ASRMode { get; set; }
    public string ASRBaseURL { get; set; } = "";
    public string ASRWSURL { get; set; } = "";
    public string ASRModel { get; set; } = "";
    public string ASRAPIKey { get; set; } = "";
    public string ASRLanguage { get; set; } = "zh-CN";
    public double ASRTimeoutSeconds { get; set; } = DefaultASRTimeoutSeconds;
    public bool ASRFallbackEnabled { get; set; } = true;
    public int ASRSampleRate { get; set; } = DefaultSampleRate;
    public string ASRFormat { get; set; } = DefaultFormat;
    public int ASRChannels { get; set; } = DefaultChannels;

    public ModelSpeed ModelSpeed { get; set; } = ModelSpeed.High;
    public ReasoningEffort ReasoningEffort { get; set; } = ReasoningEffort.Default;
    public double ConfirmationTimeoutSeconds { get; set; } = 60;
    public bool DryRunByDefault { get; set; }
    public bool AutoSendVoice { get; set; } = true;
    public bool HasCompletedOnboarding { get; set; }
    public int OnboardingCompletedVersion { get; set; }

    public double AnnotationAutoFadeSeconds { get; set; }
    public double AnnotationAutoClearSeconds { get; set; }
    public double ComposerTopOffset { get; set; } = 12;
    public int ClickQuietPeriodMs { get; set; } = 150;
    public int PointerQuietPeriodMs { get; set; } = 50;
    public int KeyboardQuietPeriodMs { get; set; } = 50;
    public bool KeepSessionsActiveWhenHidden { get; set; } = true;
    public bool NotesAlwaysOnTop { get; set; }

    public bool SaveTaskRecordings { get; set; }
    public bool IncludeMicrophoneInRecordings { get; set; }
    public string RecordingsDirectory { get; set; } = "";
    public int RecordingRotationMinutes { get; set; } = 10;
    public int RecordingTrailingSeconds { get; set; } = 2;

    public bool UseTouchID { get; set; }
    public bool UseWindowsHello { get; set; }
    public bool LaunchAtLogin { get; set; }
    public string AudioInputDevice { get; set; } = "";
    public bool ControlShiftPTTEnabled { get; set; } = true;

    public SpeechOutputPolicy SpeechOutputPolicy { get; set; } = SpeechOutputPolicy.VoiceOnly;
    public double SpeechRate { get; set; } = 0.5;
    public double SpeechVolume { get; set; } = 1.0;
    public string SpeechVoice { get; set; } = "";
    public int SpeechMaxChars { get; set; } = 400;

    public bool LauncherShortcutEnabled { get; set; } = true;
    public bool StopShortcutEnabled { get; set; } = true;
    public uint LauncherShortcutKeyCode { get; set; }
    public uint LauncherShortcutModifiers { get; set; }
    public uint StopShortcutKeyCode { get; set; }
    public uint StopShortcutModifiers { get; set; }

    public bool KeepFocusInSkydive { get; set; } = true;
    public bool TypeToSkydiveWhileRunning { get; set; } = true;
    public bool PauseOnPhysicalInput { get; set; } = true;

    public int RecordFPS { get; set; } = 15;
    public double RecordQuality { get; set; } = 0.75;
    public RecordingResolution RecordingResolution { get; set; } = RecordingResolution.P720;
    public RecordingCodec RecordingCodec { get; set; } = RecordingCodec.H264;
    public RecordingAudioMode RecordingAudioMode { get; set; } = RecordingAudioMode.None;
    public double RecordingMicGain { get; set; } = 1.0;
    public double RecordingSystemGain { get; set; } = 1.0;
    public bool RecordingMixToSingleTrack { get; set; } = true;
    public bool RecordAfterTaskEnds { get; set; } = true;
    public bool SplitLongRecordings { get; set; } = true;

    public double TextEventDelayMs { get; set; } = 0.25;
    public bool PostKeyboardToTargetProcess { get; set; } = true;
    public bool RemoteAlwaysOnTop { get; set; } = true;
    public double RemoteQuality { get; set; } = 1.0;

    public DisplaySelectionMode DisplaySelectionMode { get; set; } = DisplaySelectionMode.FollowMouse;
    public string DisplayUUID { get; set; } = "";
    public CaptureBackend CaptureBackend { get; set; } = CaptureBackend.Auto;
    public bool CompositeVideoCursor { get; set; } = true;
    public bool ContinuousCaptureEnabled { get; set; } = true;
    public int ContinuousCaptureFPS { get; set; } = 3;
    public int ContinuousCaptureMaxEdge { get; set; } = 1280;
    public double ContinuousCaptureQuality { get; set; } = 0.7;

    public bool AutoSafetyReviewEnabled { get; set; } = true;
    public SafetyReviewStrictness SafetyReviewStrictness { get; set; } = SafetyReviewStrictness.Standard;

    public string NotesDirectory { get; set; } = "";
    public bool NotesContextEnabled { get; set; } = true;
    public int NotesContextMaxChars { get; set; } = 4000;
    public bool NotesContextIncludeRecent { get; set; } = true;
    public bool AccessibilityContextEnabled { get; set; } = true;
    public int AccessibilityContextMaxChars { get; set; } = 3000;
    public bool AccessibilityObserverEnabled { get; set; } = true;

    public string EffectiveNotesDirectory => string.IsNullOrWhiteSpace(NotesDirectory) ? AppPaths.NotesDir : NotesDirectory;
    public string EffectiveRecordingsDirectory => string.IsNullOrWhiteSpace(RecordingsDirectory) ? AppPaths.RecordingsDir : RecordingsDirectory;

    public static SkydiveRESettings Normalize(SkydiveRESettings s)
    {
        s.ModelTimeoutSeconds = Math.Clamp(double.IsFinite(s.ModelTimeoutSeconds) ? s.ModelTimeoutSeconds : 60, 1, 600);
        s.ModelMaxRetries = Math.Clamp(s.ModelMaxRetries, 0, 5);
        s.ASRTimeoutSeconds = Math.Clamp(double.IsFinite(s.ASRTimeoutSeconds) ? s.ASRTimeoutSeconds : 15, 1, 600);
        s.ASRSampleRate = s.ASRSampleRate is 8000 or 16000 or 22050 or 24000 or 44100 or 48000 ? s.ASRSampleRate : 16000;
        if (string.IsNullOrWhiteSpace(s.ASRFormat)) s.ASRFormat = DefaultFormat;
        s.ASRChannels = s.ASRChannels is 1 or 2 ? s.ASRChannels : 1;
        s.ConfirmationTimeoutSeconds = Math.Clamp(s.ConfirmationTimeoutSeconds, 5, 300);
        s.ComposerTopOffset = Math.Clamp(s.ComposerTopOffset, 0, 400);
        s.ClickQuietPeriodMs = Math.Clamp(s.ClickQuietPeriodMs, 0, 2000);
        s.PointerQuietPeriodMs = Math.Clamp(s.PointerQuietPeriodMs, 0, 2000);
        s.KeyboardQuietPeriodMs = Math.Clamp(s.KeyboardQuietPeriodMs, 0, 2000);
        s.RecordingRotationMinutes = Math.Clamp(s.RecordingRotationMinutes, 1, 120);
        s.RecordingTrailingSeconds = Math.Clamp(s.RecordingTrailingSeconds, 0, 30);
        s.SpeechRate = Math.Clamp(s.SpeechRate, 0.1, 1.0);
        s.SpeechVolume = Math.Clamp(s.SpeechVolume, 0, 1);
        s.SpeechMaxChars = Math.Clamp(s.SpeechMaxChars, 40, 1000);
        s.RecordFPS = Math.Clamp(s.RecordFPS, 1, 60);
        s.RecordQuality = Math.Clamp(s.RecordQuality, 0.1, 1.0);
        s.RecordingMicGain = Math.Clamp(s.RecordingMicGain, 0, 2);
        s.RecordingSystemGain = Math.Clamp(s.RecordingSystemGain, 0, 2);
        s.TextEventDelayMs = Math.Clamp(s.TextEventDelayMs, 0, 5);
        s.RemoteQuality = Math.Clamp(s.RemoteQuality, 0.2, 1.0);
        s.ContinuousCaptureFPS = Math.Clamp(s.ContinuousCaptureFPS, 1, 10);
        s.ContinuousCaptureMaxEdge = Math.Clamp(s.ContinuousCaptureMaxEdge, 320, 2560);
        s.ContinuousCaptureQuality = Math.Clamp(s.ContinuousCaptureQuality, 0.1, 1.0);
        s.NotesContextMaxChars = Math.Clamp(s.NotesContextMaxChars, 0, 20000);
        s.AccessibilityContextMaxChars = Math.Clamp(s.AccessibilityContextMaxChars, 0, 12000);
        s.AnnotationAutoFadeSeconds = Math.Clamp(s.AnnotationAutoFadeSeconds, 0, 300);
        s.AnnotationAutoClearSeconds = Math.Clamp(s.AnnotationAutoClearSeconds, 0, 300);
        if (s.UseTouchID && !s.UseWindowsHello) s.UseWindowsHello = true;
        if (s.HasCompletedOnboarding && s.OnboardingCompletedVersion == 0) s.OnboardingCompletedVersion = 1;
        return s;
    }
}

public sealed class SettingsStore
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
        Converters = { new JsonStringEnumConverter() }
    };

    private readonly string _path;
    private readonly ISecretProtector _protector;

    public SettingsStore(string? path = null, ISecretProtector? protector = null)
    {
        _path = path ?? AppPaths.SettingsFile;
        _protector = protector ?? new Base64SecretProtector();
    }

    public string Path => _path;
    public string ProtectorName => _protector.ProtectorName;

    public SkydiveRESettings Load()
    {
        try
        {
            if (!File.Exists(_path)) return new SkydiveRESettings();
            var stored = JsonSerializer.Deserialize<StoredSettings>(File.ReadAllText(_path), JsonOptions);
            if (stored is null) return new SkydiveRESettings();
            var settings = stored.ToSettings();
            settings.ModelAPIKey = DecryptOrEmpty(stored.ModelAPIKeyProtected, stored.ModelAPIKey);
            settings.ASRAPIKey = DecryptOrEmpty(stored.ASRAPIKeyProtected, stored.ASRAPIKey);
            return SkydiveRESettings.Normalize(settings);
        }
        catch
        {
            return new SkydiveRESettings();
        }
    }

    public void Save(SkydiveRESettings settings)
    {
        var normalized = SkydiveRESettings.Normalize(settings);
        var stored = StoredSettings.From(normalized, _protector);
        var dir = System.IO.Path.GetDirectoryName(_path);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        var temp = _path + ".tmp";
        var json = JsonSerializer.Serialize(stored, JsonOptions);
        File.WriteAllText(temp, json, new UTF8Encoding(false));
        if (File.Exists(_path))
        {
            try { File.SetAttributes(_path, File.GetAttributes(_path) & ~FileAttributes.ReadOnly); } catch { }
        }
        File.Move(temp, _path, overwrite: true);
    }

    /// <summary>应用设置页模型草稿：空 Key 保留旧值，勾选清除则清空，新 Key 加密保存。</summary>
    public static void ApplyModelDraft(SkydiveRESettings settings, ModelConfigDraft draft)
    {
        var valid = draft.Validated();
        settings.ModelBaseURL = valid.BaseURL;
        settings.ModelName = valid.Model;
        settings.ModelTimeoutSeconds = valid.TimeoutSeconds;
        settings.ModelMaxRetries = valid.MaxRetries;
        if (valid.ClearStoredKey) settings.ModelAPIKey = "";
        else if (!string.IsNullOrWhiteSpace(valid.ApiKey)) settings.ModelAPIKey = valid.ApiKey.Trim();
    }

    private string DecryptOrEmpty(string? protectedValue, string? legacyPlain)
    {
        if (!string.IsNullOrWhiteSpace(protectedValue))
        {
            try { return _protector.Unprotect(protectedValue); }
            catch { return ""; }
        }
        return legacyPlain ?? "";
    }

    private sealed class StoredSettings
    {
        public string CustomInstructions { get; set; } = "";
        public string ModelBaseURL { get; set; } = "";
        public string ModelName { get; set; } = "";
        public string? ModelAPIKey { get; set; }
        public string? ModelAPIKeyProtected { get; set; }
        public double ModelTimeoutSeconds { get; set; } = 60;
        public int ModelMaxRetries { get; set; } = 2;
        public ASRMode? ASRMode { get; set; }
        public string ASRBaseURL { get; set; } = "";
        public string ASRWSURL { get; set; } = "";
        public string ASRModel { get; set; } = "";
        public string? ASRAPIKey { get; set; }
        public string? ASRAPIKeyProtected { get; set; }
        public string ASRLanguage { get; set; } = "zh-CN";
        public double ASRTimeoutSeconds { get; set; } = 15;
        public bool ASRFallbackEnabled { get; set; } = true;
        public int ASRSampleRate { get; set; } = 16000;
        public string ASRFormat { get; set; } = "pcm_s16le";
        public int ASRChannels { get; set; } = 1;
        public ModelSpeed ModelSpeed { get; set; } = ModelSpeed.High;
        public ReasoningEffort ReasoningEffort { get; set; } = ReasoningEffort.Default;
        public double ConfirmationTimeoutSeconds { get; set; } = 60;
        public bool DryRunByDefault { get; set; }
        public bool AutoSendVoice { get; set; } = true;
        public bool HasCompletedOnboarding { get; set; }
        public int OnboardingCompletedVersion { get; set; }
        public double AnnotationAutoFadeSeconds { get; set; }
        public double AnnotationAutoClearSeconds { get; set; }
        public double ComposerTopOffset { get; set; } = 12;
        public int ClickQuietPeriodMs { get; set; } = 150;
        public int PointerQuietPeriodMs { get; set; } = 50;
        public int KeyboardQuietPeriodMs { get; set; } = 50;
        public bool KeepSessionsActiveWhenHidden { get; set; } = true;
        public bool NotesAlwaysOnTop { get; set; }
        public bool SaveTaskRecordings { get; set; }
        public bool IncludeMicrophoneInRecordings { get; set; }
        public string RecordingsDirectory { get; set; } = "";
        public int RecordingRotationMinutes { get; set; } = 10;
        public int RecordingTrailingSeconds { get; set; } = 2;
        public bool UseTouchID { get; set; }
        public bool UseWindowsHello { get; set; }
        public bool LaunchAtLogin { get; set; }
        public string AudioInputDevice { get; set; } = "";
        public bool ControlShiftPTTEnabled { get; set; } = true;
        public SpeechOutputPolicy SpeechOutputPolicy { get; set; } = SpeechOutputPolicy.VoiceOnly;
        public double SpeechRate { get; set; } = 0.5;
        public double SpeechVolume { get; set; } = 1;
        public string SpeechVoice { get; set; } = "";
        public int SpeechMaxChars { get; set; } = 400;
        public bool LauncherShortcutEnabled { get; set; } = true;
        public bool StopShortcutEnabled { get; set; } = true;
        public uint LauncherShortcutKeyCode { get; set; }
        public uint LauncherShortcutModifiers { get; set; }
        public uint StopShortcutKeyCode { get; set; }
        public uint StopShortcutModifiers { get; set; }
        public bool KeepFocusInSkydive { get; set; } = true;
        public bool TypeToSkydiveWhileRunning { get; set; } = true;
        public bool PauseOnPhysicalInput { get; set; } = true;
        public int RecordFPS { get; set; } = 15;
        public double RecordQuality { get; set; } = 0.75;
        public RecordingResolution RecordingResolution { get; set; } = RecordingResolution.P720;
        public RecordingCodec RecordingCodec { get; set; } = RecordingCodec.H264;
        public RecordingAudioMode RecordingAudioMode { get; set; } = RecordingAudioMode.None;
        public double RecordingMicGain { get; set; } = 1;
        public double RecordingSystemGain { get; set; } = 1;
        public bool RecordingMixToSingleTrack { get; set; } = true;
        public bool RecordAfterTaskEnds { get; set; } = true;
        public bool SplitLongRecordings { get; set; } = true;
        public double TextEventDelayMs { get; set; } = 0.25;
        public bool PostKeyboardToTargetProcess { get; set; } = true;
        public bool RemoteAlwaysOnTop { get; set; } = true;
        public double RemoteQuality { get; set; } = 1;
        public DisplaySelectionMode DisplaySelectionMode { get; set; } = DisplaySelectionMode.FollowMouse;
        public string DisplayUUID { get; set; } = "";
        public CaptureBackend CaptureBackend { get; set; } = CaptureBackend.Auto;
    public bool CompositeVideoCursor { get; set; } = true;
        public bool ContinuousCaptureEnabled { get; set; } = true;
        public int ContinuousCaptureFPS { get; set; } = 3;
        public int ContinuousCaptureMaxEdge { get; set; } = 1280;
        public double ContinuousCaptureQuality { get; set; } = 0.7;
        public bool AutoSafetyReviewEnabled { get; set; } = true;
        public SafetyReviewStrictness SafetyReviewStrictness { get; set; } = SafetyReviewStrictness.Standard;
        public string NotesDirectory { get; set; } = "";
        public bool NotesContextEnabled { get; set; } = true;
        public int NotesContextMaxChars { get; set; } = 4000;
        public bool NotesContextIncludeRecent { get; set; } = true;
        public bool AccessibilityContextEnabled { get; set; } = true;
        public int AccessibilityContextMaxChars { get; set; } = 3000;
        public bool AccessibilityObserverEnabled { get; set; } = true;

        public static StoredSettings From(SkydiveRESettings s, ISecretProtector protector)
        {
            var stored = JsonSerializer.Deserialize<StoredSettings>(JsonSerializer.Serialize(s, JsonOptions), JsonOptions) ?? new StoredSettings();
            stored.ModelAPIKey = null;
            stored.ASRAPIKey = null;
            stored.ModelAPIKeyProtected = string.IsNullOrWhiteSpace(s.ModelAPIKey) ? null : protector.Protect(s.ModelAPIKey);
            stored.ASRAPIKeyProtected = string.IsNullOrWhiteSpace(s.ASRAPIKey) ? null : protector.Protect(s.ASRAPIKey);
            return stored;
        }

        public SkydiveRESettings ToSettings()
        {
            var json = JsonSerializer.Serialize(this, JsonOptions);
            return JsonSerializer.Deserialize<SkydiveRESettings>(json, JsonOptions) ?? new SkydiveRESettings();
        }
    }
}
