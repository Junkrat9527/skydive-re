using System.Text.RegularExpressions;

namespace SkydiveRE.Core;

public sealed record SafetyContext
{
    public string? FrontmostExecutable { get; init; }
    public string? FrontmostName { get; init; }
    public bool SecureInput { get; init; }
    public bool FocusedIsSecureTextField { get; init; }
    public bool IsSecureDesktop { get; init; }
    public bool IsElevatedWindow { get; init; }
    public RectD ScreenBounds { get; init; } = new(0, 0, 1920, 1080);
}

public enum SafetyVerdict { Allow, Block }

public readonly record struct SafetyDecision(SafetyVerdict Verdict, string? Reason)
{
    public bool IsAllowed => Verdict == SafetyVerdict.Allow;
    public static SafetyDecision Allow() => new(SafetyVerdict.Allow, null);
    public static SafetyDecision Block(string reason) => new(SafetyVerdict.Block, reason);
}

public readonly record struct SafetyGate
{
    public const int DefaultMaxWaitMs = 30_000;
    public int MaxActionsPerStep { get; init; }
    public int MaxWaitMs { get; init; }
    public int MaxTypeLength { get; init; }
    public HashSet<string> ProtectedExecutables { get; init; }

    public SafetyGate(int maxActionsPerStep = 12, int maxWaitMs = DefaultMaxWaitMs,
        int maxTypeLength = 2000, HashSet<string>? protectedExecutables = null)
    {
        MaxActionsPerStep = maxActionsPerStep;
        MaxWaitMs = maxWaitMs;
        MaxTypeLength = maxTypeLength;
        ProtectedExecutables = protectedExecutables ?? DefaultProtectedExecutables();
    }

    public static HashSet<string> DefaultProtectedExecutables() => new(StringComparer.OrdinalIgnoreCase)
    {
        "LogonUI.exe", "consent.exe", "LockApp.exe", "CredentialUIBroker.exe",
        "SecurityHealthSystray.exe", "SecurityHealthUI.exe", "1Password.exe",
        "Bitwarden.exe", "KeePass.exe", "KeePassXC.exe", "Dashlane.exe", "msedge.exe"
    };

    public static bool IsDangerousSystemKeyCombo(string? rawName)
    {
        if (string.IsNullOrWhiteSpace(rawName)) return false;
        var normalized = rawName.Trim().ToLowerInvariant().Replace(" ", "");
        var tokens = normalized.Split('+', StringSplitOptions.RemoveEmptyEntries);
        var set = new HashSet<string>(tokens, StringComparer.Ordinal);
        var hasWin = set.Contains("win") || set.Contains("cmd") || set.Contains("meta") || set.Contains("command");
        var hasAlt = set.Contains("alt") || set.Contains("opt") || set.Contains("option");
        var hasCtrl = set.Contains("ctrl") || set.Contains("control");
        var hasShift = set.Contains("shift");
        var key = tokens.Length > 0 ? tokens[^1] : "";
        // Alt+F4 关闭当前应用需要允许；Ctrl+Alt+Del、Win+L、Alt+F4 系统级不直接注入（无法安全模拟）。
        if (hasCtrl && hasAlt && key == "delete") return true;
        if (hasWin && key is "l" or "u" or "r" or "x" or "i") return true;
        if (hasWin && hasCtrl && key is "d" or "f4") return true;
        if (hasAlt && key == "f4" && hasWin) return true;
        if (key is "power" or "sleep") return true;
        _ = hasShift;
        return false;
    }

    public SafetyDecision Evaluate(Action action, int index, int total, SafetyContext context)
    {
        if (action.Kind == ActionKind.Done) return SafetyDecision.Allow();
        if (index >= MaxActionsPerStep)
            return SafetyDecision.Block($"单轮动作数超过上限（{MaxActionsPerStep}）");
        if (action.Kind is ActionKind.Release or ActionKind.ReleaseMouse or ActionKind.Inspect or
            ActionKind.ClearAnnotations or ActionKind.AxQuery or ActionKind.AxActions or
            ActionKind.NoteList or ActionKind.NoteRead or ActionKind.NoteWrite or
            ActionKind.NoteAppend or ActionKind.NoteLink)
            return SafetyDecision.Allow();

        if (action.Kind == ActionKind.Wait)
        {
            if (action.DelayMs < 0 || action.DelayMs > MaxWaitMs)
                return SafetyDecision.Block($"wait {action.DelayMs}ms 超出允许范围 0...{MaxWaitMs}ms");
            return SafetyDecision.Allow();
        }

        if (context.IsSecureDesktop)
            return SafetyDecision.Block("当前位于 Windows 安全桌面（UAC/锁屏），拒绝任何自动化输入");
        if (context.FocusedIsSecureTextField)
            return SafetyDecision.Block("前台焦点位于密码/安全输入框，拒绝键鼠注入");
        if (context.SecureInput)
            return SafetyDecision.Block("系统处于安全输入模式，拒绝键鼠注入");
        var exe = context.FrontmostExecutable ?? "";
        if (!string.IsNullOrEmpty(exe) && ProtectedExecutables.Contains(Path.GetFileName(exe)))
            return SafetyDecision.Block($"前台是受保护的登录/凭据/安全界面（{context.FrontmostName ?? exe}），拒绝执行");
        if (context.IsElevatedWindow)
            return SafetyDecision.Block("前台窗口以管理员权限运行，出于安全考虑拒绝向提权窗口注入输入");

        switch (action.Kind)
        {
            case ActionKind.Type:
                if ((action.Text?.Length ?? 0) > MaxTypeLength)
                    return SafetyDecision.Block($"type 文本长度 {action.Text?.Length ?? 0} 超过上限 {MaxTypeLength}");
                return SafetyDecision.Allow();
            case ActionKind.Key:
            case ActionKind.Hold:
                if (IsDangerousSystemKeyCombo(action.Key)) return SafetyDecision.Block($"拒绝危险系统快捷键：{action.Key}");
                return SafetyDecision.Allow();
            case ActionKind.Click:
            case ActionKind.DoubleClick:
            case ActionKind.RightClick:
            case ActionKind.MiddleClick:
            case ActionKind.ClickCount:
            case ActionKind.Confirm:
            case ActionKind.Move:
                return CheckBounds(action.X, action.Y, context);
            case ActionKind.MoveRelative:
                if (!double.IsFinite(action.Dx) || !double.IsFinite(action.Dy) ||
                    Math.Abs(action.Dx) > 10000 || Math.Abs(action.Dy) > 10000)
                    return SafetyDecision.Block($"相对移动距离过大或非法: dx={action.Dx}, dy={action.Dy}");
                return SafetyDecision.Allow();
            case ActionKind.Drag:
                return FirstBlock(CheckBounds(action.FromX, action.FromY, context),
                    CheckBounds(action.ToX, action.ToY, context));
            case ActionKind.DragPath:
                if (action.Points is null || action.Points.Count == 0) return SafetyDecision.Block("drag_path 路径为空");
                foreach (var p in action.Points)
                {
                    var d = CheckBounds(p.X, p.Y, context);
                    if (!d.IsAllowed) return d;
                }
                return SafetyDecision.Allow();
            case ActionKind.HoldMouse:
                return action.Button is "left" or "right" or "middle" ? SafetyDecision.Allow() : SafetyDecision.Block($"不支持的鼠标键: {action.Button}");
            case ActionKind.ClipboardWrite:
                if ((action.Text?.Length ?? 0) > Math.Max(MaxTypeLength, 100_000))
                    return SafetyDecision.Block("clipboard_write 文本过长");
                return SafetyDecision.Allow();
            case ActionKind.ScreenshotRegion:
                if (!double.IsFinite(action.Width) || !double.IsFinite(action.Height) || action.Width <= 0 || action.Height <= 0)
                    return SafetyDecision.Block("screenshot_region 宽高必须为正");
                return FirstBlock(CheckBounds(action.X, action.Y, context),
                    CheckBounds(action.X + action.Width, action.Y + action.Height, context));
            case ActionKind.Focus:
                var target = (action.Target ?? "").Trim().ToLowerInvariant();
                if (target is not ("frontmost" or "window" or "main" or "menu" or "toolbar" or "next" or "previous" or "application" or "app" or "desktop"))
                    return SafetyDecision.Block($"不支持的焦点目标: {action.Target}");
                return SafetyDecision.Allow();
            case ActionKind.DrawArrow:
            case ActionKind.DrawLine:
                return FirstBlock(CheckBounds(action.FromX, action.FromY, context),
                    CheckBounds(action.ToX, action.ToY, context));
            case ActionKind.DrawArrowStyled:
                return FirstBlock(CheckStyle(action.LineWidth, action.Opacity), CheckBounds(action.FromX, action.FromY, context),
                    CheckBounds(action.ToX, action.ToY, context));
            case ActionKind.DrawText:
                if ((action.Text?.Length ?? 0) > 500) return SafetyDecision.Block("draw_text 文本过长");
                if (action.Size < 8 || action.Size > 160) return SafetyDecision.Block("draw_text 字号超出范围 8...160");
                return CheckBounds(action.X, action.Y, context);
            case ActionKind.DrawTextStyled:
                if ((action.Text?.Length ?? 0) > 500) return SafetyDecision.Block("draw_text 文本过长");
                if (action.Size < 8 || action.Size > 160) return SafetyDecision.Block("draw_text 字号超出范围 8...160");
                if (action.Alignment is not ("left" or "center" or "right"))
                    return SafetyDecision.Block($"draw_text alignment 非法: {action.Alignment}");
                if (action.Background?.Length > 64) return SafetyDecision.Block("draw_text background 过长");
                return FirstBlock(CheckStyle(4, action.Opacity), CheckBounds(action.X, action.Y, context));
            case ActionKind.DrawRect:
            case ActionKind.DrawEllipse:
            case ActionKind.DrawHighlight:
                return FirstBlock(CheckStyle(action.Kind == ActionKind.DrawHighlight ? 4 : action.LineWidth, action.Opacity),
                    CheckRect(action.X, action.Y, action.Width, action.Height, context));
            case ActionKind.DrawPath:
                if (action.Points is null || action.Points.Count == 0) return SafetyDecision.Block("draw_path 路径为空");
                if (action.Points.Count > 4000) return SafetyDecision.Block($"draw_path 点数过多（{action.Points.Count} > 4000）");
                if (!CheckStyle(action.LineWidth, action.Opacity).IsAllowed) return CheckStyle(action.LineWidth, action.Opacity);
                foreach (var p in action.Points)
                {
                    var d = CheckBounds(p.X, p.Y, context);
                    if (!d.IsAllowed) return d;
                }
                return SafetyDecision.Allow();
            case ActionKind.DrawBadge:
                if (action.Number is <= 0) return SafetyDecision.Block("draw_badge number 必须为正整数");
                if (action.Size < 12 || action.Size > 120) return SafetyDecision.Block("draw_badge 尺寸超出范围 12...120");
                return FirstBlock(CheckStyle(4, action.Opacity), CheckBounds(action.X, action.Y, context));
            case ActionKind.Spotlight:
            case ActionKind.DimScreen:
                if (action.Kind == ActionKind.DimScreen && !(action.Width > 0 && action.Height > 0))
                    return SafetyDecision.Allow();
                return FirstBlock(CheckStyle(4, action.Opacity), CheckRect(action.X, action.Y, action.Width, action.Height, context));
            case ActionKind.RemoveAnnotation:
                var id = (action.Target ?? "").Trim();
                return id.Length is > 0 and <= 128 ? SafetyDecision.Allow() : SafetyDecision.Block("remove_annotation id 非法");
            case ActionKind.InvertScreen:
                if (!(action.Width > 0 && action.Height > 0)) return SafetyDecision.Allow();
                return FirstBlock(CheckBounds(action.X, action.Y, context),
                    CheckBounds(action.X + action.Width, action.Y + action.Height, context));
            case ActionKind.AxSetValue:
                if ((action.Value?.Length ?? 0) > MaxTypeLength)
                    return SafetyDecision.Block($"ax_set_value 文本长度 {action.Value?.Length ?? 0} 超过上限 {MaxTypeLength}");
                return SafetyDecision.Allow();
            case ActionKind.AxPress:
            case ActionKind.AxFocus:
            case ActionKind.AxSelect:
            case ActionKind.AxShowMenu:
            case ActionKind.AxConfirm:
            case ActionKind.AxRaiseWindow:
                return SafetyDecision.Allow();
            default:
                return SafetyDecision.Allow();
        }
    }

    private static SafetyDecision CheckStyle(double lineWidth, double opacity)
    {
        if (!double.IsFinite(lineWidth) || lineWidth < 0.5 || lineWidth > 64)
            return SafetyDecision.Block("批注线宽超出范围 0.5...64");
        if (!double.IsFinite(opacity) || opacity < 0 || opacity > 1)
            return SafetyDecision.Block("批注透明度超出范围 0...1");
        return SafetyDecision.Allow();
    }

    private static SafetyDecision CheckRect(double x, double y, double w, double h, SafetyContext ctx)
    {
        if (!double.IsFinite(x) || !double.IsFinite(y) || !double.IsFinite(w) || !double.IsFinite(h) || w <= 0 || h <= 0)
            return SafetyDecision.Block("批注区域坐标/宽高非法");
        return FirstBlock(CheckBounds(x, y, ctx), CheckBounds(x + w, y + h, ctx));
    }

    private static SafetyDecision CheckBounds(double x, double y, SafetyContext context)
    {
        var bounds = context.ScreenBounds.Inset(-2, -2);
        if (!double.IsFinite(x) || !double.IsFinite(y) || !bounds.Contains(x, y))
            return SafetyDecision.Block($"坐标 ({x}, {y}) 超出屏幕范围 ({bounds.MinX}, {bounds.MinY}, {bounds.Width}x{bounds.Height})");
        return SafetyDecision.Allow();
    }

    private static SafetyDecision FirstBlock(params SafetyDecision[] decisions)
    {
        foreach (var d in decisions) if (!d.IsAllowed) return d;
        return SafetyDecision.Allow();
    }
}

