using System.Globalization;
using System.Text;

namespace SkydiveRE.Core;

/// <summary>录制视频输出规格（与 macOS 版对应，纯逻辑可离线断言）。</summary>
public sealed record RecordingVideoSpec
{
    public int Width { get; }
    public int Height { get; }
    public RecordingCodec Codec { get; }
    public int BitRate { get; }
    public int FramesPerSecond { get; }
    public double Quality { get; }

    public RecordingVideoSpec(int width, int height, RecordingCodec codec, int bitRate, int framesPerSecond, double quality)
    {
        Width = Math.Max(2, width - (width % 2));
        Height = Math.Max(2, height - (height % 2));
        Codec = codec;
        BitRate = Math.Max(100_000, bitRate);
        FramesPerSecond = Math.Clamp(framesPerSecond, 1, 60);
        Quality = Math.Clamp(quality, 0.1, 1.0);
    }

    public static (int Width, int Height) Dimensions(int nativeWidth, int nativeHeight, RecordingResolution resolution)
    {
        var safeWidth = Math.Max(2, nativeWidth);
        var safeHeight = Math.Max(2, nativeHeight);
        var target = resolution.TargetLongEdge();
        double rawWidth;
        double rawHeight;
        if (target > 0)
        {
            var longEdge = Math.Max(safeWidth, safeHeight);
            var scale = (double)target / longEdge;
            rawWidth = safeWidth * scale;
            rawHeight = safeHeight * scale;
        }
        else
        {
            rawWidth = safeWidth;
            rawHeight = safeHeight;
        }
        var evenWidth = Math.Max(2, (int)Math.Round(rawWidth, MidpointRounding.AwayFromZero) & ~1);
        var evenHeight = Math.Max(2, (int)Math.Round(rawHeight, MidpointRounding.AwayFromZero) & ~1);
        return (evenWidth, evenHeight);
    }

    /// <summary>码率按像素数与质量线性缩放；HEVC 约比 H.264 省 25%。</summary>
    public static int ComputeBitRate(double quality, int width, int height, RecordingCodec codec)
    {
        var pixels = (double)Math.Max(2, width) * Math.Max(2, height);
        var baseRate = 1_500_000.0 * (pixels / (1280.0 * 720.0)) * (Math.Clamp(quality, 0.1, 1.0) / 0.75);
        var adjusted = codec == RecordingCodec.Hevc ? baseRate * 0.75 : baseRate;
        return (int)Math.Clamp(adjusted, 300_000, 30_000_000);
    }
}

/// <summary>录制路径、分片与回退策略的纯逻辑。</summary>
public sealed record RecordingPlan
{
    public string RootDirectory { get; init; } = "";
    public string SessionName { get; init; } = "";
    public DateTimeOffset StartedAt { get; init; }
    public int FramesPerSecond { get; init; }
    public double Quality { get; init; }
    public RecordingResolution Resolution { get; init; }
    public RecordingCodec Codec { get; init; }
    public RecordingAudioMode AudioMode { get; init; }
    public double MicGain { get; init; }
    public double SystemGain { get; init; }
    public bool MixToSingleTrack { get; init; }
    public int OutputWidth { get; init; }
    public int OutputHeight { get; init; }

    public int VideoBitRate => RecordingVideoSpec.ComputeBitRate(Quality, OutputWidth, OutputHeight, Codec);
    public double FrameIntervalSeconds => 1.0 / Math.Max(1, FramesPerSecond);
    public string SessionDirectory => Path.Combine(RootDirectory, SessionName);

