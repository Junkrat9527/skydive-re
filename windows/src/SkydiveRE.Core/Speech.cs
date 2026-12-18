using System.Text.RegularExpressions;

namespace SkydiveRE.Core;

public enum SpeechTaskOrigin { Voice, Text }

public enum SpeechEventKind { FinalAnswer, Clarification, Blocked, SafetyReview, Error }

public enum SpeechSkipReason
{
    PolicyOff,
    TextOnlyTask,
    Listening,
    ApprovalActive,
    NonSpeakableEvent,
    EmptyText,
    Duplicate,
    Unavailable
}

public static class SpeechDisplay
{
    public static string DisplayText(this SpeechSkipReason reason) => reason switch
    {
        SpeechSkipReason.PolicyOff => "策略关闭",
        SpeechSkipReason.TextOnlyTask => "非语音任务",
        SpeechSkipReason.Listening => "正在监听（防回声）",
        SpeechSkipReason.ApprovalActive => "安全审批中",
        SpeechSkipReason.NonSpeakableEvent => "非关键事件",
        SpeechSkipReason.EmptyText => "清洗后为空",
        SpeechSkipReason.Duplicate => "重复文本",
        SpeechSkipReason.Unavailable => "无可用语音或系统失败",
        _ => reason.ToString()
    };
}

public readonly record struct SpeechOutputDecision(bool ShouldSpeak, SpeechSkipReason? SkipReason)
{
    public static SpeechOutputDecision Speak() => new(true, null);
    public static SpeechOutputDecision Skip(SpeechSkipReason r) => new(false, r);
}

public static class SpeechOutputPolicyEvaluator
{
    public static SpeechOutputDecision Decide(SpeechOutputPolicy policy, SpeechTaskOrigin origin, SpeechEventKind ev,
        bool isListening = false, bool approvalActive = false)
    {
        if (policy == SpeechOutputPolicy.Off) return SpeechOutputDecision.Skip(SpeechSkipReason.PolicyOff);
        if (isListening) return SpeechOutputDecision.Skip(SpeechSkipReason.Listening);
        if (approvalActive) return SpeechOutputDecision.Skip(SpeechSkipReason.ApprovalActive);
        return policy switch
        {
            SpeechOutputPolicy.VoiceOnly => origin == SpeechTaskOrigin.Voice ? SpeechOutputDecision.Speak() : SpeechOutputDecision.Skip(SpeechSkipReason.TextOnlyTask),
            SpeechOutputPolicy.Always => SpeechOutputDecision.Speak(),
            _ => SpeechOutputDecision.Skip(SpeechSkipReason.PolicyOff)
        };
    }
}

public static class SpeechEventClassifier
{
    public static bool IsClarification(string? text)
    {
        var trimmed = (text ?? "").Trim();
        if (trimmed.Length == 0) return false;
        if (trimmed.EndsWith('?') || trimmed.EndsWith('？')) return true;
        var lower = trimmed.ToLowerInvariant();
        string[] markers =
        {
            "请确认", "请选择", "需要我", "是否", "你希望", "要不要", "哪一个", "哪一项",
            "confirm", "which one", "should i", "do you want", "would you like"
        };
        return markers.Any(m => lower.Contains(m, StringComparison.Ordinal));
    }

    public static SpeechEventKind? Classify(string taskStatus, string? finalMessage)
    {
        var trimmed = (finalMessage ?? "").Trim();
        switch (taskStatus)
        {
            case TaskCheckpoint.StatusCompleted:
                if (trimmed.Length == 0) return null;
                return IsClarification(trimmed) ? SpeechEventKind.Clarification : SpeechEventKind.FinalAnswer;
            case TaskCheckpoint.StatusBlocked:
                if (trimmed.Length == 0) return SpeechEventKind.Blocked;
                var lower = trimmed.ToLowerInvariant();
                return lower.Contains("安全复核") || lower.Contains("guardian") || lower.Contains("safety review")
                    ? SpeechEventKind.SafetyReview : SpeechEventKind.Blocked;
            case TaskCheckpoint.StatusFailed:
                return trimmed.Length == 0 ? null : SpeechEventKind.Error;
            default:
                return null;
        }
    }
}

/// <summary>朗读文本清洗：去代码块、JSON 动作、坐标/Markdown/URL，避免把动作指令念出来。</summary>
public static class SpeechTextSanitizer
{
    public const int DefaultMaxChars = 400;
    public const int MinChars = 40;
    public const int MaxChars = 1000;

    public static string Sanitize(string? raw, int maxChars = DefaultMaxChars)
    {
        var limit = Math.Clamp(maxChars, MinChars, MaxChars);
        if (string.IsNullOrWhiteSpace(raw)) return "";
        var text = raw.Replace("\r\n", "\n").Replace('\r', '\n');
        text = Regex.Replace(text, "```[\\s\\S]*?```", " ");
        text = Regex.Replace(text, "```[\\s\\S]*$", " ");
        text = Regex.Replace(text, "\\[\\s*\\{[^{}]*\"action\"\\s*:[^{}]*\\}\\s*\\]", " ");
        text = Regex.Replace(text, "\\{[^{}]*\"action\"\\s*:[^{}]*\\}", " ");
        text = Regex.Replace(text, "\\{[^{}]*\"actions\"\\s*:[^{}]*\\}", " ");

        var keptLines = new List<string>();
        foreach (var rawLine in text.Split('\n'))
        {
            var line = rawLine.Trim();
            if (line.Length == 0) continue;
            if (Regex.IsMatch(line, @"^(click|double_click|right_click|move|drag|type|key|hotkey|scroll|wait|done|inspect|fill|press|screenshot_region|focus|draw_\w+|note_\w+|ax_\w+)\b", RegexOptions.IgnoreCase))
                continue;
            line = Regex.Replace(line, @"https?://\S+", "");
            line = Regex.Replace(line, @"[*_`#>]+", "");
            line = Regex.Replace(line, @"\s+", " ").Trim();
            if (line.Length > 0) keptLines.Add(line);
        }
        var result = string.Join("\n", keptLines).Trim();
        if (result.Length > limit) result = result[..limit] + "…";
        return result;
    }
}
