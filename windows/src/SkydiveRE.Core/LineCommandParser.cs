using System.Globalization;
using System.Text.Json;

namespace SkydiveRE.Core;

public enum LineCommandErrorKind
{
    UnknownCommand,
    MissingArguments,
    InvalidArguments
}

public sealed class LineCommandException : Exception
{
    public LineCommandErrorKind Kind { get; }
    public string Command { get; }

    public LineCommandException(LineCommandErrorKind kind, string command, string detail)
        : base(Describe(kind, command, detail))
    {
        Kind = kind;
        Command = command;
    }

    private static string Describe(LineCommandErrorKind kind, string command, string detail) => kind switch
    {
        LineCommandErrorKind.UnknownCommand => $"未知行命令: {command}（可用格式见系统提示；复杂动作可用 JSON 兼容格式）",
        LineCommandErrorKind.MissingArguments => $"行命令 {command} 缺少参数：{detail}",
        LineCommandErrorKind.InvalidArguments => $"行命令 {command} 参数无效：{detail}",
        _ => detail
    };
}

/// <summary>把极简行命令映射为 Action；所有构造仍走 ActionParser 的字段校验。</summary>
public static class LineCommandParser
{
    private sealed class Arguments
    {
        public List<string> Positional { get; } = new();
        public Dictionary<string, string> Named { get; } = new();
    }