    public static RecordingPlan Create(
        string rootDirectory,
        DateTimeOffset? startedAt = null,
        int framesPerSecond = 15,
        double quality = 0.75,
        RecordingResolution resolution = RecordingResolution.P720,
        RecordingCodec codec = RecordingCodec.H264,
        RecordingAudioMode audioMode = RecordingAudioMode.None,
        double micGain = 1.0,
        double systemGain = 1.0,
        bool mixToSingleTrack = true,
        int nativePixelWidth = 1920,
        int nativePixelHeight = 1080)
    {
        var started = startedAt ?? DateTimeOffset.Now;
        var dims = RecordingVideoSpec.Dimensions(nativePixelWidth, nativePixelHeight, resolution);
        return new RecordingPlan
        {
            RootDirectory = rootDirectory,
            SessionName = "task-" + started.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture),
            StartedAt = started,
            FramesPerSecond = Math.Clamp(framesPerSecond, 1, 60),
            Quality = Math.Clamp(quality, 0.1, 1.0),
            Resolution = resolution,
            Codec = codec,
            AudioMode = audioMode,
            MicGain = Math.Clamp(micGain, 0, 2),
            SystemGain = Math.Clamp(systemGain, 0, 2),
            MixToSingleTrack = mixToSingleTrack,
            OutputWidth = dims.Width,
            OutputHeight = dims.Height
        };
    }

    public static RecordingPlan FromSettings(SkydiveRESettings settings, int nativePixelWidth = 1920, int nativePixelHeight = 1080,
        DateTimeOffset? startedAt = null)
    {
        return Create(
            settings.EffectiveRecordingsDirectory,
            startedAt,
            settings.RecordFPS,
            settings.RecordQuality,
            settings.RecordingResolution,
            settings.RecordingCodec,
            settings.RecordingAudioMode,
            settings.RecordingMicGain,
            settings.RecordingSystemGain,
            settings.RecordingMixToSingleTrack,
            nativePixelWidth,
            nativePixelHeight);
    }

    public string Mp4Path(int segment) =>
        Path.Combine(SessionDirectory, $"recording-{segment:000}{Codec.FileExtension()}");

    public string AviPath(int segment) =>
        Path.Combine(SessionDirectory, $"recording-{segment:000}.avi");

    public string WavPath(int segment, string label) =>
        Path.Combine(SessionDirectory, $"recording-{segment:000}-{label}.wav");

    public static bool ShouldRotate(DateTimeOffset startedAt, DateTimeOffset now, int rotationMinutes)
    {
        if (rotationMinutes <= 0) return false;
        return now - startedAt >= TimeSpan.FromMinutes(rotationMinutes);
    }

    public string Summary
    {
        get
        {
            var parts = new List<string>
            {
                "编码=" + Codec.DisplayName(),
                $"分辨率={OutputWidth}x{OutputHeight}",
                $"FPS={FramesPerSecond}",
                $"码率≈{VideoBitRate / 1000}kbps",
                "音频=" + AudioMode.DisplayName()
            };
            if (AudioMode != RecordingAudioMode.None)
            {
                parts.Add($"增益 mic={MicGain.ToString("0.00", CultureInfo.InvariantCulture)} system={SystemGain.ToString("0.00", CultureInfo.InvariantCulture)}");
                if (AudioMode == RecordingAudioMode.Both)
                    parts.Add(MixToSingleTrack ? "混音=单音轨" : "混音=双音轨");
            }
            return string.Join("，", parts);
        }
    }
}

/// <summary>HEVC 编码器不可用时的回退决策：明确回退 H.264，不假装 HEVC 成功。</summary>
public readonly record struct RecordingCodecDecision(RecordingCodec Effective, bool FallbackUsed, string Message);

public static class RecordingCodecPolicy
{
    public static RecordingCodecDecision Resolve(RecordingCodec requested, bool hevcAvailable)
    {
        if (requested == RecordingCodec.Hevc && !hevcAvailable)
            return new RecordingCodecDecision(RecordingCodec.H264, true, "系统缺少 HEVC 编码器，已回退为 H.264（MP4）。");
        return new RecordingCodecDecision(requested, false, "");
    }

    public static string Mp4UnavailableMessage(Exception? error = null)
    {
        var detail = error is null ? "" : "：" + AppConfig.SanitizeForLog(error.Message);
        return "Media Foundation MP4 封装不可用，已回退为 MJPEG AVI + 并排 WAV；这不是 MP4 文件" + detail + "。";
    }
}

