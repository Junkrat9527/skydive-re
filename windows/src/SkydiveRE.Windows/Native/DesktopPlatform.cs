using System.Diagnostics;
using System.Windows.Automation;
using SkydiveRE.Core;
using CoreAction = SkydiveRE.Core.Action;

namespace SkydiveRE.Windows.Native;

public sealed class DesktopPlatform : IDesktopPlatform
{
    private readonly ScreenCaptureService _capture;
    private readonly AccessibilityService _accessibility;
    private readonly InputSimulator _input;
    private readonly WorkspaceStore _workspace;
    public event Action<CoreAction>? AnnotationRequested;
    public event Action<string>? OverlayCommandRequested;

    public DesktopPlatform(ScreenCaptureService capture, AccessibilityService accessibility, InputSimulator input, WorkspaceStore workspace)
    {
        _capture = capture;
        _accessibility = accessibility;
        _input = input;
        _workspace = workspace;
    }

    public InputSimulator Input => _input;
    public ScreenCaptureService CaptureService => _capture;
    public AccessibilityService Accessibility => _accessibility;

    public Task<IReadOnlyList<DisplayInfo>> GetDisplaysAsync(CancellationToken ct = default) =>
        Task.FromResult(_capture.GetDisplays());

    public PointD? GetCursorPosition() => _capture.GetCursorPosition();

    public async Task<CaptureFrame> CaptureAsync(DisplaySelectionMode mode, string displayUUID, bool includeCursor,
        int maxLongEdge, double jpegQuality, CancellationToken ct = default)
    {
        if (_capture.TryGetLatestFrame(TimeSpan.FromMilliseconds(600), out var cached) && cached is not null)
            return cached;
        return await Task.Run(() => _capture.Capture(mode, displayUUID, includeCursor, maxLongEdge, jpegQuality), ct).ConfigureAwait(false);
    }

    public Task<SafetyContext> GetSafetyContextAsync(CancellationToken ct = default)
    {
        return Task.Run(() =>
        {
            var hwnd = Win32.GetForegroundWindow();
            var exePath = hwnd != IntPtr.Zero ? AccessibilityService.ForegroundProcessPath(hwnd) : null;
            var name = hwnd != IntPtr.Zero ? AccessibilityService.ForegroundProcessName(hwnd) : null;
            bool focusedSecure = false;
            try
            {
                var focused = AutomationElement.FocusedElement;
                if (focused is not null) focusedSecure = focused.Current.IsPassword;
            }
            catch { }
            return new SafetyContext
            {
                FrontmostExecutable = exePath is null ? name : System.IO.Path.GetFileName(exePath),
                FrontmostName = name,
                IsSecureDesktop = AccessibilityService.IsSecureDesktop(),
                FocusedIsSecureTextField = focusedSecure,
                IsElevatedWindow = hwnd != IntPtr.Zero && AccessibilityService.IsProcessElevated(hwnd),
                ScreenBounds = _capture.VirtualScreenBounds()
            };
        }, ct);
    }

    public async Task<AXContextPayload?> CaptureAccessibilityAsync(int maxChars, CancellationToken ct = default)
    {
        return await Task.Run(() =>
        {
            var payload = _accessibility.CaptureContext(maxChars, out _, out _);
            return payload;
        }, ct).ConfigureAwait(false);
    }