    public static IReadOnlyList<Action> Parse(string line)
    {
        var trimmed = line.Trim();
        if (trimmed.Length == 0) return Array.Empty<Action>();
        if (trimmed.StartsWith("```", StringComparison.Ordinal)) return Array.Empty<Action>();
        if (trimmed.StartsWith("#", StringComparison.Ordinal) || trimmed.StartsWith("//", StringComparison.Ordinal)) return Array.Empty<Action>();
        if (trimmed.StartsWith("{", StringComparison.Ordinal) || trimmed.StartsWith("[", StringComparison.Ordinal))
        {
            try
            {
                return ActionParser.Parse(trimmed);
            }
            catch (ActionParseException ex)
            {
                throw new LineCommandException(LineCommandErrorKind.InvalidArguments, "json", ex.Message);
            }
        }

        var (rawCommand, rawRest) = SplitFirst(trimmed);
        var command = Normalize(rawCommand);
        var rest = rawRest.Trim();
        var args = ParseArguments(rest);

        switch (command)
        {
            case "click":
            case "click_count":
            {
                var (x, y) = RequirePoint(args, command);
                var dict = NewDict("click");
                dict["x"] = x;
                dict["y"] = y;
                if (args.Named.TryGetValue("count", out var count)) dict["count"] = RequireNumber(count, command, "count");
                if (args.Named.TryGetValue("button", out var button)) dict["button"] = button;
                if (args.Named.TryGetValue("press_ms", out var press)) dict["press_ms"] = RequireNumber(press, command, "press_ms");
                if (command == "click_count" && !args.Named.ContainsKey("count"))
                {
                    var extra = NumericPositionals(args, command);
                    if (extra.Count >= 3) dict["count"] = extra[2];
                }
                return new[] { Build(dict, command) };
            }
            case "double_click":
            case "doubleclick":
            {
                var (x, y) = RequirePoint(args, command);
                return new[] { Build(NewDict("double_click", ("x", x), ("y", y)), command) };
            }
            case "right_click":
            case "rightclick":
            {
                var (x, y) = RequirePoint(args, command);
                return new[] { Build(NewDict("right_click", ("x", x), ("y", y)), command) };
            }
            case "middle_click":
            case "middleclick":
            {
                var (x, y) = RequirePoint(args, command);
                return new[] { Build(NewDict("middle_click", ("x", x), ("y", y)), command) };
            }
            case "confirm":
            {
                var (x, y) = RequirePoint(args, command);
                var dict = NewDict("confirm", ("x", x), ("y", y));
                if (args.Named.TryGetValue("ms", out var ms)) dict["ms"] = RequireNumber(ms, command, "ms");
                return new[] { Build(dict, command) };
            }
            case "move":
            {
                if (args.Named.ContainsKey("dx") || args.Named.ContainsKey("dy"))
                {
                    var dx = RequireNumber(args.Named.GetValueOrDefault("dx", "0"), command, "dx");
                    var dy = RequireNumber(args.Named.GetValueOrDefault("dy", "0"), command, "dy");
                    return new[] { Build(NewDict("move", ("dx", dx), ("dy", dy)), command) };
                }
                var (x, y) = RequirePoint(args, command);
                return new[] { Build(NewDict("move", ("x", x), ("y", y)), command) };
            }
            case "move_relative":
            {
                if (args.Positional.Count < 2)
                    throw Missing(command, "需要 dx,dy");
                var dx = RequireNumber(args.Positional[0], command, "dx");
                var dy = RequireNumber(args.Positional[1], command, "dy");
                return new[] { Build(NewDict("move", ("dx", dx), ("dy", dy)), command) };
            }
            case "drag":
            {
                var values = args.Positional
                    .Where(p => p.ToLowerInvariant() is not ("to" or "->" or ">"))
                    .Select(p => ParseNumber(p))
                    .Where(v => v.HasValue)
                    .Select(v => v!.Value)
                    .ToList();
                if (values.Count < 4) throw Missing(command, "需要 x1,y1,x2,y2");
                var dict = NewDict("drag", ("from_x", values[0]), ("from_y", values[1]), ("to_x", values[2]), ("to_y", values[3]));
                if (args.Named.TryGetValue("duration_ms", out var duration)) dict["duration_ms"] = RequireNumber(duration, command, "duration_ms");
                return new[] { Build(dict, command) };
            }
            case "drag_path":
            {
                var points = ParsePointList(args, command);
                if (points.Count < 2) throw Missing(command, "需要至少两个点 x1,y1 x2,y2");
                var dict = NewDict("drag_path", ("points", points.Select(p => new Dictionary<string, object?> { ["x"] = p.X, ["y"] = p.Y }).ToList()));
                if (args.Named.TryGetValue("duration_ms", out var duration)) dict["duration_ms"] = RequireNumber(duration, command, "duration_ms");
                return new[] { Build(dict, command) };
            }
            case "type":
            case "fill":
            {
                var text = RawText(rest, command);
                return new[] { Build(NewDict("type", ("text", text)), command) };
            }
            case "key":
            {
                if (args.Positional.Count == 0) throw Missing(command, "需要按键名");
                return new[] { Build(NewDict("key", ("key", string.Join(" ", args.Positional))), command) };
            }
            case "press":
            {
                var key = string.IsNullOrEmpty(rest) ? args.Named.GetValueOrDefault("key", "") : rest;
                if (key.Length == 0) throw Missing(command, "需要按键名");
                return new[] { Build(NewDict("key", ("key", key)), command) };
            }
            case "hotkey":
            {
                var key = string.IsNullOrEmpty(rest) ? args.Named.GetValueOrDefault("key", "") : rest;
                if (key.Length == 0) throw Missing(command, "需要组合键，如 ctrl+a");
                return new[] { Build(NewDict("key", ("key", key)), command) };
            }
            case "hold":
            {
                var key = args.Positional.FirstOrDefault() ?? args.Named.GetValueOrDefault("key");
                if (string.IsNullOrEmpty(key)) throw Missing(command, "需要按键名");
                return new[] { Build(NewDict("hold", ("key", key)), command) };
            }
            case "release":
            {
                var key = args.Positional.FirstOrDefault() ?? args.Named.GetValueOrDefault("key") ?? string.Join(" ", args.Positional);
                var dict = NewDict("release");
                if (!string.IsNullOrEmpty(key)) dict["key"] = key;
                return new[] { Build(dict, command) };
            }
            case "mouse_button_hold":
            case "mouse_hold":
            {
                var button = args.Positional.FirstOrDefault() ?? args.Named.GetValueOrDefault("button") ?? "left";
                return new[] { Build(NewDict("mouse_button_hold", ("button", button)), command) };
            }
            case "mouse_button_release":
            case "mouse_release":
            {
                var dict = NewDict("mouse_button_release");
                var button = args.Positional.FirstOrDefault() ?? args.Named.GetValueOrDefault("button");
                if (!string.IsNullOrEmpty(button)) dict["button"] = button;
                return new[] { Build(dict, command) };
            }
            case "scroll":
            {
                var (dx, dy) = ScrollDelta(args, command);
                return new[] { Build(NewDict("scroll", ("dx", dx), ("dy", dy)), command) };
            }
            case "wait":
            case "sleep":
            case "delay":
            {
                var token = args.Positional.FirstOrDefault() ?? args.Named.GetValueOrDefault("ms")
                    ?? (args.Named.TryGetValue("seconds", out var sec) ? (sec.EndsWith("s", StringComparison.OrdinalIgnoreCase) ? sec : sec + "s") : "");
                if (string.IsNullOrEmpty(token)) throw Missing(command, "需要等待时长，如 500ms 或 0.5s");
                var ms = ParseDurationMs(token, command);
                return new[] { Build(NewDict("wait", ("ms", ms)), command) };
            }
            case "inspect":
            {
                var dict = NewDict("inspect");
                var query = args.Positional.Count == 0 ? rest : string.Join(" ", args.Positional);
                var cleaned = StripQuotes(query).Trim();
                if (cleaned.Length > 0) dict["query"] = cleaned;
                return new[] { Build(dict, command) };
            }
            case "inspect_displays":
            case "list_displays":
                return new[] { new Action { Kind = ActionKind.Inspect, Query = "displays" } };
            case "clipboard_read":
                return new[] { new Action { Kind = ActionKind.ClipboardRead } };
            case "clipboard_write":
            {
                var text = RawText(rest, command);
                return new[] { Build(NewDict("clipboard_write", ("text", text)), command) };
            }
            case "clipboard_release":
            case "clipboard_clear":
                return new[] { new Action { Kind = ActionKind.ClipboardClear } };
            case "screenshot_region":
                return MapScreenshotAndFocus(command, args, rest);
            case "focus":
                return MapScreenshotAndFocus(command, args, rest);
            case "draw_arrow":
            case "draw_line":
            {
                var points = ParsePointList(args, command);
                if (points.Count < 2) throw Missing(command, "需要 x1,y1,x2,y2");
                var dict = NewDict(command,
                    ("from_x", points[0].X), ("from_y", points[0].Y),
                    ("to_x", points[1].X), ("to_y", points[1].Y));
                CopyStyle(args, dict);
                return new[] { Build(dict, command) };
            }
            case "draw_rect":
            case "draw_ellipse":
            case "draw_highlight":
            {
                var rect = RectArguments(args, command);
                var dict = NewDict(command, ("x", rect.X), ("y", rect.Y), ("width", rect.Width), ("height", rect.Height));
                CopyStyle(args, dict);
                if (command == "draw_highlight" && !args.Named.ContainsKey("opacity") && !dict.ContainsKey("opacity"))
                    dict["opacity"] = 0.35;
                return new[] { Build(dict, command) };
            }
            case "draw_text":
            {
                var (nums, text) = SplitLeadingNumbers(rest, 2, command);
                if (text.Length == 0) throw Missing(command, "需要 x,y,文本");
                var dict = NewDict("draw_text", ("x", nums[0]), ("y", nums[1]), ("text", text));
                CopyStyle(args, dict);
                if (args.Named.TryGetValue("size", out var size)) dict["size"] = RequireNumber(size, command, "size");
                if (args.Named.TryGetValue("alignment", out var alignment) || args.Named.TryGetValue("align", out alignment)) dict["alignment"] = alignment!;
                if (args.Named.TryGetValue("background", out var background) || args.Named.TryGetValue("bg", out background)) dict["background"] = background!;
                return new[] { Build(dict, command) };
            }
            case "draw_path":
            {
                var points = ParsePointList(args, command);
                if (points.Count < 2) throw Missing(command, "需要至少两个点");
                var dict = NewDict("draw_path", ("points", points.Select(p => new Dictionary<string, object?> { ["x"] = p.X, ["y"] = p.Y }).ToList()));
                CopyStyle(args, dict);
                return new[] { Build(dict, command) };
            }
            case "draw_badge":
            {
                var (x, y) = RequirePoint(args, command);
                var dict = NewDict("draw_badge", ("x", x), ("y", y));
                CopyStyle(args, dict);
                if (args.Named.TryGetValue("number", out var number)) dict["number"] = RequireNumber(number, command, "number");
                if (args.Named.TryGetValue("size", out var size)) dict["size"] = RequireNumber(size, command, "size");
                return new[] { Build(dict, command) };
            }
            case "spotlight":
            {
                var dict = NewDict("spotlight");
                if (args.Named.ContainsKey("x") || args.Positional.Count >= 4)
                {
                    var rect = RectArguments(args, command);
                    dict["x"] = rect.X; dict["y"] = rect.Y; dict["width"] = rect.Width; dict["height"] = rect.Height;
                }
                else
                {
                    var (x, y) = RequirePoint(args, command);
                    var radiusToken = args.Named.GetValueOrDefault("radius") ?? args.Named.GetValueOrDefault("r");
                    if (radiusToken is not null && ParseNumber(radiusToken).HasValue)
                    {
                        dict["x"] = x; dict["y"] = y; dict["radius"] = RequireNumber(radiusToken, command, "radius");
                    }
                    else
                    {
                        throw Missing(command, "需要 x,y,w,h 或 x,y radius=..");
                    }
                }
                CopyStyle(args, dict);
                return new[] { Build(dict, command) };
            }
            case "dim_screen":
            case "dim":
            {
                var dict = NewDict("dim_screen");
                if (args.Named.ContainsKey("x") || args.Positional.Count >= 4)
                {
                    var rect = RectArguments(args, command);
                    dict["x"] = rect.X; dict["y"] = rect.Y; dict["width"] = rect.Width; dict["height"] = rect.Height;
                }
                CopyStyle(args, dict);
                return new[] { Build(dict, command) };
            }
            case "undo_annotation":
                return new[] { new Action { Kind = ActionKind.UndoAnnotation } };
            case "redo_annotation":
                return new[] { new Action { Kind = ActionKind.RedoAnnotation } };
            case "remove_annotation":
            {
                var id = args.Named.GetValueOrDefault("id") ?? string.Join(" ", args.Positional);
                if (string.IsNullOrEmpty(id)) throw Missing(command, "需要 id");
                return new[] { Build(NewDict("remove_annotation", ("id", id)), command) };
            }
            case "clear_annotations":
                return new[] { new Action { Kind = ActionKind.ClearAnnotations } };
            case "invert_screen":
            {
                var dict = NewDict("invert_screen");
                if (args.Named.ContainsKey("x") || args.Positional.Count >= 4)
                {
                    var rect = RectArguments(args, command);
                    dict["x"] = rect.X; dict["y"] = rect.Y; dict["width"] = rect.Width; dict["height"] = rect.Height;
                }
                return new[] { Build(dict, command) };
            }
            case "note_list":
            {
                var dict = NewDict("note_list");
                var query = args.Positional.Count == 0 ? "" : string.Join(" ", args.Positional);
                if (query.Length > 0) dict["query"] = query;
                return new[] { Build(dict, command) };
            }
            case "note_read":
            {
                var target = args.Named.GetValueOrDefault("id") ?? string.Join(" ", args.Positional);
                if (string.IsNullOrEmpty(target)) throw Missing(command, "需要 id 或标题");
                return new[] { Build(NewDict("note_read", ("target", target)), command) };
            }
            case "note_link":
            {
                var target = args.Named.GetValueOrDefault("id") ?? string.Join(" ", args.Positional);
                if (string.IsNullOrEmpty(target)) throw Missing(command, "需要 id 或标题");
                return new[] { Build(NewDict("note_link", ("target", target)), command) };
            }
            case "note_write":
            case "note_append":
                return ParseNoteWrite(command, rest, args);
            case "ax_query":
            {
                var dict = NewDict("ax_query");
                foreach (var key in new[] { "query", "role", "title", "label", "value", "identifier" })
                    if (args.Named.TryGetValue(key, out var v)) dict[key] = v;
                if (args.Named.TryGetValue("exact", out var exact))
                    dict["exact"] = exact.Equals("true", StringComparison.OrdinalIgnoreCase) || exact == "1";
                if (args.Named.TryGetValue("limit", out var limit)) dict["limit"] = RequireNumber(limit, command, "limit");
                if (args.Positional.Count > 0 && !args.Named.ContainsKey("query")) dict["query"] = args.Positional[0];
                return new[] { Build(dict, command) };
            }
            case "ax_actions":
            case "ax_press":
            case "ax_focus":
            case "ax_set_value":
            case "ax_select":
            case "ax_show_menu":
            case "ax_confirm":
            case "ax_raise_window":
            {
                var dict = NewDict(command);
                foreach (var key in new[] { "query", "role", "title", "label", "value", "identifier", "id" })
                    if (args.Named.TryGetValue(key, out var v)) dict[key] = v;
                if (args.Named.TryGetValue("id", out var idStr) && int.TryParse(idStr, NumberStyles.Integer, CultureInfo.InvariantCulture, out var idNum))
                    dict["id"] = idNum;
                if (command == "ax_raise_window" && args.Positional.Count > 0 && !args.Named.ContainsKey("title"))
                    dict["title"] = args.Positional[0];
                if (command == "ax_set_value" && !args.Named.ContainsKey("value") && args.Positional.Count >= 2)
                    dict["value"] = string.Join(" ", args.Positional.Skip(1));
                if (!args.Named.ContainsKey("id") && !args.Named.ContainsKey("query") && !args.Named.ContainsKey("title") && args.Positional.Count > 0 &&
                    !int.TryParse(args.Positional[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out _))
                {
                    if (command is "ax_focus" or "ax_confirm") dict["query"] = args.Positional[0];
                }
                return new[] { Build(dict, command) };
            }
            case "done":
            case "stop":
            case "finish":
            {
                var message = StripQuotes(rest).Trim();
                var dict = NewDict("done");
                if (message.Length > 0) dict["message"] = message;
                return new[] { Build(dict, command) };
            }
            default:
                throw new LineCommandException(LineCommandErrorKind.UnknownCommand, rawCommand, trimmed);
        }
    }

    private static Dictionary<string, object?> NewDict(string action, params (string Key, object? Value)[] values)
    {
        var dict = new Dictionary<string, object?> { ["action"] = action };
        foreach (var (k, v) in values) dict[k] = v;
        return dict;
    }

    private static string Normalize(string raw) => raw.Trim().ToLowerInvariant().Replace('-', '_');

    private static (string Command, string Rest) SplitFirst(string text)
    {
        var idx = -1;
        for (var i = 0; i < text.Length; i++)
        {
            if (char.IsWhiteSpace(text[i])) { idx = i; break; }
        }
        return idx < 0 ? (text, "") : (text[..idx], text[(idx + 1)..]);
    }

    private static Arguments ParseArguments(string rest)
    {
        var tokens = new List<string>();
        var current = new System.Text.StringBuilder();
        char? quote = null;
        foreach (var ch in rest)
        {
            if (quote is char q)
            {
                current.Append(ch);
                if (ch == q) quote = null;
                continue;
            }
            if (ch == '"' || ch == '\'')
            {
                quote = ch;
                current.Append(ch);
                continue;
            }
            if (ch == ',' || char.IsWhiteSpace(ch))
            {
                if (current.Length > 0) { tokens.Add(current.ToString()); current.Clear(); }
            }
            else current.Append(ch);
        }
        if (current.Length > 0) tokens.Add(current.ToString());
        var args = new Arguments();
        foreach (var token in tokens)
        {
            var eq = token.IndexOf('=');
            if (eq >= 0)
            {
                var key = token[..eq].ToLowerInvariant();
                var value = StripQuotes(token[(eq + 1)..]);
                if (key.Length > 0) args.Named[key] = value;
            }
            else args.Positional.Add(StripQuotes(token));
        }
        return args;
    }

    private static string StripQuotes(string text)
    {
        if (text.Length < 2) return text;
        if ((text.StartsWith('"') && text.EndsWith('"')) || (text.StartsWith('\'') && text.EndsWith('\'')))
            return text[1..^1];
        return text;
    }

    private static double? ParseNumber(string token)
    {
        var lower = token.ToLowerInvariant().Replace("px", "");
        return double.TryParse(lower, NumberStyles.Float, CultureInfo.InvariantCulture, out var value) && double.IsFinite(value)
            ? value : null;
    }

    private static double RequireNumber(string token, string command, string field)
    {
        var value = ParseNumber(token);
        if (value is null) throw Invalid(command, $"{field} 不是有效数字: {token}");
        return value.Value;
    }

    private static List<double> NumericPositionals(Arguments args, string command)
    {
        var result = new List<double>();
        foreach (var token in args.Positional)
        {
            var v = ParseNumber(token);
            if (v is null) throw Invalid(command, $"无效数字: {token}");
            result.Add(v.Value);
        }
        return result;
    }

    private static (double X, double Y) RequirePoint(Arguments args, string command)
    {
        if (args.Named.TryGetValue("x", out var xs) && args.Named.TryGetValue("y", out var ys))
            return (RequireNumber(xs, command, "x"), RequireNumber(ys, command, "y"));
        var nums = NumericPositionals(args, command);
        if (nums.Count < 2) throw Missing(command, "需要坐标 x,y");
        return (nums[0], nums[1]);
    }

    private static List<PointD> ParsePointList(Arguments args, string command)
    {
        var numbers = NumericPositionals(args, command);
        if (numbers.Count % 2 != 0) throw Invalid(command, "坐标点需要成对出现 x,y");
        var points = new List<PointD>();
        for (var i = 0; i + 1 < numbers.Count; i += 2)
            points.Add(new PointD(numbers[i], numbers[i + 1]));
        return points;
    }

    private static RectD RectArguments(Arguments args, string command)
    {
        if (args.Named.TryGetValue("x", out var xs) && args.Named.TryGetValue("y", out var ys) &&
            (args.Named.TryGetValue("w", out var ws) || args.Named.TryGetValue("width", out ws)) &&
            (args.Named.TryGetValue("h", out var hs) || args.Named.TryGetValue("height", out hs)))
        {
            return new RectD(
                RequireNumber(xs, command, "x"), RequireNumber(ys, command, "y"),
                RequireNumber(ws!, command, "width"), RequireNumber(hs!, command, "height"));
        }
        var nums = NumericPositionals(args, command);
        if (nums.Count < 4) throw Missing(command, "需要 x,y,w,h");
        return new RectD(nums[0], nums[1], nums[2], nums[3]);
    }

    private static (double Dx, double Dy) ScrollDelta(Arguments args, string command)
    {
        if (args.Named.TryGetValue("dy", out var dyToken))
            return (RequireNumber(args.Named.GetValueOrDefault("dx", "0"), command, "dx"), RequireNumber(dyToken, command, "dy"));
        var nums = NumericPositionals(args, command);
        if (nums.Count == 0) throw Missing(command, "需要 dx,dy 或 dy");
        return nums.Count == 1 ? (0, nums[0]) : (nums[0], nums[1]);
    }

    private static double ParseDurationMs(string token, string command)
    {
        var lower = token.ToLowerInvariant();
        if (lower.EndsWith("ms", StringComparison.Ordinal))
            return RequireNumber(lower[..^2], command, "ms");
        if (lower.EndsWith("s", StringComparison.Ordinal))
            return RequireNumber(lower[..^1], command, "seconds") * 1000.0;
        return RequireNumber(lower, command, "ms");
    }

    private static string RawText(string rest, string command)
    {
        var trimmed = rest.Trim();
        if (trimmed.Length == 0) throw Missing(command, "需要文本");
        if (trimmed.Length >= 2 && trimmed.StartsWith('"') && trimmed.EndsWith('"'))
        {
            try
            {
                var decoded = JsonSerializer.Deserialize<string>(trimmed);
                if (decoded is not null) return decoded;
            }
            catch (JsonException) { }
        }
        return trimmed;
    }

    private static (List<double> Nums, string Tail) SplitLeadingNumbers(string rest, int count, string command)
    {
        var idx = 0;
        var nums = new List<double>();
        for (var i = 0; i < count; i++)
        {
            while (idx < rest.Length && (rest[idx] == ',' || char.IsWhiteSpace(rest[idx]))) idx++;
            var start = idx;
            while (idx < rest.Length && rest[idx] != ',' && !char.IsWhiteSpace(rest[idx])) idx++;
            var token = rest[start..idx];
            if (token.Length == 0) throw Missing(command, $"缺少前 {count} 个数字参数");
            nums.Add(RequireNumber(token, command, "坐标/尺寸"));
        }
        while (idx < rest.Length && (rest[idx] == ',' || char.IsWhiteSpace(rest[idx]))) idx++;
        var tail = rest[idx..].Trim();
        var styleKeys = new HashSet<string> { "color", "size", "background", "bg", "alignment", "align", "opacity", "line_width" };
        while (true)
        {
            var lastSpace = tail.LastIndexOf(' ');
            if (lastSpace <= 0) break;
            var lastToken = tail[(lastSpace + 1)..];
            var eq = lastToken.IndexOf('=');
            if (eq <= 0) break;
            if (!styleKeys.Contains(lastToken[..eq].ToLowerInvariant())) break;
            tail = tail[..lastSpace].Trim();
        }
        if (tail.Length >= 2 && tail.StartsWith('"') && tail.EndsWith('"'))
        {
            try
            {
                var decoded = JsonSerializer.Deserialize<string>(tail);
                tail = decoded ?? StripQuotes(tail);
            }
            catch (JsonException)
            {
                tail = StripQuotes(tail);
            }
        }
        return (nums, tail);
    }

    private static void CopyStyle(Arguments args, Dictionary<string, object?> dict)
    {
        foreach (var key in new[] { "color", "opacity", "line_width", "alignment", "align", "background", "bg" })
            if (args.Named.TryGetValue(key, out var value)) dict[key] = value;
    }

    private static IReadOnlyList<Action> ParseNoteWrite(string command, string rest, Arguments args)
    {
        var dict = NewDict(command);
        if (args.Named.TryGetValue("id", out var id)) dict["id"] = id;
        if (args.Named.TryGetValue("title", out var title)) dict["title"] = title;
        if (args.Named.TryGetValue("body", out var body) || args.Named.TryGetValue("text", out body))
        {
            dict["body"] = body!;
            dict["text"] = body!;
        }
        if (!dict.ContainsKey("body"))
            throw Missing(command, "需要 body=... 或改用 JSON 兼容格式（正文含空格/换行时推荐 JSON）");
        _ = rest;
        return new[] { Build(dict, command) };
    }

    private static Action Build(Dictionary<string, object?> dict, string command)
    {
        try
        {
            return ActionParser.ParseSingleAction(dict);
        }
        catch (ActionParseException ex)
        {
            throw new LineCommandException(LineCommandErrorKind.InvalidArguments, command, ex.Message);
        }
    }

    private static IReadOnlyList<Action> MapScreenshotAndFocus(string command, Arguments args, string rest)
    {
        if (command == "screenshot_region")
        {
            var nums = new List<double>();
            foreach (var token in args.Positional)
            {
                if (double.TryParse(token, NumberStyles.Float, CultureInfo.InvariantCulture, out var d)) nums.Add(d);
                else if (token.ToLowerInvariant() is "clipboard" or "clip" or "copy") continue;
                else throw Invalid(command, $"无效数字: {token}");
            }
            double x = 0, y = 0, w = 0, h = 0;
            if (args.Named.TryGetValue("x", out var sx) && args.Named.TryGetValue("y", out var sy) &&
                (args.Named.TryGetValue("w", out var sw) || args.Named.TryGetValue("width", out sw)) &&
                (args.Named.TryGetValue("h", out var sh) || args.Named.TryGetValue("height", out sh)))
            {
                x = RequireNumber(sx, command, "x"); y = RequireNumber(sy, command, "y");
                w = RequireNumber(sw!, command, "width"); h = RequireNumber(sh!, command, "height");
            }
            else if (nums.Count >= 4)
            {
                x = nums[0]; y = nums[1]; w = nums[2]; h = nums[3];
            }
            else throw Missing(command, "需要 x,y,w,h");
            var dict = NewDict("screenshot_region", ("x", x), ("y", y), ("width", w), ("height", h));
            if (args.Positional.Any(p => p.ToLowerInvariant() is "clipboard" or "clip" or "copy") ||
                args.Named.GetValueOrDefault("clipboard") == "true" || args.Named.GetValueOrDefault("to_clipboard") == "true")
                dict["to_clipboard"] = true;
            if (args.Named.TryGetValue("out", out var outPath) || args.Named.TryGetValue("path", out outPath))
                dict["out"] = outPath!;
            return new[] { Build(dict, command) };
        }
        if (command == "focus")
        {
            var target = args.Positional.FirstOrDefault() ?? args.Named.GetValueOrDefault("target") ?? "";
            if (target.Length == 0) throw Missing(command, "需要 target");
            var dict = NewDict("focus", ("target", target));
            var app = args.Named.GetValueOrDefault("app") ?? (args.Positional.Count > 1 ? args.Positional[1] : null);
            if (app is not null) dict["app"] = app;
            return new[] { Build(dict, command) };
        }
        _ = rest;
        throw new LineCommandException(LineCommandErrorKind.UnknownCommand, command, "");
    }

    private static LineCommandException Missing(string command, string detail)
        => new(LineCommandErrorKind.MissingArguments, command, detail);

    private static LineCommandException Invalid(string command, string detail)
        => new(LineCommandErrorKind.InvalidArguments, command, detail);
}
