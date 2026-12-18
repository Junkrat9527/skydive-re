using Action = System.Action;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;
using SkydiveRE.Core;

namespace SkydiveRE.Windows.Native;

/// <summary>Windows UI Automation：前台窗口元素树快照（自动脱敏密码/凭据字段）、元素操作与界面变化订阅。</summary>
public sealed class AccessibilityService : IDisposable
{
    private readonly object _lock = new();
    private readonly Dictionary<int, AutomationElement> _elements = new();
    private AutomationElement? _snapshotRoot;
    private StructureChangedEventHandler? _structureHandler;
    private AutomationPropertyChangedEventHandler? _propertyHandler;
    private AutomationElement? _observerRoot;
    private DateTimeOffset _lastUiEvent = DateTimeOffset.MinValue;
    public event Action? UiChanged;

    public bool IsObserverSupported => true;

    public AXContextPayload? CaptureContext(int maxChars, out string? appName, out string? windowTitle)
    {
        appName = null;
        windowTitle = null;
        if (maxChars <= 0) return null;
        try
        {
            var hwnd = Win32.GetForegroundWindow();
            if (hwnd == IntPtr.Zero) return null;
            appName = ForegroundProcessName(hwnd);
            windowTitle = Win32.DescribeWindow(hwnd);
            if (IsSecureDesktop()) return null;
            AutomationElement root;
            try { root = AutomationElement.FromHandle(hwnd); }
            catch { root = AutomationElement.FocusedElement; }
            if (root is null) return null;
            var nodes = BuildTree(root, maxChars, out var total, out var maxDepth, maxNodes: 160);
            if (nodes is null) return null;
            return AXContextRenderer.Render(nodes, appName, windowTitle, maxChars, 120);
        }
        catch
        {
            return null;
        }
    }

    private AXNodeSnapshot? BuildTree(AutomationElement root, int maxChars, out int total, out int maxDepth, int maxNodes)
    {
        var totalCount = 0;
        var depthMax = 0;
        var id = 0;
        var map = new Dictionary<int, AutomationElement>();
        var steps = 0;

        AXNodeSnapshot? Walk(AutomationElement el, int depth)
        {
            if (steps++ > maxNodes * 3) return null;
            totalCount++;
            depthMax = Math.Max(depthMax, depth);
            var current = el.Current;
            int nodeId;
            lock (_lock)
            {
                nodeId = ++id;
                map[nodeId] = el;
            }
            var node = new AXNodeSnapshot
            {
                ID = nodeId.ToString(),
                Role = CleanRole(current.ControlType?.ProgrammaticName),
                Title = current.Name,
                Label = current.HelpText,
                Value = SafeValue(el, current),
                Identifier = current.AutomationId,
                Help = current.HelpText,
                Enabled = current.IsEnabled,
                Focused = current.HasKeyboardFocus,
                IsSecure = current.IsPassword,
                Frame = RectFrom(current.BoundingRectangle)
            };
            if (depth < 8 && totalCount < maxNodes)
            {
                var walker = TreeWalker.ControlViewWalker;
                AutomationElement? child;
                try { child = walker.GetFirstChild(el); }
                catch { child = null; }
                while (child is not null && totalCount < maxNodes)
                {
                    AXNodeSnapshot? childNode;
                    try { childNode = Walk(child, depth + 1); }
                    catch { childNode = null; }
                    if (childNode is not null) node.Children.Add(childNode);
                    try { child = walker.GetNextSibling(child); }
                    catch { break; }
                }
            }
            return node;
        }

        var tree = Walk(root, 0);
        total = totalCount;
        maxDepth = depthMax;
        if (tree is null || total == 0) return null;
        lock (_lock)
        {
            _elements.Clear();
            foreach (var kv in map) _elements[kv.Key] = kv.Value;
            _snapshotRoot = root;
        }
        return tree;
    }

