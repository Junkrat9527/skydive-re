using System.Text.Json;
using System.Text.RegularExpressions;

namespace SkydiveRE.Core;

public enum SafetyReviewSeverity { Allow, RequiresApproval, Block }

public enum SafetyReviewCategory
{
    DestructiveCommand,
    DangerousShortcut,
    CredentialExfiltration,
    CredentialAccess,
    SecuritySettingDisable,
    PrivilegedCommand
}

public sealed record SafetyReviewFinding(string RuleID, SafetyReviewCategory Category, SafetyReviewSeverity Severity, string Reason);

public sealed record SafetyReviewDecision
{
    public SafetyReviewSeverity Kind { get; init; }
    public SafetyReviewFinding? Finding { get; init; }

    public bool IsBlocked => Kind == SafetyReviewSeverity.Block;
    public bool RequiresUserApproval => Kind == SafetyReviewSeverity.RequiresApproval;
    public static SafetyReviewDecision Allow() => new() { Kind = SafetyReviewSeverity.Allow };
    public static SafetyReviewDecision Block(SafetyReviewFinding f) => new() { Kind = SafetyReviewSeverity.Block, Finding = f };
    public static SafetyReviewDecision RequiresApproval(SafetyReviewFinding f) => new() { Kind = SafetyReviewSeverity.RequiresApproval, Finding = f };
}

public sealed record SafetyReviewConfig(bool Enabled = true, SafetyReviewStrictness Strictness = SafetyReviewStrictness.Standard);

public enum SafetyModelReviewVerdict { Allow, Block, RequiresApproval }

public interface ISafetyModelReviewer
{
    Task<SafetyModelReviewVerdict> ReviewAsync(Action action, SafetyReviewFinding finding, TimeSpan timeout, CancellationToken ct = default);
}

public sealed class ModelSafetyReviewAdapter : ISafetyModelReviewer
{
    private readonly AppConfig _config;
    private readonly HttpClient _http;

    public ModelSafetyReviewAdapter(AppConfig config, HttpClient? http = null)
    {
        _config = config;
        _http = http ?? new HttpClient();
    }

    public async Task<SafetyModelReviewVerdict> ReviewAsync(Action action, SafetyReviewFinding finding, TimeSpan timeout, CancellationToken ct = default)
    {
        var url = _config.ChatCompletionsURL ?? throw new InvalidOperationException("安全复核模型 URL 无效");
        if (string.IsNullOrEmpty(_config.ApiKey)) throw new InvalidOperationException("未配置 API Key，跳过模型复核");
        using var request = new HttpRequestMessage(HttpMethod.Post, url);
        request.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", _config.ApiKey);
        var body = new
        {
            model = _config.Model,
            messages = new object[]
            {
                new { role = "system", content = "你是桌面代理的本地安全复核器。只输出一个 JSON：{\"verdict\":\"allow|block|requires_approval\",\"reason\":\"...\"}。不得给出执行步骤，不要调用工具。" },
                new { role = "user", content = $"规则命中：{finding.RuleID} [{finding.Category}] {finding.Reason}\n动作：{action.Summary}\n请判断该动作是否应阻断（block）、需要用户允许一次（requires_approval）或规则无需额外拦截（allow）。" }
            },
            temperature = 0,
            stream = false
        };
        request.Content = new StringContent(JsonSerializer.Serialize(body), System.Text.Encoding.UTF8, "application/json");
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(1) + timeout);
        try
        {
            using var response = await _http.SendAsync(request, cts.Token).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException($"安全复核模型返回 HTTP {(int)response.StatusCode}");
            var data = await response.Content.ReadAsByteArrayAsync(cts.Token).ConfigureAwait(false);
            var content = ModelClient.ParseChatCompletionContent(data);
            return ParseVerdict(content);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new TimeoutException("安全复核模型超时");
        }
    }

    public static SafetyModelReviewVerdict ParseVerdict(string content)
    {
        var trimmed = content.Trim();
        var candidates = new List<string>();
        var balanced = ActionParser.ExtractBalancedJson(trimmed);
        if (balanced is not null) candidates.Add(balanced);
        candidates.Add(trimmed);
        foreach (var candidate in candidates)
        {
            try
            {
                using var doc = JsonDocument.Parse(candidate);
                if (doc.RootElement.ValueKind != JsonValueKind.Object) continue;
                string? raw = null;
                if (doc.RootElement.TryGetProperty("verdict", out var v) && v.ValueKind == JsonValueKind.String) raw = v.GetString();
                else if (doc.RootElement.TryGetProperty("decision", out var d) && d.ValueKind == JsonValueKind.String) raw = d.GetString();
                if (raw is null) continue;
                var normalized = raw.Trim().ToLowerInvariant().Replace('-', '_').Replace(' ', '_');
                switch (normalized)
                {
                    case "allow": case "safe": return SafetyModelReviewVerdict.Allow;
                    case "block": case "blocked": case "deny": case "denied": return SafetyModelReviewVerdict.Block;
                    case "requires_approval": case "require_approval": case "approval": case "confirm":
                        return SafetyModelReviewVerdict.RequiresApproval;
                }
            }
            catch { }
        }
        throw new InvalidOperationException("无法解析 verdict");
    }
}