/// <summary>BGRA8888 → NV12（Media Foundation H.264/HEVC 编码器常用输入格式）。</summary>
public static class Nv12Converter
{
    public static byte[] BgraToNv12(byte[] bgra, int width, int height)
    {
        width = Math.Max(2, width & ~1);
        height = Math.Max(2, height & ~1);
        var frameSize = width * height;
        var output = new byte[frameSize + frameSize / 2];
        var stride = width * 4;
        if (bgra.Length < stride * height) return output;
        var yPlane = 0;
        var uvStart = frameSize;
        for (var y = 0; y < height; y++)
        {
            var row = y * stride;
            for (var x = 0; x < width; x++)
            {
                var i = row + x * 4;
                var b = bgra[i];
                var g = bgra[i + 1];
                var r = bgra[i + 2];
                var luma = 16 + ((65.738 * r + 129.057 * g + 25.064 * b) / 256.0);
                output[yPlane++] = (byte)Math.Clamp((int)Math.Round(luma), 0, 255);
            }
        }
        // 4:2:0 色度：每 2x2 取平均后按 U、V 交错存放
        var uv = uvStart;
        for (var y = 0; y < height; y += 2)
        {
            for (var x = 0; x < width; x += 2)
            {
                int rSum = 0, gSum = 0, bSum = 0;
                for (var dy = 0; dy < 2; dy++)
                for (var dx = 0; dx < 2; dx++)
                {
                    var i = (y + dy) * stride + (x + dx) * 4;
                    bSum += bgra[i];
                    gSum += bgra[i + 1];
                    rSum += bgra[i + 2];
                }
                var r = rSum / 4.0;
                var g = gSum / 4.0;
                var b = bSum / 4.0;
                var u = 128 + ((-37.945 * r - 74.494 * g + 112.439 * b) / 256.0);
                var v = 128 + ((112.439 * r - 94.154 * g - 18.285 * b) / 256.0);
                if (uv + 1 >= output.Length) break;
                output[uv++] = (byte)Math.Clamp((int)Math.Round(u), 0, 255);
                output[uv++] = (byte)Math.Clamp((int)Math.Round(v), 0, 255);
            }
        }
        return output;
    }
}

/// <summary>物理像素与 WPF DIP 的换算（Per-Monitor V2 的多屏/负坐标/混合 DPI 计算）。</summary>
public static class CaptureGeometry
{
    public static PointD PhysicalToDip(double physicalX, double physicalY, double originX, double originY, double dpiScaleX, double dpiScaleY)
    {
        var sx = Math.Max(0.1, dpiScaleX);
        var sy = Math.Max(0.1, dpiScaleY);
        return new PointD((physicalX - originX) / sx, (physicalY - originY) / sy);
    }

    public static PointD DipToPhysical(double dipX, double dipY, double originX, double originY, double dpiScaleX, double dpiScaleY)
    {
        var sx = Math.Max(0.1, dpiScaleX);
        var sy = Math.Max(0.1, dpiScaleY);
        return new PointD(originX + dipX * sx, originY + dipY * sy);
    }

    public static RectD UnionBounds(IReadOnlyList<DisplayInfo> displays)
    {
        if (displays.Count == 0) return new RectD(0, 0, 1, 1);
        var minX = displays.Min(d => d.Bounds.MinX);
        var minY = displays.Min(d => d.Bounds.MinY);
        var maxX = displays.Max(d => d.Bounds.MaxX);
        var maxY = displays.Max(d => d.Bounds.MaxY);
        return new RectD(minX, minY, Math.Max(1, maxX - minX), Math.Max(1, maxY - minY));
    }

    public static RectD ClampRectTo(RectD rect, RectD bounds)
    {
        var x1 = Math.Max(rect.MinX, bounds.MinX);
        var y1 = Math.Max(rect.MinY, bounds.MinY);
        var x2 = Math.Min(rect.MaxX, bounds.MaxX);
        var y2 = Math.Min(rect.MaxY, bounds.MaxY);
        return new RectD(x1, y1, Math.Max(0, x2 - x1), Math.Max(0, y2 - y1));
    }