    private static string? SafeValue(AutomationElement el, AutomationElement.AutomationElementInformation current)
    {
        if (current.IsPassword) return null;
        try
        {
            if (el.TryGetCurrentPattern(ValuePattern.Pattern, out var obj) && obj is ValuePattern vp)
                return vp.Current.Value;
        }
        catch { }
        return null;
    }

    private static RectD? RectFrom(System.Windows.Rect r)
    {
        if (r.IsEmpty || double.IsInfinity(r.X) || double.IsInfinity(r.Y) || double.IsNaN(r.X) || double.IsNaN(r.Y)) return null;
        return new RectD(r.X, r.Y, r.Width, r.Height);
    }

    private static string CleanRole(string? programmatic)
    {
        if (string.IsNullOrEmpty(programmatic)) return "Unknown";
        var idx = programmatic.LastIndexOf('.');
        return idx >= 0 ? programmatic[(idx + 1)..] : programmatic;
    }

    public IReadOnlyList<AutomationElement> QueryElements(AXQuerySpec spec, out int totalMatches)
    {
        totalMatches = 0;
        var results = new List<AutomationElement>();
        AutomationElement? root = _snapshotRoot;
        if (root is null)
        {
            var hwnd = Win32.GetForegroundWindow();
            if (hwnd != IntPtr.Zero) root = AutomationElement.FromHandle(hwnd);
        }
        if (root is null) return results;
        var all = root.FindAll(TreeScope.Descendants, Condition.TrueCondition);
        var limit = Math.Clamp(spec.Limit <= 0 ? 20 : spec.Limit, 1, 100);
        var comparison = spec.CaseSensitive ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;
        for (var i = 0; i < all.Count && results.Count < limit; i++)
        {
            AutomationElement? el;
            try { el = all[i]; } catch { continue; }
            AutomationElement.AutomationElementInformation cur;
            try { cur = el.Current; } catch { continue; }
            var role = CleanRole(cur.ControlType?.ProgrammaticName);
            if (!string.IsNullOrWhiteSpace(spec.Role) && !role.Equals(StripControlType(spec.Role), StringComparison.OrdinalIgnoreCase)) continue;
            if (!string.IsNullOrWhiteSpace(spec.Identifier) && !Matches(cur.AutomationId, spec.Identifier, spec.Exact, comparison)) continue;
            if (!string.IsNullOrWhiteSpace(spec.Title) && !Matches(cur.Name, spec.Title, spec.Exact, comparison)) continue;
            if (!string.IsNullOrWhiteSpace(spec.Label) && !Matches(cur.HelpText, spec.Label, spec.Exact, comparison)) continue;
            if (!string.IsNullOrWhiteSpace(spec.Text))
            {
                var value = "";
                try
                {
                    if (el.TryGetCurrentPattern(ValuePattern.Pattern, out var vp) && vp is ValuePattern v) value = v.Current.Value;
                }
                catch { }
                if (!cur.IsPassword)
                {
                    var hay = cur.Name + " " + value + " " + cur.HelpText + " " + cur.AutomationId;
                    if (!Matches(hay, spec.Text, spec.Exact, comparison)) continue;
                }
                else if (!Matches(cur.Name, spec.Text, spec.Exact, comparison)) continue;
            }
            if (!string.IsNullOrWhiteSpace(spec.Value))
            {
                if (cur.IsPassword) continue;
                var value = "";
                try
                {
                    if (el.TryGetCurrentPattern(ValuePattern.Pattern, out var vp) && vp is ValuePattern v) value = v.Current.Value;
                }
                catch { }
                if (!Matches(value, spec.Value, spec.Exact, comparison)) continue;
            }
            totalMatches++;
            results.Add(el);
        }
        // count remaining matches (bounded) for reporting
        return results;
    }

    private static string StripControlType(string role)
    {
        var idx = role.LastIndexOf('.');
        return idx >= 0 ? role[(idx + 1)..] : role;
    }