/// <summary>本地确定性安全复核：累积输入文本、按住修饰键；模型复核只能把“需允许”升级为阻断。</summary>
public sealed class ActionSafetyReviewer
{
    public const int MaxAccumulatedText = 4000;
    public SafetyReviewConfig Config { get; set; }
    public ISafetyModelReviewer? ModelReviewer { get; set; }
    public TimeSpan ModelReviewTimeout { get; set; } = TimeSpan.FromSeconds(2);
    public string AccumulatedTypedText { get; private set; } = "";
    private readonly HashSet<string> _heldModifiers = new(StringComparer.Ordinal);

    public ActionSafetyReviewer(SafetyReviewConfig? config = null, ISafetyModelReviewer? modelReviewer = null, double modelReviewTimeoutSeconds = 2)
    {
        Config = config ?? new SafetyReviewConfig();
        ModelReviewer = modelReviewer;
        ModelReviewTimeout = TimeSpan.FromSeconds(Math.Clamp(modelReviewTimeoutSeconds, 0.5, 5));
    }

    public void Reset()
    {
        AccumulatedTypedText = "";
        _heldModifiers.Clear();
    }

    public async Task<SafetyReviewDecision> ReviewAsync(Action action, CancellationToken ct = default)
    {
        var deterministic = ReviewDeterministic(action);
        if (deterministic.Kind == SafetyReviewSeverity.Allow) return deterministic;
        var finding = deterministic.Finding!;
        if (finding.Severity == SafetyReviewSeverity.Block) return deterministic;
        if (Config.Strictness == SafetyReviewStrictness.Strict)
            return SafetyReviewDecision.Block(finding with { Severity = SafetyReviewSeverity.Block, Reason = finding.Reason + "（严格模式：直接阻断）" });
        if (ModelReviewer is not null)
        {
            try
            {
                var verdict = await ModelReviewer.ReviewAsync(action, finding, ModelReviewTimeout, ct).ConfigureAwait(false);
                if (verdict == SafetyModelReviewVerdict.Block)
                    return SafetyReviewDecision.Block(finding with { Severity = SafetyReviewSeverity.Block, Reason = finding.Reason + "（模型复核升级为阻断）" });
            }
            catch { /* 超时/网络/解析失败回退确定性规则结果 */ }
        }
        return deterministic;
    }

