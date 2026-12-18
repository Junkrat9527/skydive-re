using System.Globalization;

namespace SkydiveRE.Core;

public readonly record struct PointD(double X, double Y);

public readonly record struct RectD(double X, double Y, double Width, double Height)
{
    public double MinX => X;
    public double MinY => Y;
    public double MaxX => X + Width;
    public double MaxY => Y + Height;

    public bool Contains(double x, double y, double inset = 0)
        => x >= MinX - inset && x <= MaxX + inset && y >= MinY - inset && y <= MaxY + inset;

    public RectD Inset(double dx, double dy)
        => new(X + dx, Y + dy, Math.Max(0, Width - dx * 2), Math.Max(0, Height - dy * 2));
}

public enum ActionKind
{
    Click,
    DoubleClick,
    RightClick,
    MiddleClick,
    ClickCount,
    Move,
    MoveRelative,
    Drag,
    DragPath,
    Type,
    Key,
    Hold,
    Release,
    HoldMouse,
    ReleaseMouse,
    Scroll,
    Wait,
    Confirm,
    Inspect,
    ClipboardRead,
    ClipboardWrite,
    ClipboardClear,
    ScreenshotRegion,
    Focus,
    DrawArrow,
    DrawText,
    DrawLine,
    DrawRect,
    DrawEllipse,
    DrawHighlight,
    DrawPath,
    DrawBadge,
    Spotlight,
    DimScreen,
    UndoAnnotation,
    RedoAnnotation,
    RemoveAnnotation,
    ClearAnnotations,
    InvertScreen,
    NoteList,
    NoteRead,
    NoteWrite,
    NoteAppend,
    NoteLink,
    AxQuery,
    AxActions,
    AxPress,
    AxFocus,
    AxSetValue,
    AxSelect,
    AxShowMenu,
    AxConfirm,
    AxRaiseWindow,
    Done
}

public sealed record AXQuerySpec
{
    public string? Role { get; init; }
    public string? Title { get; init; }
    public string? Label { get; init; }
    public string? Value { get; init; }
    public string? Identifier { get; init; }
    public string? Text { get; init; }
    public bool Exact { get; init; }
    public bool CaseSensitive { get; init; }
    public int Limit { get; init; } = 20;

    public bool IsEmpty =>
        string.IsNullOrWhiteSpace(Role) && string.IsNullOrWhiteSpace(Title) &&
        string.IsNullOrWhiteSpace(Label) && string.IsNullOrWhiteSpace(Value) &&
        string.IsNullOrWhiteSpace(Identifier) && string.IsNullOrWhiteSpace(Text);

    public string Summary =>
        $"query={PromptText.Quote(Text ?? "")} role={PromptText.Quote(Role ?? "")} title={PromptText.Quote(Title ?? "")} limit={Limit}";
}

public sealed record AXTargetSpec
{
    public int? ElementID { get; init; }
    public string? Query { get; init; }
    public string? Role { get; init; }
    public string? Identifier { get; init; }
    public string? Title { get; init; }
    public bool Exact { get; init; }

    public bool IsEmpty =>
        ElementID is null && string.IsNullOrWhiteSpace(Query) && string.IsNullOrWhiteSpace(Role) &&
        string.IsNullOrWhiteSpace(Identifier) && string.IsNullOrWhiteSpace(Title);

    public string Summary
    {
        get
        {
            if (ElementID is int id) return $"id={id}";
            return $"query={PromptText.Quote(Query ?? "")} role={PromptText.Quote(Role ?? "")} title={PromptText.Quote(Title ?? "")}";
        }
    }
}