    public static (int Width, int Height) FitWithin(int width, int height, int maxLongEdge)
    {
        var w = Math.Max(1, width);
        var h = Math.Max(1, height);
        var edge = Math.Clamp(maxLongEdge <= 0 ? 1280 : maxLongEdge, 320, 4096);
        var scale = Math.Min(1.0, (double)edge / Math.Max(w, h));
        return (Math.Max(1, (int)Math.Round(w * scale)), Math.Max(1, (int)Math.Round(h * scale)));
    }

    public static double DpiScaleFromDpi(int dpi) => Math.Max(0.5, dpi / 96.0);
}

/// <summary>连续帧变化检测器：比较相邻帧指纹，首次视为变化。</summary>
public sealed class FrameChangeDetector
{
    public double Threshold { get; }
    private FrameFingerprint? _previous;

    public FrameChangeDetector(double threshold = 6.0) => Threshold = Math.Max(0, threshold);

    public void Reset() => _previous = null;

    public (bool Changed, double Difference) Evaluate(FrameFingerprint fingerprint)
    {
        var previous = _previous;
        _previous = fingerprint;
        if (previous is null) return (true, 0);
        var diff = previous.MeanAbsoluteDifference(fingerprint);
        return (fingerprint.IsChanged(previous, Threshold), diff);
    }
}

/// <summary>全局快捷键文本解析/格式化（与 Win32 RegisterHotKey 的修饰键位一致）。</summary>
public readonly record struct HotkeySpec(uint Modifiers, uint Vk)
{
    public const uint ModAlt = 0x0001;
    public const uint ModControl = 0x0002;
    public const uint ModShift = 0x0004;
    public const uint ModWin = 0x0008;

    public static HotkeySpec DefaultLauncher => new(ModControl | ModAlt, 0x20); // Ctrl+Alt+Space
    public static HotkeySpec DefaultStop => new(ModControl | ModAlt, 0x51);     // Ctrl+Alt+Q

    private static readonly Dictionary<string, uint> NamedKeys = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Space"] = 0x20, ["Escape"] = 0x1B, ["Esc"] = 0x1B, ["Tab"] = 0x09, ["Enter"] = 0x0D, ["Return"] = 0x0D,
        ["Backspace"] = 0x08, ["Delete"] = 0x2E, ["Del"] = 0x2E, ["Insert"] = 0x2D, ["Ins"] = 0x2D,
        ["Home"] = 0x24, ["End"] = 0x23, ["PageUp"] = 0x21, ["PageDown"] = 0x22,
        ["Up"] = 0x26, ["Down"] = 0x28, ["Left"] = 0x25, ["Right"] = 0x27,
        ["Pause"] = 0x13, ["PrintScreen"] = 0x2C, ["ScrollLock"] = 0x91, ["CapsLock"] = 0x14,
        ["Plus"] = 0xBB, ["Minus"] = 0xBD, ["Comma"] = 0xBC, ["Period"] = 0xBE,
        ["Slash"] = 0xBF, ["Backtick"] = 0xC0, ["Semicolon"] = 0xBA, ["Quote"] = 0xDE,
        ["["] = 0xDB, ["]"] = 0xDD, ["\\"] = 0xDC
    };

    public static bool TryParse(string? text, out HotkeySpec spec, out string error)
    {
        spec = default;
        error = "";
        var trimmed = (text ?? "").Trim();
        if (trimmed.Length == 0)
        {
            error = "快捷键不能为空，例如 Ctrl+Alt+Space";
            return false;
        }
        uint mods = 0, vk = 0;
        foreach (var raw in trimmed.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            switch (raw.ToLowerInvariant())
            {
                case "ctrl": case "control": mods |= ModControl; break;
                case "alt": case "option": mods |= ModAlt; break;
                case "shift": mods |= ModShift; break;
                case "win": case "windows": case "meta": mods |= ModWin; break;
                default:
                    if (!TryParseKey(raw, out var code))
                    {
                        error = $"无法识别快捷键按键：{raw}";
                        return false;
                    }
                    if (vk != 0)
                    {
                        error = "一个快捷键只能包含一个主按键";
                        return false;
                    }
                    vk = code;
                    break;
            }
        }
        if (vk == 0)
        {
            error = "缺少主按键，例如 Ctrl+Alt+Space 中的 Space";
            return false;
        }
        if (mods == 0 && !(vk >= 0x70 && vk <= 0x87))
        {
            error = "为避免误触，全局快捷键至少需要一个 Ctrl/Alt/Shift/Win 修饰键（或使用 F1–F24）";
            return false;
        }
        spec = new HotkeySpec(mods, vk);
        return true;
    }

    private static bool TryParseKey(string raw, out uint vk)
    {
        vk = 0;
        if (NamedKeys.TryGetValue(raw, out var named)) { vk = named; return true; }
        if (raw.Length == 1)
        {
            var c = char.ToUpperInvariant(raw[0]);
            if (c is >= 'A' and <= 'Z') { vk = c; return true; }
            if (c is >= '0' and <= '9') { vk = c; return true; }
        }
        if (raw.Length is 2 or 3 && (raw[0] is 'F' or 'f') && int.TryParse(raw[1..], out var fn) && fn is >= 1 and <= 24)
        {
            vk = (uint)(0x70 + fn - 1);
            return true;
        }
        return false;
    }

    public static string Format(uint mods, uint vk)
    {
        var parts = new List<string>();
        if ((mods & ModControl) != 0) parts.Add("Ctrl");
        if ((mods & ModAlt) != 0) parts.Add("Alt");
        if ((mods & ModShift) != 0) parts.Add("Shift");
        if ((mods & ModWin) != 0) parts.Add("Win");
        parts.Add(VkName(vk));
        return string.Join("+", parts);
    }

    public static string VkName(uint vk)
    {
        foreach (var pair in NamedKeys)
            if (pair.Value == vk && pair.Key.Length > 1) return pair.Key;
        if (vk is >= 'A' and <= 'Z') return ((char)vk).ToString();
        if (vk is >= '0' and <= '9') return ((char)vk).ToString();
        if (vk is >= 0x70 and <= 0x87) return "F" + (vk - 0x70 + 1);
        return "VK" + vk.ToString("X2", CultureInfo.InvariantCulture);
    }
}