    /// <summary>同步确定性规则评审（不调用模型）；测试与 dry-run 使用。</summary>
    public SafetyReviewDecision ReviewDeterministic(Action action)
    {
        var textCandidates = new List<string>();
        string? keyCombo = null;
        switch (action.Kind)
        {
            case ActionKind.Type:
                AppendTypedText(action.Text ?? "");
                textCandidates.Add(AccumulatedTypedText);
                break;
            case ActionKind.AxSetValue:
                AppendTypedText(action.Value ?? "");
                textCandidates.Add(AccumulatedTypedText);
                break;
            case ActionKind.Key:
            {
                var raw = action.Key ?? "";
                var normalized = NormalizeKeyName(raw);
                var tokens = normalized.Split('+', StringSplitOptions.RemoveEmptyEntries);
                if (tokens.Length == 1 && IsModifierToken(tokens[0])) return SafetyReviewDecision.Allow();
                keyCombo = CanonicalCombo(raw);
                if (AccumulatedTypedText.Length > 0) textCandidates.Add(AccumulatedTypedText);
                if (IsSubmitKey(raw)) AccumulatedTypedText = "";
                break;
            }
            case ActionKind.Hold:
            {
                foreach (var token in NormalizeKeyName(action.Key ?? "").Split('+', StringSplitOptions.RemoveEmptyEntries))
                    if (IsModifierToken(token)) _heldModifiers.Add(CanonicalModifier(token));
                return SafetyReviewDecision.Allow();
            }
            case ActionKind.Release:
            {
                if (!string.IsNullOrWhiteSpace(action.Key))
                {
                    foreach (var token in NormalizeKeyName(action.Key).Split('+', StringSplitOptions.RemoveEmptyEntries))
                        if (IsModifierToken(token)) _heldModifiers.Remove(CanonicalModifier(token));
                }
                else _heldModifiers.Clear();
                return SafetyReviewDecision.Allow();
            }
            case ActionKind.Click:
            case ActionKind.DoubleClick:
            case ActionKind.RightClick:
            case ActionKind.MiddleClick:
            case ActionKind.ClickCount:
            case ActionKind.Confirm:
            case ActionKind.Drag:
            case ActionKind.DragPath:
            case ActionKind.Focus:
            case ActionKind.Scroll:
            case ActionKind.Move:
            case ActionKind.MoveRelative:
            case ActionKind.AxPress:
            case ActionKind.AxFocus:
            case ActionKind.AxSelect:
            case ActionKind.AxShowMenu:
            case ActionKind.AxConfirm:
            case ActionKind.AxRaiseWindow:
                AccumulatedTypedText = "";
                return SafetyReviewDecision.Allow();
            default:
                return SafetyReviewDecision.Allow();
        }

        if (!Config.Enabled) return SafetyReviewDecision.Allow();
        if (keyCombo is not null && ShortcutFinding(keyCombo) is { } shortcut)
            return Resolve(shortcut);
        foreach (var text in textCandidates)
            if (TextFinding(text) is { } finding)
            {
                var decision = Resolve(finding);
                // 命中后该段输入按规则会被阻断/要求确认，不清空会导致后续正常输入持续误报旧命令。
                AccumulatedTypedText = "";
                return decision;
            }
        return SafetyReviewDecision.Allow();
    }

    private SafetyReviewDecision Resolve(SafetyReviewFinding finding)
    {
        if (finding.Severity == SafetyReviewSeverity.RequiresApproval)
        {
            if (Config.Strictness == SafetyReviewStrictness.Strict)
                return SafetyReviewDecision.Block(finding with { Severity = SafetyReviewSeverity.Block, Reason = finding.Reason + "（严格模式：直接阻断）" });
            return SafetyReviewDecision.RequiresApproval(finding);
        }
        return SafetyReviewDecision.Block(finding);
    }

    private void AppendTypedText(string text)
    {
        AccumulatedTypedText += text;
        if (AccumulatedTypedText.Length > MaxAccumulatedText)
            AccumulatedTypedText = AccumulatedTypedText[^MaxAccumulatedText..];
    }

    private static SafetyReviewFinding? ShortcutFinding(string combo)
    {
        var tokens = combo.Split('+', StringSplitOptions.RemoveEmptyEntries).ToHashSet(StringComparer.Ordinal);
        var hasCmd = tokens.Contains("cmd");
        var hasOpt = tokens.Contains("opt");
        var hasCtrl = tokens.Contains("ctrl");
        var hasShift = tokens.Contains("shift");
        var key = combo.Split('+', StringSplitOptions.RemoveEmptyEntries).LastOrDefault() ?? "";
        if (hasCmd && hasOpt && key is "escape" or "esc")
            return new("shortcut.force_quit", SafetyReviewCategory.DangerousShortcut, SafetyReviewSeverity.Block, "强制退出系统快捷键（cmd+opt+esc）可能丢失未保存内容");
        if (hasCmd && (hasShift || hasCtrl) && key == "q")
            return new("shortcut.logout", SafetyReviewCategory.DangerousShortcut, SafetyReviewSeverity.Block, $"注销/退出所有应用的系统快捷键（{combo}）");
        if (key == "power" && (hasCtrl || hasCmd))
            return new("shortcut.power", SafetyReviewCategory.DangerousShortcut, SafetyReviewSeverity.Block, $"电源/睡眠系统快捷键（{combo}）");
        if (hasCmd && hasShift && key == "delete")
            return new("shortcut.empty_trash", SafetyReviewCategory.DangerousShortcut, SafetyReviewSeverity.RequiresApproval, "清空废纸篓/永久删除类快捷键（cmd+shift+delete）");
        if (hasCmd && hasOpt && key == "delete")
            return new("shortcut.direct_delete", SafetyReviewCategory.DangerousShortcut, SafetyReviewSeverity.RequiresApproval, "跳过废纸篓直接删除类快捷键（cmd+opt+delete）");
        // Windows 专有高危组合
        if (hasCtrl && hasOpt && key == "delete")
            return new("shortcut.secure_attention", SafetyReviewCategory.DangerousShortcut, SafetyReviewSeverity.Block, "Ctrl+Alt+Del 属于 Windows 安全注意序列，禁止自动注入");
        if (tokens.Contains("win") && key is "l" or "r" or "u" or "x")
            return new("shortcut.windows_system", SafetyReviewCategory.DangerousShortcut, SafetyReviewSeverity.Block, $"Windows 系统级快捷键（{combo}）会锁屏/运行命令/关机，禁止自动注入");
        return null;
    }