/// <summary>平台无关的动作模型；字段集合按动作类型取用，构造统一走 ActionParser。</summary>
public sealed record Action
{
    public required ActionKind Kind { get; init; }
    public double X { get; init; }
    public double Y { get; init; }
    public double FromX { get; init; }
    public double FromY { get; init; }
    public double ToX { get; init; }
    public double ToY { get; init; }
    public double Width { get; init; }
    public double Height { get; init; }
    public double Dx { get; init; }
    public double Dy { get; init; }
    public int Count { get; init; } = 1;
    public string Button { get; init; } = "left";
    public int PressMs { get; init; }
    public int DurationMs { get; init; } = 500;
    public int DelayMs { get; init; }
    public string? Text { get; init; }
    public string? Key { get; init; }
    public string? Color { get; init; }
    public double LineWidth { get; init; } = 4;
    public double Opacity { get; init; } = 1;
    public int Size { get; init; } = 22;
    public string? Background { get; init; }
    public string? Alignment { get; init; } = "left";
    public IReadOnlyList<PointD>? Points { get; init; }
    public int? Number { get; init; }
    public string? Target { get; init; }
    public string? App { get; init; }
    public string? Query { get; init; }
    public string? Out { get; init; }
    public bool ToClipboard { get; init; }
    public string? Title { get; init; }
    public string? Body { get; init; }
    public string? Value { get; init; }
    public string? NoteId { get; init; }
    public AXQuerySpec? AXQuery { get; init; }
    public AXTargetSpec? AXTarget { get; init; }
    public bool AllowFallback { get; init; } = true;
    public string? RawLine { get; init; }

    public string Name => ActionNames.Name(Kind);

    public string Summary => ActionNames.Summary(this);
}

public static class ActionNames
{
    public static string Name(ActionKind kind) => kind switch
    {
        ActionKind.Click => "click",
        ActionKind.DoubleClick => "double_click",
        ActionKind.RightClick => "right_click",
        ActionKind.MiddleClick => "middle_click",
        ActionKind.ClickCount => "click_count",
        ActionKind.Move => "move",
        ActionKind.MoveRelative => "move_relative",
        ActionKind.Drag => "drag",
        ActionKind.DragPath => "drag_path",
        ActionKind.Type => "type",
        ActionKind.Key => "key",
        ActionKind.Hold => "hold",
        ActionKind.Release => "release",
        ActionKind.HoldMouse => "mouse_button_hold",
        ActionKind.ReleaseMouse => "mouse_button_release",
        ActionKind.Scroll => "scroll",
        ActionKind.Wait => "wait",
        ActionKind.Confirm => "confirm",
        ActionKind.Inspect => "inspect",
        ActionKind.ClipboardRead => "clipboard_read",
        ActionKind.ClipboardWrite => "clipboard_write",
        ActionKind.ClipboardClear => "clipboard_release",
        ActionKind.ScreenshotRegion => "screenshot_region",
        ActionKind.Focus => "focus",
        ActionKind.DrawArrow => "draw_arrow",
        ActionKind.DrawText => "draw_text",
        ActionKind.DrawLine => "draw_line",
        ActionKind.DrawRect => "draw_rect",
        ActionKind.DrawEllipse => "draw_ellipse",
        ActionKind.DrawHighlight => "draw_highlight",
        ActionKind.DrawPath => "draw_path",
        ActionKind.DrawBadge => "draw_badge",
        ActionKind.Spotlight => "spotlight",
        ActionKind.DimScreen => "dim_screen",
        ActionKind.UndoAnnotation => "undo_annotation",
        ActionKind.RedoAnnotation => "redo_annotation",
        ActionKind.RemoveAnnotation => "remove_annotation",
        ActionKind.ClearAnnotations => "clear_annotations",
        ActionKind.InvertScreen => "invert_screen",
        ActionKind.NoteList => "note_list",
        ActionKind.NoteRead => "note_read",
        ActionKind.NoteWrite => "note_write",
        ActionKind.NoteAppend => "note_append",
        ActionKind.NoteLink => "note_link",
        ActionKind.AxQuery => "ax_query",
        ActionKind.AxActions => "ax_actions",
        ActionKind.AxPress => "ax_press",
        ActionKind.AxFocus => "ax_focus",
        ActionKind.AxSetValue => "ax_set_value",
        ActionKind.AxSelect => "ax_select",
        ActionKind.AxShowMenu => "ax_show_menu",
        ActionKind.AxConfirm => "ax_confirm",
        ActionKind.AxRaiseWindow => "ax_raise_window",
        ActionKind.Done => "done",
        _ => kind.ToString().ToLowerInvariant()
    };