    private static bool Matches(string haystack, string query, bool exact, StringComparison comparison)
    {
        if (exact) return haystack.Equals(query, comparison);
        return haystack.Contains(query, comparison);
    }

    public AutomationElement? ResolveTarget(AXTargetSpec spec)
    {
        if (spec.ElementID is int id)
        {
            lock (_lock) return _elements.TryGetValue(id, out var el) ? el : null;
        }
        if (!string.IsNullOrWhiteSpace(spec.Query))
        {
            var querySpec = new AXQuerySpec { Text = spec.Query, Role = spec.Role, Identifier = spec.Identifier, Title = spec.Title, Exact = spec.Exact, Limit = 1 };
            return QueryElements(querySpec, out _).FirstOrDefault();
        }
        var hwnd = Win32.GetForegroundWindow();
        return hwnd != IntPtr.Zero ? AutomationElement.FromHandle(hwnd) : null;
    }

    public string QueryText(AXQuerySpec spec)
    {
        var matches = QueryElements(spec, out var total);
        if (matches.Count == 0) return "未找到匹配的界面元素";
        var sb = new StringBuilder();
        sb.AppendLine($"匹配 {total} 个元素（显示前 {matches.Count} 个，id 来自最新快照）：");
        lock (_lock)
        {
            foreach (var el in matches)
            {
                var id = _elements.FirstOrDefault(kv => ReferenceEquals(kv.Value, el)).Key;
                if (id == 0) id = ++_nextQueryId;
                AutomationElement.AutomationElementInformation cur;
                try { cur = el.Current; } catch { continue; }
                var value = SafeValue(el, cur);
                var rect = RectFrom(cur.BoundingRectangle);
                sb.AppendLine($"- id={id} role={CleanRole(cur.ControlType?.ProgrammaticName)} name=\"{cur.Name}\" automationId=\"{cur.AutomationId}\" enabled={cur.IsEnabled} focused={cur.HasKeyboardFocus} frame={(rect is RectD r ? $"({r.X:0},{r.Y:0},{r.Width:0}x{r.Height:0})" : "-")}{(cur.IsPassword ? " [password]" : "")}");
            }
        }
        return sb.ToString();
    }

    private int _nextQueryId = 900000;

    public string ListActions(AXTargetSpec spec)
    {
        var el = ResolveTarget(spec);
        if (el is null) return "未找到目标元素";
        var patterns = new List<string>();
        try
        {
            foreach (var p in el.GetSupportedPatterns())
                patterns.Add(CleanRole(p.ProgrammaticName));
        }
        catch { }
        return patterns.Count == 0 ? "该元素没有可用的 UI Automation 操作模式（可回退坐标点击）" : "支持的操作: " + string.Join(", ", patterns);
    }