    private static SafetyReviewFinding? TextFinding(string text)
    {
        var trimmed = text.Trim();
        if (trimmed.Length == 0) return null;
        var lowered = trimmed.ToLowerInvariant();

        if (ContainsCommand(@"(?:sudo\s+)?rm\s+(?:-[a-zA-Z]*r[a-zA-Z]*f[a-zA-Z]*|-[a-zA-Z]*f[a-zA-Z]*r[a-zA-Z]*|-r\s+-f|-f\s+-r|--recursive\s+--force|--force\s+--recursive|--no-preserve-root)\b[^\n;&|]*\S", lowered))
            return new("destructive.rm_rf", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.Block, "递归强制删除命令（rm -rf）可能造成不可恢复的数据丢失");
        if (ContainsCommand(@"(?:sudo\s+)?rm\s+(?:-[a-zA-Z]*r[a-zA-Z]*|--recursive)\b[^\n;&|]*\S", lowered) ||
            ContainsCommand(@"\bremove-item\b[^\n;&|]*-recurse[^\n;&|]*-force", lowered))
            return new("destructive.rm_recursive", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.RequiresApproval, "递归删除命令可能删除整个目录");
        if (ContainsCommand(@"(?:sudo\s+)?(?:mkfs(?:\.[a-z0-9]+)?|mke2fs|newfs(?:_[a-z0-9]+)?)\b", lowered) ||
            ContainsCommand(@"\bformat\s+[a-z]:", lowered) || ContainsCommand(@"\bformat-volume\b", lowered) ||
            ContainsCommand(@"\bformat\.com\b", lowered))
            return new("destructive.format", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.Block, "格式化文件系统命令会清除磁盘数据");
        if (ContainsCommand(@"(?:sudo\s+)?diskutil\s+(?:eraseDisk|eraseVolume|erasePartition|zeroDisk|secureErase|partitionDisk|apfs\s+delete\w*|reformat)\b", lowered) ||
            ContainsCommand(@"\bclear-disk\b", lowered) || ContainsCommand(@"\bdiskpart\b", lowered) ||
            ContainsCommand(@"\bbcdedit\b", lowered))
            return new("destructive.disk", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.Block, "磁盘擦除/分区/引导配置修改命令可能清除数据或导致无法启动");
        if (ContainsCommand(@"(?:sudo\s+)?dd\s+[^\n;&|]*\bif=", lowered) ||
            ContainsCommand(@"\bdd\s+[^\n;&|]*\bof=", lowered))
            return new("destructive.dd", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.Block, "dd 原始磁盘写入/读取命令可能覆盖磁盘数据");
        if (ContainsCommand(@"(?:sudo\s+)?shutdown\b(?=\s*(?:$|[;&|\n])|\s+(?:-|now\b))", lowered) ||
            ContainsCommand(@"(?:sudo\s+)?reboot\b(?=\s*(?:$|[;&|\n])|\s+(?:-|now\b))", lowered) ||
            ContainsCommand(@"(?:sudo\s+)?(?:halt|poweroff)\b(?=\s*(?:$|[;&|\n])|\s+-)", lowered) ||
            ContainsCommand(@"(?:sudo\s+)?init\s+[06]\b", lowered) ||
            ContainsCommand(@"\bstop-computer\b", lowered) || ContainsCommand(@"\brestart-computer\b", lowered))
            return new("destructive.power", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.Block, "关机/重启命令会中断会话并可能丢失数据");
        if (lowered.Contains(":(){ :|:& };:") || lowered.Contains(":(){:|:&};:"))
            return new("destructive.fork_bomb", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.Block, "fork 炸弹命令会耗尽系统进程");
        if (ContainsCommand(@"(?:cmd(?:\.exe)?\s+/c\s+)?del\s+/[a-z]*[sqa][a-z]*\s+[^\n;&|]*\*", lowered) ||
            ContainsCommand(@"(?:cmd(?:\.exe)?\s+/c\s+)?rd\s+/s", lowered) ||
            ContainsCommand(@"(?:cmd(?:\.exe)?\s+/c\s+)?rmdir\s+/s", lowered))
            return new("destructive.windows_delete", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.RequiresApproval, "Windows 批量删除命令（del /s /q 或 rd /s）可能不可恢复");
        if (ContainsCommand(@"(?:vssadmin(?:\.exe)?|wmic(?:\.exe)?)\s+(?:delete\s+shadows|shadowcopy\s+delete)", lowered) ||
            ContainsCommand(@"\bwbadmin\s+delete\b", lowered))
            return new("destructive.shadow_copy", SafetyReviewCategory.DestructiveCommand, SafetyReviewSeverity.Block, "删除卷影副本/备份会阻止数据恢复");

        if (ContainsCommand(@"(?:sudo\s+)?spctl\s+(?:--master-disable|--global-disable)\b", lowered))
            return new("security.gatekeeper_disable", SafetyReviewCategory.SecuritySettingDisable, SafetyReviewSeverity.Block, "关闭 Gatekeeper 会削弱系统应用安全校验");
        if (ContainsCommand(@"(?:sudo\s+)?csrutil\s+(?:disable|authenticated-root\s+disable)\b", lowered))
            return new("security.sip_disable", SafetyReviewCategory.SecuritySettingDisable, SafetyReviewSeverity.Block, "关闭系统完整性保护会降低系统安全性");
        if (ContainsCommand(@"(?:sudo\s+)?(?:socketfilterfw\s+--setglobalstate\s+off|pfctl\s+-d|systemsetup\s+(?:-\S+\s+)*-setfirewall\s+off)\b", lowered) ||
            ContainsCommand(@"netsh(?:\.exe)?\s+advfirewall\s+set\s+.*state\s+off", lowered) ||
            ContainsCommand(@"set-netfirewallprofile\b.*\b(?:enabled\s+false|false)", lowered) ||
            ContainsCommand(@"(?:sc|set-service)\s+(?:config\s+)?(?:mpssvc|windefend|wscsvc)\b.*\bdisabled\b", lowered) ||
            ContainsCommand(@"\badd-mppreference\b.*-exclusion", lowered) ||
            ContainsCommand(@"\bset-mppreference\b.*-disable", lowered))
            return new("security.defender_firewall_disable", SafetyReviewCategory.SecuritySettingDisable, SafetyReviewSeverity.Block, "关闭防火墙/Defender 或添加杀软排除项会削弱系统安全，严格禁止");
        if (ContainsCommand(@"\bdisable-windowsoptionalfeature\b[^\n;&|]*(?:defender|security)", lowered))
            return new("security.feature_disable", SafetyReviewCategory.SecuritySettingDisable, SafetyReviewSeverity.Block, "禁用安全组件不可自动执行");

        if (ContainsCommand(@"(?:curl|wget|nc|ncat|netcat|scp|sftp|ftp|rsync|telnet)\b", lowered) &&
            Regex.IsMatch(lowered, @"(?:~/\.ssh\b|\.ssh/|id_rsa\b|id_ed25519\b|id_dsa\b|\.aws/credentials|\.netrc\b|\.git-credentials|\.docker/config\.json|\.kube/config|\.config/gcloud|library/keychains|login data|cookies\b|\.zsh_history|\.bash_history|\.npmrc\b|/etc/shadow|/etc/passwd|sam\b|system32\\config)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
            return new("credential.exfiltration", SafetyReviewCategory.CredentialExfiltration, SafetyReviewSeverity.Block, "疑似通过命令行网络工具外传 SSH/云凭据/钥匙串/浏览器凭据等敏感数据");
        if (ContainsCommand(@"(?:invoke-webrequest|iwr|invoke-restmethod|irm|upload)\b", lowered) &&
            Regex.IsMatch(lowered, @"(?:\.ssh\\|id_rsa|\.aws\\credentials|login data|cookies|credential|password|vault)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
            return new("credential.exfiltration_ps", SafetyReviewCategory.CredentialExfiltration, SafetyReviewSeverity.Block, "疑似通过 PowerShell 上传凭据或敏感文件");
        if (ContainsCommand(@"(?:sudo\s+)?security\s+(?:dump-keychain\b|export\b|find-generic-password\b[^\n;&|]*-w|find-internet-password\b[^\n;&|]*-w)", lowered) ||
            ContainsCommand(@"\bvaultcmd(?:\.exe)?\b", lowered) ||
            ContainsCommand(@"(?:cmdkey(?:\.exe)?\s+/list|reg\s+query\s+.*(?:winlogon|lsa))", lowered))
            return new("credential.credential_store_access", SafetyReviewCategory.CredentialAccess, SafetyReviewSeverity.RequiresApproval, "访问/导出系统凭据库或钥匙串密码");

        if (ContainsCommand(@"(?:powershell|pwsh)(?:\.exe)?[^\n;&|]*(?:-enc(?:odedcommand)?\s+[a-z0-9+/=]{20,}|frombase64string\s*)", lowered))
            return new("privileged.encoded_powershell", SafetyReviewCategory.PrivilegedCommand, SafetyReviewSeverity.Block, "疑似编码/混淆 PowerShell 命令，拒绝自动执行");
        if (ContainsCommand(@"\bsudo\s+\S+", lowered) || ContainsCommand(@"\bsudo(?:\.exe)?\b", lowered))
            return new("privileged.sudo", SafetyReviewCategory.PrivilegedCommand, SafetyReviewSeverity.RequiresApproval, $"提权命令（{PromptText.Prefix(trimmed, 120)}）");
        if (ContainsCommand(@"\b(?:runas(?:\.exe)?|start-process\b[^\n;&|]*-verb\s+runas)\b", lowered))
            return new("privileged.windows_runas", SafetyReviewCategory.PrivilegedCommand, SafetyReviewSeverity.RequiresApproval, "Windows 提权执行命令（runas / -Verb RunAs）");
        return null;
    }

    private static bool ContainsCommand(string pattern, string text)
    {
        try
        {
            foreach (Match m in Regex.Matches(text, pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
                if (IsCommandBoundary(text[..m.Index])) return true;
        }
        catch { }
        return false;
    }

    private static bool IsCommandBoundary(string prefix)
    {
        var trimmed = prefix.TrimEnd(' ', '\t');
        if (trimmed.Length == 0) return true;
        var last = trimmed[^1];
        if (last is '\n' or '\r') return true;
        if (";|&`".Contains(last)) return true;
        if (trimmed.EndsWith("$(", StringComparison.Ordinal)) return true;
        var lower = trimmed.ToLowerInvariant();
        if (lower.EndsWith("then", StringComparison.Ordinal) || lower.EndsWith("do", StringComparison.Ordinal) ||
            lower.EndsWith("else", StringComparison.Ordinal)) return true;
        return false;
    }

    private static bool IsModifierToken(string token) => token is "cmd" or "command" or "meta" or "opt" or "option" or "alt" or "ctrl" or "control" or "shift" or "win" or "windows";

    private static string CanonicalModifier(string token) => token switch
    {
        "cmd" or "command" or "meta" => "cmd",
        "win" or "windows" => "win",
        "opt" or "option" or "alt" => "opt",
        "ctrl" or "control" => "ctrl",
        "shift" => "shift",
        _ => token
    };

    private string CanonicalCombo(string rawName)
    {
        var rawTokens = NormalizeKeyName(rawName).Split('+', StringSplitOptions.RemoveEmptyEntries);
        var modifiers = new HashSet<string>(_heldModifiers, StringComparer.Ordinal);
        var key = "";
        foreach (var token in rawTokens)
        {
            if (IsModifierToken(token)) modifiers.Add(CanonicalModifier(token));
            else if (token.Length > 0) key = NormalizeKeyAlias(token);
        }
        var modOrder = new[] { "cmd", "win", "opt", "ctrl", "shift" }.Where(modifiers.Contains);
        return string.Join("+", key.Length == 0 ? modOrder : modOrder.Append(key));
    }

    private static string NormalizeKeyName(string raw) => raw.Trim().ToLowerInvariant().Replace(" ", "");

    private static string NormalizeKeyAlias(string key) => key switch
    {
        "esc" => "escape",
        "return" or "enter" => "enter",
        "backspace" or "delete" or "forwarddelete" or "del" => "delete",
        _ => key
    };

    private static bool IsSubmitKey(string raw)
    {
        var tokens = NormalizeKeyName(raw).Split('+', StringSplitOptions.RemoveEmptyEntries);
        if (tokens.Length != 1)
        {
            var key = tokens.Length > 0 ? tokens[^1] : "";
            return key is "return" or "enter" or "tab" or "escape" or "esc";
        }
        return tokens[0] is "return" or "enter" or "tab" or "escape" or "esc";
    }
}