public static class RiskPolicy
{
    public static string? RiskReason(Action action) => action.Kind switch
    {
        ActionKind.Click or ActionKind.DoubleClick => "点击/双击可能触发发送、删除、关闭等界面操作",
        ActionKind.RightClick => "右键可能弹出菜单并触发后续操作",
        ActionKind.MiddleClick or ActionKind.ClickCount or ActionKind.Confirm => "点击/多次点击/确认点击可能触发界面操作",
        ActionKind.Drag or ActionKind.DragPath => "拖拽可能移动/删除文件或选择内容",
        ActionKind.Type => "文本输入可能触发发送、提交或修改内容",
        ActionKind.Key => "按键可能触发回车提交、删除、关闭或退出",
        ActionKind.Hold => "按住按键可能与后续操作组合成快捷键",
        ActionKind.HoldMouse or ActionKind.ReleaseMouse => "按住/松开鼠标键可能与拖拽或选择组合",
        ActionKind.ClipboardWrite or ActionKind.ClipboardClear => "写入/清空剪贴板会覆盖用户当前剪贴板内容",
        ActionKind.Focus => "聚焦应用/窗口/菜单/工具栏可能切换当前前台界面",
        ActionKind.AxPress or ActionKind.AxConfirm => "按元素执行操作可能触发按钮、菜单或提交操作",
        ActionKind.AxSetValue => "写入文本可能触发提交或修改内容",
        ActionKind.AxSelect or ActionKind.AxShowMenu or ActionKind.AxRaiseWindow => "选中/弹出菜单/抬起窗口可能改变界面状态",
        ActionKind.AxFocus => "聚焦元素可能切换输入焦点",
        _ => null
    };

    public static bool RequiresConfirmation(Action action) => RiskReason(action) is not null;
}