    public (bool Success, string Message, RectD? Center) Execute(string op, AXTargetSpec spec, string? value = null)
    {
        var el = ResolveTarget(spec);
        if (el is null) return (false, "未找到目标元素（可能界面已变化，请重新 ax_query）", null);
        try
        {
            var cur = el.Current;
            if (cur.IsPassword && op is "set_value" or "press" or "confirm")
                return (false, "拒绝操作密码/安全输入框", null);
            switch (op)
            {
                case "press":
                case "confirm":
                    if (el.TryGetCurrentPattern(InvokePattern.Pattern, out var inv) && inv is InvokePattern invoke)
                    {
                        invoke.Invoke();
                        return (true, "已执行 Invoke", null);
                    }
                    if (el.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var sel) && sel is SelectionItemPattern selectItem)
                    {
                        selectItem.Select();
                        return (true, "已选中元素", null);
                    }
                    if (el.TryGetCurrentPattern(TogglePattern.Pattern, out var tog) && tog is TogglePattern toggle)
                    {
                        toggle.Toggle();
                        return (true, "已切换元素", null);
                    }
                    if (el.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out var exp) && exp is ExpandCollapsePattern expand)
                    {
                        if (expand.Current.ExpandCollapseState == ExpandCollapseState.Collapsed) expand.Expand();
                        else expand.Collapse();
                        return (true, "已切换展开状态", null);
                    }
                    var r = RectFrom(cur.BoundingRectangle);
                    return (false, "元素不支持 Invoke/Select/Toggle/Expand，可回退到中心坐标点击", r);
                case "focus":
                    el.SetFocus();
                    return (true, "已聚焦元素", null);
                case "set_value":
                    if (el.TryGetCurrentPattern(ValuePattern.Pattern, out var vp) && vp is ValuePattern valuePattern)
                    {
                        valuePattern.SetValue(value ?? "");
                        var readback = valuePattern.Current.Value;
                        return (true, readback == (value ?? "") ? "已写入并回读校验" : "已写入（回读内容与输入不同，可能被控件格式化）", null);
                    }
                    return (false, "目标元素不支持 ValuePattern", null);
                case "select":
                    if (el.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var sp) && sp is SelectionItemPattern sip)
                    {
                        sip.Select();
                        return (true, "已选中元素", null);
                    }
                    return (false, "目标元素不支持 SelectionItemPattern", null);
                case "show_menu":
                    if (el.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out var ep) && ep is ExpandCollapsePattern ecp)
                    {
                        ecp.Expand();
                        return (true, "已展开菜单/下拉", null);
                    }
                    return (false, "目标元素不支持 ExpandCollapsePattern", null);
                default:
                    return (false, $"不支持的 AX 操作: {op}", null);
            }
        }
        catch (Exception ex)
        {
            return (false, "UI Automation 操作失败: " + ex.Message, null);
        }
    }

    public bool RaiseWindowByTitle(string? title)
    {
        try
        {
            var root = AutomationElement.RootElement;
            AutomationElement? target = null;
            if (!string.IsNullOrWhiteSpace(title))
            {
                var cond = new PropertyCondition(AutomationElement.NameProperty, title);
                target = root.FindFirst(TreeScope.Children, cond);
                if (target is null)
                {
                    var all = root.FindAll(TreeScope.Children, Condition.TrueCondition);
                    for (var i = 0; i < all.Count; i++)
                    {
                        var el = all[i];
                        if (el.Current.Name?.Contains(title, StringComparison.OrdinalIgnoreCase) == true) { target = el; break; }
                    }
                }
            }
            if (target is null)
            {
                var hwnd = Win32.GetForegroundWindow();
                target = hwnd != IntPtr.Zero ? AutomationElement.FromHandle(hwnd) : null;
            }
            if (target is null) return false;
            try
            {
                if (target.TryGetCurrentPattern(WindowPattern.Pattern, out var wp) && wp is WindowPattern windowPattern)
                {
                    if (windowPattern.Current.WindowVisualState == WindowVisualState.Minimized) windowPattern.SetWindowVisualState(WindowVisualState.Normal);
                }
            }
            catch { }
            var hwndTarget = new IntPtr(target.Current.NativeWindowHandle);
            if (hwndTarget != IntPtr.Zero)
            {
                if (Win32.IsIconic(hwndTarget)) Win32.ShowWindow(hwndTarget, Win32.SW_RESTORE);
                Win32.SetForegroundWindow(hwndTarget);
                Win32.BringWindowToTop(hwndTarget);
                return true;
            }
            return false;
        }
        catch { return false; }
    }

    public bool FocusWindowByApp(string? appName)
    {
        if (string.IsNullOrWhiteSpace(appName)) return false;
        var name = appName.Trim();
        foreach (var proc in Process.GetProcesses())
        {
            try
            {
                if (!proc.ProcessName.Equals(name, StringComparison.OrdinalIgnoreCase) &&
                    !proc.ProcessName.Contains(name, StringComparison.OrdinalIgnoreCase)) continue;
                var hwnd = proc.MainWindowHandle;
                if (hwnd != IntPtr.Zero)
                {
                    if (Win32.IsIconic(hwnd)) Win32.ShowWindow(hwnd, Win32.SW_RESTORE);
                    Win32.SetForegroundWindow(hwnd);
                    return true;
                }
            }
            catch { }
        }
        return false;
    }

    public void StartObserver()
    {
        StopObserver();
        try
        {
            var hwnd = Win32.GetForegroundWindow();
            if (hwnd == IntPtr.Zero) return;
            var root = AutomationElement.FromHandle(hwnd);
            _observerRoot = root;
            _structureHandler = (s, e) => NotifyUiChanged();
            _propertyHandler = (s, e) => NotifyUiChanged();
            Automation.AddStructureChangedEventHandler(root, TreeScope.Subtree, _structureHandler);
            Automation.AddAutomationPropertyChangedEventHandler(root, TreeScope.Subtree, _propertyHandler,
                AutomationElement.NameProperty, AutomationElement.IsEnabledProperty);
        }
        catch { }
    }

    public void StopObserver()
    {
        try
        {
            var root = _observerRoot ?? AutomationElement.RootElement;
            if (_structureHandler is not null) Automation.RemoveStructureChangedEventHandler(root, _structureHandler);
            if (_propertyHandler is not null) Automation.RemoveAutomationPropertyChangedEventHandler(root, _propertyHandler);
        }
        catch { }
        _structureHandler = null;
        _propertyHandler = null;
        _observerRoot = null;
    }

    private void NotifyUiChanged()
    {
        var now = DateTimeOffset.UtcNow;
        if (now - _lastUiEvent < TimeSpan.FromMilliseconds(120)) return;
        _lastUiEvent = now;
        UiChanged?.Invoke();
    }

    public static bool IsSecureDesktop()
    {
        try
        {
            var hDesk = Win32.OpenInputDesktop(0, false, Win32.DESKTOP_READOBJECTS);
            if (hDesk == IntPtr.Zero) return true;
            try
            {
                var sb = new StringBuilder(256);
                if (!Win32.GetUserObjectInformation(hDesk, Win32.UOI_NAME, sb, sb.Capacity * 2, out _)) return true;
                var name = sb.ToString();
                return !name.Equals("Default", StringComparison.OrdinalIgnoreCase);
            }
            finally { Win32.CloseDesktop(hDesk); }
        }
        catch { return false; }
    }

    public static string? ForegroundProcessName(IntPtr hwnd)
    {
        try
        {
            Win32.GetWindowThreadProcessId(hwnd, out var pid);
            if (pid == 0) return null;
            using var p = Process.GetProcessById((int)pid);
            return p.ProcessName;
        }
        catch { return null; }
    }

    public static string? ForegroundProcessPath(IntPtr hwnd)
    {
        try
        {
            Win32.GetWindowThreadProcessId(hwnd, out var pid);
            if (pid == 0) return null;
            var h = Win32.OpenProcess(Win32.PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return null;
            try
            {
                var sb = new StringBuilder(1024);
                var size = sb.Capacity;
                return Win32.QueryFullProcessImageName(h, 0, sb, ref size) ? sb.ToString() : null;
            }
            finally { Win32.CloseHandle(h); }
        }
        catch { return null; }
    }

    public static bool IsProcessElevated(IntPtr hwnd)
    {
        try
        {
            Win32.GetWindowThreadProcessId(hwnd, out var pid);
            var h = Win32.OpenProcess(Win32.PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return false;
            try
            {
                if (!Win32.OpenProcessToken(h, Win32.TOKEN_QUERY, out var token)) return false;
                try
                {
                    return Win32.GetTokenInformation(token, Win32.TokenElevation, out var elevation, Marshal.SizeOf<Win32.TOKEN_ELEVATION>(), out _)
                        && elevation.TokenIsElevated != 0;
                }
                finally { Win32.CloseHandle(token); }
            }
            finally { Win32.CloseHandle(h); }
        }
        catch { return false; }
    }

    public void Dispose() => StopObserver();
}