    public static string Summary(Action a)
    {
        static string F(double v) => Math.Abs(v - Math.Round(v)) < 1e-9
            ? ((long)Math.Round(v)).ToString(CultureInfo.InvariantCulture)
            : v.ToString("0.##", CultureInfo.InvariantCulture);
        static string Q(string? v) => PromptText.Quote(v ?? "");

        switch (a.Kind)
        {
            case ActionKind.Click: return $"click(x: {F(a.X)}, y: {F(a.Y)})";
            case ActionKind.DoubleClick: return $"double_click(x: {F(a.X)}, y: {F(a.Y)})";
            case ActionKind.RightClick: return $"right_click(x: {F(a.X)}, y: {F(a.Y)})";
            case ActionKind.MiddleClick: return $"middle_click(x: {F(a.X)}, y: {F(a.Y)})";
            case ActionKind.ClickCount: return $"click_count(x: {F(a.X)}, y: {F(a.Y)}, count: {a.Count}, button: {a.Button}, pressMs: {a.PressMs})";
            case ActionKind.Move: return $"move(x: {F(a.X)}, y: {F(a.Y)})";
            case ActionKind.MoveRelative: return $"move_relative(dx: {F(a.Dx)}, dy: {F(a.Dy)})";
            case ActionKind.Drag: return $"drag(from: ({F(a.FromX)}, {F(a.FromY)}), to: ({F(a.ToX)}, {F(a.ToY)}))";
            case ActionKind.DragPath: return $"drag_path({PathText(a.Points)}, durationMs: {a.DurationMs})";
            case ActionKind.Type: return $"type({Q(a.Text)})";
            case ActionKind.Key: return $"key({Q(a.Key)})";
            case ActionKind.Hold: return $"hold({Q(a.Key)})";
            case ActionKind.Release: return $"release({Q(a.Key ?? "all")})";
            case ActionKind.HoldMouse: return $"mouse_button_hold({Q(a.Button)})";
            case ActionKind.ReleaseMouse: return $"mouse_button_release({Q(a.Button ?? "all")})";
            case ActionKind.Scroll: return $"scroll(dx: {F(a.Dx)}, dy: {F(a.Dy)})";
            case ActionKind.Wait: return $"wait(ms: {a.DelayMs})";
            case ActionKind.Confirm: return $"confirm(x: {F(a.X)}, y: {F(a.Y)}, delayMs: {a.DelayMs})";
            case ActionKind.Inspect: return $"inspect(query: {Q(a.Query)})";
            case ActionKind.ClipboardRead: return "clipboard_read()";
            case ActionKind.ClipboardWrite: return $"clipboard_write({Q(PromptText.Prefix(a.Text, 80))})";
            case ActionKind.ClipboardClear: return "clipboard_release()";
            case ActionKind.ScreenshotRegion: return $"screenshot_region(x: {F(a.X)}, y: {F(a.Y)}, w: {F(a.Width)}, h: {F(a.Height)}, clipboard: {(a.ToClipboard ? "true" : "false")}, out: {Q(a.Out)})";
            case ActionKind.Focus: return $"focus({Q(a.Target)}, app: {Q(a.App)})";
            case ActionKind.DrawArrow: return $"draw_arrow(from: ({F(a.FromX)}, {F(a.FromY)}), to: ({F(a.ToX)}, {F(a.ToY)}), color: {Q(a.Color ?? "blue")}, width: {F(a.LineWidth)}, opacity: {F(a.Opacity)})";
            case ActionKind.DrawText: return $"draw_text(text: {Q(a.Text)}, x: {F(a.X)}, y: {F(a.Y)}, color: {Q(a.Color ?? "blue")}, size: {a.Size}, background: {Q(a.Background)}, align: {a.Alignment}, opacity: {F(a.Opacity)})";
            case ActionKind.DrawLine: return $"draw_line(from: ({F(a.FromX)}, {F(a.FromY)}), to: ({F(a.ToX)}, {F(a.ToY)}), color: {Q(a.Color ?? "blue")}, width: {F(a.LineWidth)}, opacity: {F(a.Opacity)})";
            case ActionKind.DrawRect: return $"draw_rect(x: {F(a.X)}, y: {F(a.Y)}, w: {F(a.Width)}, h: {F(a.Height)}, color: {Q(a.Color ?? "blue")}, width: {F(a.LineWidth)}, opacity: {F(a.Opacity)})";
            case ActionKind.DrawEllipse: return $"draw_ellipse(x: {F(a.X)}, y: {F(a.Y)}, w: {F(a.Width)}, h: {F(a.Height)}, color: {Q(a.Color ?? "blue")}, width: {F(a.LineWidth)}, opacity: {F(a.Opacity)})";
            case ActionKind.DrawHighlight: return $"draw_highlight(x: {F(a.X)}, y: {F(a.Y)}, w: {F(a.Width)}, h: {F(a.Height)}, color: {Q(a.Color ?? "yellow")}, opacity: {F(a.Opacity)})";
            case ActionKind.DrawPath: return $"draw_path({PathText(a.Points)}, color: {Q(a.Color ?? "blue")}, width: {F(a.LineWidth)}, opacity: {F(a.Opacity)})";
            case ActionKind.DrawBadge: return $"draw_badge(x: {F(a.X)}, y: {F(a.Y)}, number: {(a.Number?.ToString(CultureInfo.InvariantCulture) ?? "auto")}, color: {Q(a.Color ?? "red")}, size: {a.Size}, opacity: {F(a.Opacity)})";
            case ActionKind.Spotlight: return $"spotlight(x: {F(a.X)}, y: {F(a.Y)}, w: {F(a.Width)}, h: {F(a.Height)}, opacity: {F(a.Opacity)})";
            case ActionKind.DimScreen: return $"dim_screen(x: {F(a.X)}, y: {F(a.Y)}, w: {F(a.Width)}, h: {F(a.Height)}, opacity: {F(a.Opacity)})";
            case ActionKind.UndoAnnotation: return "undo_annotation()";
            case ActionKind.RedoAnnotation: return "redo_annotation()";
            case ActionKind.RemoveAnnotation: return $"remove_annotation({Q(a.Target)})";
            case ActionKind.ClearAnnotations: return "clear_annotations()";
            case ActionKind.InvertScreen: return $"invert_screen(x: {F(a.X)}, y: {F(a.Y)}, w: {F(a.Width)}, h: {F(a.Height)})";
            case ActionKind.NoteList: return $"note_list(query: {Q(a.Query)})";
            case ActionKind.NoteRead: return $"note_read({Q(a.Target)})";
            case ActionKind.NoteWrite: return $"note_write(id: {Q(a.NoteId)}, title: {Q(a.Title)}, body: {Q(PromptText.Prefix(a.Body, 80))})";
            case ActionKind.NoteAppend: return $"note_append(target: {Q(a.Target)}, text: {Q(PromptText.Prefix(a.Text, 80))})";
            case ActionKind.NoteLink: return $"note_link({Q(a.Target)})";
            case ActionKind.AxQuery: return $"ax_query({a.AXQuery?.Summary})";
            case ActionKind.AxActions: return $"ax_actions(target: {Q(a.AXTarget?.Summary ?? "focused")})";
            case ActionKind.AxPress: return $"ax_press(target: {Q(a.AXTarget?.Summary)}, allowFallback: {(a.AllowFallback ? "true" : "false")})";
            case ActionKind.AxFocus: return $"ax_focus(target: {Q(a.AXTarget?.Summary ?? "focused")})";
            case ActionKind.AxSetValue: return $"ax_set_value(target: {Q(a.AXTarget?.Summary ?? "focused")}, value_len: {(a.Value?.Length ?? 0)})";
            case ActionKind.AxSelect: return $"ax_select(target: {Q(a.AXTarget?.Summary)})";
            case ActionKind.AxShowMenu: return $"ax_show_menu(target: {Q(a.AXTarget?.Summary)})";
            case ActionKind.AxConfirm: return $"ax_confirm(target: {Q(a.AXTarget?.Summary)}, allowFallback: {(a.AllowFallback ? "true" : "false")})";
            case ActionKind.AxRaiseWindow: return $"ax_raise_window(title: {Q(a.Title)})";
            case ActionKind.Done: return $"done(message: {Q(a.Text)})";
            default: return Name(a.Kind);
        }
    }