    public async Task<bool> WaitForFrameChangeAsync(FrameFingerprint reference, double timeout, double interval,
        int maxLongEdge, double jpegQuality, CancellationToken ct = default)
    {
        var deadline = DateTimeOffset.UtcNow.AddSeconds(Math.Max(0.05, timeout));
        var step = TimeSpan.FromSeconds(Math.Max(0.08, interval));
        while (DateTimeOffset.UtcNow < deadline)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var frame = await Task.Run(() => _capture.Capture(DisplaySelectionMode.FollowMouse, "", true, maxLongEdge, jpegQuality), ct).ConfigureAwait(false);
                if (frame.Fingerprint is not null && frame.Fingerprint.IsChanged(reference)) return true;
            }
            catch { }
            await Task.Delay(step, ct).ConfigureAwait(false);
        }
        return false;
    }

    public Task<string?> ClipboardReadAsync(CancellationToken ct = default) => Task.Run(() => (string?)InputSimulator.ReadClipboard(), ct);

    public async Task<ExecutionOutcome> ExecuteAsync(CoreAction action, bool dryRun, CancellationToken ct = default)
    {
        if (dryRun)
        {
            return ExecutionOutcome.Dry($"would {action.Name}: {action.Summary}");
        }
        try
        {
            switch (action.Kind)
            {
                case ActionKind.Click:
                    _input.ClickAt((int)Math.Round(action.X), (int)Math.Round(action.Y), "left", 1, action.PressMs);
                    return ExecutionOutcome.Ok("已左键单击");
                case ActionKind.DoubleClick:
                    _input.ClickAt((int)Math.Round(action.X), (int)Math.Round(action.Y), "left", 2, 0);
                    return ExecutionOutcome.Ok("已双击");
                case ActionKind.RightClick:
                    _input.ClickAt((int)Math.Round(action.X), (int)Math.Round(action.Y), "right", 1, action.PressMs);
                    return ExecutionOutcome.Ok("已右键单击");
                case ActionKind.MiddleClick:
                    _input.ClickAt((int)Math.Round(action.X), (int)Math.Round(action.Y), "middle", 1, action.PressMs);
                    return ExecutionOutcome.Ok("已中键单击");
                case ActionKind.ClickCount:
                    _input.ClickAt((int)Math.Round(action.X), (int)Math.Round(action.Y), action.Button, action.Count, action.PressMs);
                    return ExecutionOutcome.Ok($"已点击 {action.Count} 次");
                case ActionKind.Confirm:
                    await Task.Delay(Math.Clamp(action.DelayMs, 0, 5000), ct).ConfigureAwait(false);
                    _input.ClickAt((int)Math.Round(action.X), (int)Math.Round(action.Y), "left", 1, 0);
                    return ExecutionOutcome.Ok("已确认点击");
                case ActionKind.Move:
                    _input.MoveTo((int)Math.Round(action.X), (int)Math.Round(action.Y));
                    return ExecutionOutcome.Ok("已移动鼠标");
                case ActionKind.MoveRelative:
                    _input.MoveRelative((int)Math.Round(action.Dx), (int)Math.Round(action.Dy));
                    return ExecutionOutcome.Ok("已相对移动鼠标");
                case ActionKind.Drag:
                    _input.Drag((int)Math.Round(action.FromX), (int)Math.Round(action.FromY), (int)Math.Round(action.ToX), (int)Math.Round(action.ToY), action.DurationMs);
                    return ExecutionOutcome.Ok("已完成拖拽");
                case ActionKind.DragPath:
                    _input.DragPath(action.Points ?? Array.Empty<PointD>(), action.DurationMs);
                    return ExecutionOutcome.Ok("已完成路径拖拽");
                case ActionKind.Type:
                    await _input.TypeTextAsync(action.Text ?? "", ct).ConfigureAwait(false);
                    return ExecutionOutcome.Ok($"已输入 {action.Text?.Length ?? 0} 个字符");
                case ActionKind.Key:
                    _input.SendKey(action.Key ?? "");
                    return ExecutionOutcome.Ok($"已按键 {action.Key}");
                case ActionKind.Hold:
                    _input.HoldKey(action.Key ?? "");
                    return ExecutionOutcome.Ok($"已按住 {action.Key}");
                case ActionKind.Release:
                    _input.ReleaseKey(action.Key);
                    return ExecutionOutcome.Ok(action.Key is null ? "已松开全部按键" : $"已松开 {action.Key}");
                case ActionKind.HoldMouse:
                    _input.HoldMouse(action.Button);
                    return ExecutionOutcome.Ok($"已按住鼠标 {action.Button}");
                case ActionKind.ReleaseMouse:
                    _input.ReleaseMouse(string.IsNullOrWhiteSpace(action.Key) ? (action.Button == "left" ? null : action.Button) : action.Key);
                    return ExecutionOutcome.Ok("已松开鼠标按键");
                case ActionKind.Scroll:
                    _input.Scroll((int)Math.Round(action.Dx), (int)Math.Round(action.Dy));
                    return ExecutionOutcome.Ok($"已滚动 dx={action.Dx}, dy={action.Dy}");
                case ActionKind.Wait:
                    await Task.Delay(Math.Clamp(action.DelayMs, 0, 30000), ct).ConfigureAwait(false);
                    return ExecutionOutcome.Ok($"已等待 {action.DelayMs}ms");
                case ActionKind.ClipboardRead:
                    var text = InputSimulator.ReadClipboard();
                    return ExecutionOutcome.Ok("剪贴板内容: " + (text.Length > 4000 ? text[..4000] + "…" : text));
                case ActionKind.ClipboardWrite:
                    InputSimulator.CopyToClipboard(action.Text ?? "");
                    return ExecutionOutcome.Ok($"已写入剪贴板（{action.Text?.Length ?? 0} 字符）");
                case ActionKind.ClipboardClear:
                    InputSimulator.CopyToClipboard("");
                    return ExecutionOutcome.Ok("已清空剪贴板文本");
                case ActionKind.Inspect:
                    return ExecutionOutcome.Ok(BuildInspectText());
                case ActionKind.ScreenshotRegion:
                {
                    var frame = await Task.Run(() => _capture.Capture(DisplaySelectionMode.FollowMouse, "", false, 4096, 0.9), ct).ConfigureAwait(false);
                    var info = $"区域抓取完成（截图 {frame.PixelWidth}x{frame.PixelHeight}，全局坐标映射按当前显示器）";
                    if (action.ToClipboard)
                    {
                        try
                        {
                            var temp = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "skydive-region-" + Guid.NewGuid().ToString("N") + ".jpg");
                            await System.IO.File.WriteAllBytesAsync(temp, frame.Jpeg, ct).ConfigureAwait(false);
                            // WPF 剪贴板需要 STA，交由 UI 层处理更可靠；此处退化为复制路径信息
                            if (!string.IsNullOrWhiteSpace(action.Out))
                            {
                                await System.IO.File.WriteAllBytesAsync(action.Out!, frame.Jpeg, ct).ConfigureAwait(false);
                                info += $"；已保存到 {action.Out}";
                            }
                        }
                        catch (Exception ex) { info += $"；写入失败：{ex.Message}"; }
                    }
                    else if (!string.IsNullOrWhiteSpace(action.Out))
                    {
                        await System.IO.File.WriteAllBytesAsync(action.Out!, frame.Jpeg, ct).ConfigureAwait(false);
                        info += $"；已保存到 {action.Out}";
                    }
                    return ExecutionOutcome.Ok(info);
                }
                case ActionKind.Focus:
                    return ExecutionOutcome.Ok(HandleFocus(action));
                case ActionKind.DrawArrow:
                case ActionKind.DrawText:
                case ActionKind.DrawLine:
                case ActionKind.DrawRect:
                case ActionKind.DrawEllipse:
                case ActionKind.DrawHighlight:
                case ActionKind.DrawPath:
                case ActionKind.DrawBadge:
                case ActionKind.Spotlight:
                case ActionKind.DimScreen:
                    AnnotationRequested?.Invoke(action);
                    return ExecutionOutcome.Ok($"已发送批注 {action.Name} 到桌面浮层");
                case ActionKind.UndoAnnotation:
                    OverlayCommandRequested?.Invoke("undo");
                    return ExecutionOutcome.Ok("已撤销批注");
                case ActionKind.RedoAnnotation:
                    OverlayCommandRequested?.Invoke("redo");
                    return ExecutionOutcome.Ok("已重做批注");
                case ActionKind.RemoveAnnotation:
                    OverlayCommandRequested?.Invoke("remove:" + (action.Target ?? ""));
                    return ExecutionOutcome.Ok($"已移除批注 {action.Target}");
                case ActionKind.ClearAnnotations:
                    OverlayCommandRequested?.Invoke("clear");
                    return ExecutionOutcome.Ok("已清空批注");
                case ActionKind.InvertScreen:
                    OverlayCommandRequested?.Invoke("invert");
                    return ExecutionOutcome.Ok("已反转屏幕颜色（桌面浮层）");
                case ActionKind.NoteList:
                    return HandleNoteList(action);
                case ActionKind.NoteRead:
                    return HandleNoteRead(action);
                case ActionKind.NoteWrite:
                    return HandleNoteWrite(action);
                case ActionKind.NoteAppend:
                    return HandleNoteAppend(action);
                case ActionKind.NoteLink:
                    return HandleNoteLink(action);
                case ActionKind.AxQuery:
                    return ExecutionOutcome.Ok(_accessibility.QueryText(action.AXQuery ?? new AXQuerySpec()));
                case ActionKind.AxActions:
                    return ExecutionOutcome.Ok(_accessibility.ListActions(action.AXTarget ?? new AXTargetSpec()));
                case ActionKind.AxRaiseWindow:
                    return _accessibility.RaiseWindowByTitle(action.Title)
                        ? ExecutionOutcome.Ok($"已抬起窗口 {action.Title}")
                        : ExecutionOutcome.Fail($"未找到窗口 {action.Title}");
                case ActionKind.AxPress:
                case ActionKind.AxConfirm:
                case ActionKind.AxFocus:
                case ActionKind.AxSetValue:
                case ActionKind.AxSelect:
                case ActionKind.AxShowMenu:
                    return HandleAx(action);
                case ActionKind.Done:
                    return ExecutionOutcome.Ok(action.Text ?? "完成");
                default:
                    return ExecutionOutcome.Fail($"暂未实现动作: {action.Kind}");
            }
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex)
        {
            return ExecutionOutcome.Fail($"执行失败: {ex.Message}");
        }
    }

    private string BuildInspectText()
    {
        var hwnd = Win32.GetForegroundWindow();
        var exe = AccessibilityService.ForegroundProcessPath(hwnd);
        var secure = AccessibilityService.IsSecureDesktop();
        var bounds = _capture.VirtualScreenBounds();
        var cursor = _capture.GetCursorPosition();
        var displays = _capture.GetDisplays();
        return $"前台应用: {AccessibilityService.ForegroundProcessName(hwnd) ?? "未知"} ({exe ?? "?"})；窗口: \"{Win32.DescribeWindow(hwnd)}\"；安全桌面: {(secure ? "是（禁止操作）" : "否")}；虚拟屏幕: ({bounds.X},{bounds.Y}) {bounds.Width}x{bounds.Height}；光标: {(cursor is PointD p ? $"({p.X},{p.Y})" : "未知")}；显示器: " + string.Join("; ", displays.Select(d => $"{d.DisplayID} {d.Bounds.Width}x{d.Bounds.Height}{(d.IsMain ? " 主屏" : "")}"));
    }

    private string HandleFocus(CoreAction action)
    {
        var target = (action.Target ?? "window").Trim().ToLowerInvariant();
        if (target is "application" or "app")
        {
            return _accessibility.FocusWindowByApp(action.App) ? $"已聚焦应用 {action.App}" : $"未找到应用 {action.App}";
        }
        var hwnd = Win32.GetForegroundWindow();
        if (hwnd != IntPtr.Zero)
        {
            if (Win32.IsIconic(hwnd)) Win32.ShowWindow(hwnd, Win32.SW_RESTORE);
            Win32.SetForegroundWindow(hwnd);
            return "已抬起当前前台窗口";
        }
        return "没有可聚焦的前台窗口";
    }

    private ExecutionOutcome HandleAx(CoreAction action)
    {
        var spec = action.AXTarget ?? new AXTargetSpec();
        var op = action.Kind switch
        {
            ActionKind.AxPress => "press",
            ActionKind.AxConfirm => "confirm",
            ActionKind.AxFocus => "focus",
            ActionKind.AxSetValue => "set_value",
            ActionKind.AxSelect => "select",
            ActionKind.AxShowMenu => "show_menu",
            _ => "press"
        };
        var result = _accessibility.Execute(op, spec, action.Value);
        if (result.Success) return ExecutionOutcome.Ok(result.Message);
        if (op is "press" or "confirm" && action.AllowFallback && result.Center is RectD rect)
        {
            var cx = rect.X + rect.Width / 2;
            var cy = rect.Y + rect.Height / 2;
            _input.ClickAt((int)Math.Round(cx), (int)Math.Round(cy), "left", 1, 0);
            return ExecutionOutcome.Ok(result.Message + "；已回退到元素中心坐标点击");
        }
        return ExecutionOutcome.Fail(result.Message);
    }

    private ExecutionOutcome HandleNoteList(CoreAction action)
    {
        var notes = _workspace.Notes;
        var query = action.Query?.Trim() ?? "";
        if (query.Length > 0)
        {
            var lower = query.ToLowerInvariant();
            notes = notes.Where(n => n.Title.ToLowerInvariant().Contains(lower) || n.Body.ToLowerInvariant().Contains(lower)).ToList();
        }
        if (notes.Count == 0) return ExecutionOutcome.Ok("没有匹配的本地笔记");
        var lines = notes.Take(50).Select(n => $"- id={n.ID} title=\"{n.Title}\"" + (n.IncludeInContext ? " context=global" : "") + (n.TaskID is Guid t ? $" task={t.ToString()[..8]}" : ""));
        return ExecutionOutcome.Ok($"本地笔记（{notes.Count} 条）：\n" + string.Join("\n", lines));
    }

    private ExecutionOutcome HandleNoteRead(CoreAction action)
    {
        var note = _workspace.FindNote(action.Target);
        if (note is null) return ExecutionOutcome.Fail($"未找到笔记: {action.Target}");
        return ExecutionOutcome.Ok($"# {note.Title}\nid={note.ID}\n\n{note.Body}");
    }

    private ExecutionOutcome HandleNoteWrite(CoreAction action)
    {
        if (!string.IsNullOrWhiteSpace(action.NoteId) && _workspace.Note(Guid.TryParse(action.NoteId, out var gid) ? gid : Guid.Empty) is not null)
        {
            var updated = _workspace.UpdateNote(Guid.Parse(action.NoteId!), title: action.Title, body: action.Body ?? "");
            return ExecutionOutcome.Ok($"已更新笔记 id={updated?.ID}");
        }
        if (!string.IsNullOrWhiteSpace(action.NoteId) && _workspace.FindNote(action.NoteId) is { } found)
        {
            var updated = _workspace.UpdateNote(found.ID, title: action.Title, body: action.Body ?? "");
            return ExecutionOutcome.Ok($"已更新笔记 id={updated?.ID}");
        }
        var created = _workspace.CreateNote(action.Title ?? "新笔记", action.Body ?? "");
        return ExecutionOutcome.Ok($"已创建笔记 id={created.ID} title=\"{created.Title}\"");
    }

    private ExecutionOutcome HandleNoteAppend(CoreAction action)
    {
        var note = _workspace.FindNote(action.Target);
        if (note is null) return ExecutionOutcome.Fail($"未找到笔记: {action.Target}");
        var updated = _workspace.AppendNote(note.ID, action.Text ?? "");
        return ExecutionOutcome.Ok($"已追加到笔记 id={updated?.ID}");
    }

    private ExecutionOutcome HandleNoteLink(CoreAction action)
    {
        var note = _workspace.FindNote(action.Target);
        if (note is null) return ExecutionOutcome.Fail($"未找到笔记: {action.Target}");
        _workspace.UpdateNote(note.ID, includeInContext: true);
        return ExecutionOutcome.Ok($"已把笔记 {note.ID} 设为全局注入上下文");
    }
}