/// <summary>Windows Hello 可用性/回退文案与策略（公开 UserConsentVerifier API）。</summary>
public enum WindowsHelloAvailability { Unknown, Available, NotConfigured, Unavailable }

public static class WindowsHelloPolicy
{
    public static string AvailabilityText(WindowsHelloAvailability availability) => availability switch
    {
        WindowsHelloAvailability.Available => "Windows Hello 可用",
        WindowsHelloAvailability.NotConfigured => "系统未配置 Windows Hello（PIN/指纹/人脸）",
        WindowsHelloAvailability.Unavailable => "此设备不支持 Windows Hello",
        _ => "尚未检测 Windows Hello 可用性"
    };

    /// <summary>把 UserConsentVerifierAvailability 枚举值转为应用内可用性（0=Available,1=DeviceNotPresent,2=NotConfiguredForUser,3=DisabledByPolicy,4=DeviceBusy）。</summary>
    public static WindowsHelloAvailability FromAvailabilityResult(int result) => result switch
    {
        0 => WindowsHelloAvailability.Available,
        2 => WindowsHelloAvailability.NotConfigured,
        _ => WindowsHelloAvailability.Unavailable
    };

    /// <summary>把 UserConsentVerificationResult 枚举值转为可用性（仅 Verified=0 视为通过；其余均不可用/未通过）。</summary>
    public static WindowsHelloAvailability FromVerifierResult(int result) => result switch
    {
        0 => WindowsHelloAvailability.Available,
        2 => WindowsHelloAvailability.NotConfigured,
        _ => WindowsHelloAvailability.Unavailable
    };

    public static bool ShouldOffer(bool enabled, WindowsHelloAvailability availability) =>
        enabled && availability == WindowsHelloAvailability.Available;