    private static string PathText(IReadOnlyList<PointD>? points)
        => points is null ? "" : string.Join(" -> ", points.Select(p => $"({p.X.ToString("0.##", CultureInfo.InvariantCulture)}, {p.Y.ToString("0.##", CultureInfo.InvariantCulture)})"));
}

public static class PromptText
{
    public static string Prefix(string? value, int max)
    {
        if (string.IsNullOrEmpty(value)) return "";
        return value.Length <= max ? value : value[..max];
    }

    public static string Quote(string? value)
    {
        var escaped = (value ?? "").Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\n", "\\n");
        return $"\"{escaped}\"";
    }
}

public sealed class CoordinateMapper
{
    public double ImageWidth { get; }
    public double ImageHeight { get; }
    public RectD ScreenBounds { get; }

    public CoordinateMapper(double imageWidth, double imageHeight, RectD screenBounds)
    {
        ImageWidth = Math.Max(1, imageWidth);
        ImageHeight = Math.Max(1, imageHeight);
        ScreenBounds = screenBounds;
    }

    public PointD Map(double x, double y)
    {
        var sx = ScreenBounds.Width / ImageWidth;
        var sy = ScreenBounds.Height / ImageHeight;
        return new PointD(ScreenBounds.X + x * sx, ScreenBounds.Y + y * sy);
    }

    public Action MapAction(Action a)
    {
        PointD MapPoint(double x, double y) => Map(x, y);
        PointD MapSize(double x, double y, double w, double h)
        {
            var o = Map(x, y);
            var e = Map(x + w, y + h);
            return new PointD(e.X - o.X, e.Y - o.Y);
        }

        switch (a.Kind)
        {
            case ActionKind.Click:
            case ActionKind.DoubleClick:
            case ActionKind.RightClick:
            case ActionKind.MiddleClick:
            case ActionKind.ClickCount:
            case ActionKind.Move:
            case ActionKind.Confirm:
            case ActionKind.DrawText:
            case ActionKind.DrawBadge:
            {
                var p = MapPoint(a.X, a.Y);
                return a with { X = p.X, Y = p.Y };
            }
            case ActionKind.Drag:
            case ActionKind.DrawArrow:
            case ActionKind.DrawLine:
            {
                var p1 = MapPoint(a.FromX, a.FromY);
                var p2 = MapPoint(a.ToX, a.ToY);
                return a with { FromX = p1.X, FromY = p1.Y, ToX = p2.X, ToY = p2.Y };
            }
            case ActionKind.DragPath:
            case ActionKind.DrawPath:
            {
                var pts = a.Points?.Select(p => MapPoint(p.X, p.Y)).ToArray();
                return a with { Points = pts };
            }
            case ActionKind.ScreenshotRegion:
            case ActionKind.DrawRect:
            case ActionKind.DrawEllipse:
            case ActionKind.DrawHighlight:
            case ActionKind.Spotlight:
            {
                var o = MapPoint(a.X, a.Y);
                var s = MapSize(a.X, a.Y, a.Width, a.Height);
                return a with { X = o.X, Y = o.Y, Width = s.X, Height = s.Y };
            }
            case ActionKind.DimScreen:
            case ActionKind.InvertScreen:
            {
                if (a.Width > 0 && a.Height > 0)
                {
                    var o = MapPoint(a.X, a.Y);
                    var s = MapSize(a.X, a.Y, a.Width, a.Height);
                    return a with { X = o.X, Y = o.Y, Width = s.X, Height = s.Y };
                }
                return a;
            }
            default:
                return a;
        }
    }
}