    public static string FailureFallbackMessage(string? detail = null)
    {
        var suffix = string.IsNullOrWhiteSpace(detail) ? "" : "（" + AppConfig.SanitizeForLog(detail) + "）";
        return "Windows Hello 验证未通过或不可用" + suffix + "；已回退到普通确认，请点击“允许本次动作”。";
    }
}

/// <summary>系统语音识别/合成后端选择：WinRT 优先，SAPI 回退。</summary>
public enum SystemSpeechBackend { WinRt, Sapi, None }

public static class SystemSpeechPolicy
{
    public static SystemSpeechBackend ChooseRecognition(bool winrtAvailable, bool sapiAvailable) =>
        winrtAvailable ? SystemSpeechBackend.WinRt : sapiAvailable ? SystemSpeechBackend.Sapi : SystemSpeechBackend.None;

    public static SystemSpeechBackend ChooseSynthesis(bool winrtAvailable, bool sapiAvailable) =>
        winrtAvailable ? SystemSpeechBackend.WinRt : sapiAvailable ? SystemSpeechBackend.Sapi : SystemSpeechBackend.None;

    public static string UnavailableMessage(bool recognition)
    {
        var what = recognition ? "语音识别" : "语音合成";
        return $"系统未安装可用的 Windows {what}语音包或语言不受支持：请在 设置 → 时间和语言 → 语音 安装中文（zh-CN）语音包，或改用 OpenAI 兼容 / 流式 ASR；文字输入始终可用。";
    }

    /// <summary>应用内语速（0.1–1.0，默认 0.5）映射到 SSML prosody rate（0.2–2.0）。</summary>
    public static double TtsProsodyRate(double speechRate) =>
        Math.Round(Math.Clamp(speechRate, 0.1, 1.0) * 2.0, 2);

    public static int SapiRate(double speechRate) =>
        (int)Math.Round(Math.Clamp((speechRate - 0.5) * 4, -3, 3));

    public static int SapiVolume(double volume) =>
        (int)Math.Round(Math.Clamp(volume, 0, 1) * 100);

    public static string BuildSsml(string text, double speechRate, string? language = "zh-CN", string? voiceName = null)
    {
        var lang = string.IsNullOrWhiteSpace(language) ? "zh-CN" : language.Trim();
        var rate = TtsProsodyRate(speechRate).ToString("0.##", CultureInfo.InvariantCulture);
        var sb = new StringBuilder();
        sb.Append("<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" xml:lang=\"");
        sb.Append(EscapeXml(lang));
        sb.Append("\">");
        if (!string.IsNullOrWhiteSpace(voiceName))
        {
            sb.Append("<voice name=\"");
            sb.Append(EscapeXml(voiceName));
            sb.Append("\">");
        }
        sb.Append("<prosody rate=\"");
        sb.Append(rate);
        sb.Append("\">");
        sb.Append(EscapeXml(text));
        sb.Append("</prosody>");
        if (!string.IsNullOrWhiteSpace(voiceName)) sb.Append("</voice>");
        sb.Append("</speak>");
        return sb.ToString();
    }

    public static string EscapeXml(string? value) =>
        (value ?? "").Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace("\"", "&quot;").Replace("'", "&apos;");
}

/// <summary>Windows 隐私/系统设置入口（只打开系统页，不修改策略、不绕过 UAC/权限）。</summary>
public static class WindowsPermissionGuide
{
    public static IReadOnlyList<(string Title, string Uri)> Links { get; } = new List<(string, string)>
    {
        ("麦克风隐私设置", "ms-settings:privacy-microphone"),
        ("语音隐私设置", "ms-settings:privacy-speech"),
        ("相机隐私设置", "ms-settings:privacy-webcam"),
        ("隐私总览", "ms-settings:privacy"),
        ("声音输入输出设置", "ms-settings:sound"),
        ("启动应用设置", "ms-settings:startupapps")
    };

    public const string StartupRegistryKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public const string StartupValueName = "SkydiveRE";
}
