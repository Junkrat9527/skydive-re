using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Threading;
using SkydiveRE.Core;
using SkydiveRE.Windows.Services;
using SkydiveRE.Windows.Native;

namespace SkydiveRE.Windows;

/// <summary>
/// 桌面透明批注层：置顶、无边框、默认鼠标穿透；支持画笔/荧光笔/橡皮、撤销重做、清空、保存到 Ink 素材库，
/// 以及模型协议里的箭头/文字/矩形/椭圆/高亮/路径/编号/聚光/变暗等标注指令。
/// </summary>
public sealed class OverlayWindow : Window
{
    private const int GWL_EXSTYLE = -20;
    private const int WS_EX_TRANSPARENT = 0x20;
    private const int WS_EX_TOOLWINDOW = 0x80;
    private const int WS_EX_LAYERED = 0x80000;
    private const int WS_EX_NOACTIVATE = 0x08000000;
    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

    private sealed class Stroke
    {
        public List<Point> Points { get; init; } = new();
        public Color Color { get; init; } = Colors.White;
        public double Width { get; init; } = 3;
        public bool Highlighter { get; init; }
        public string Kind { get; init; } = "freehand";
        public string? Text { get; init; }
        public bool Filled { get; init; }
    }

    private readonly AppServices _services;
    private readonly Canvas _canvas = new();
    private readonly Canvas _toolbar = new();
    private readonly List<Stroke> _strokes = new();
    private readonly Stack<Stroke> _redo = new();
    private readonly List<UIElement> _extraVisuals = new();
    private readonly Border _toolbarHost;
    private readonly TextBlock _hint;
    private Stroke? _current;
    private Polyline? _currentLine;
    private string _tool = "pen";
    private Color _color = Ui.Accent;
    private bool _interactive;
    private bool _drawing;
    private DispatcherTimer? _fadeTimer;
    private DispatcherTimer? _clearTimer;
    private double _dragOffsetX;
    private double _dragOffsetY;
    private bool _draggingToolbar;
    private bool _invertTint;

    public bool IsInteractive => _interactive;

    public OverlayWindow(AppServices services)
    {
        _services = services;
        Title = "桌面标注";
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ResizeMode = ResizeMode.NoResize;
        ShowActivated = false;
        Left = SystemParameters.VirtualScreenLeft;
        Top = SystemParameters.VirtualScreenTop;
        Width = Math.Max(1, SystemParameters.VirtualScreenWidth);
        Height = Math.Max(1, SystemParameters.VirtualScreenHeight);
        Cursor = Cursors.Cross;

        _canvas.Background = Brushes.Transparent;
        _canvas.MouseLeftButtonDown += CanvasMouseDown;
        _canvas.MouseMove += CanvasMouseMove;
        _canvas.MouseLeftButtonUp += CanvasMouseUp;
        Content = _canvas;

        _hint = Ui.T("桌面标注：画笔拖动绘制 · Esc 退出标注层", 12, color: Ui.Sub);

        var toolbarPanel = new StackPanel { Orientation = Orientation.Horizontal, Background = Brushes.Transparent };
        toolbarPanel.Children.Add(Ui.Btn("画笔", () => SelectTool("pen"), primary: _tool == "pen"));
        toolbarPanel.Children.Add(Ui.Btn("荧光", () => SelectTool("highlighter"), primary: _tool == "highlighter"));
        toolbarPanel.Children.Add(Ui.Btn("橡皮", () => SelectTool("eraser"), primary: _tool == "eraser"));
        toolbarPanel.Children.Add(Ui.Btn("撤销", Undo));
        toolbarPanel.Children.Add(Ui.Btn("重做", Redo));
        toolbarPanel.Children.Add(Ui.Btn("清空", () => { PushUndoSnapshot(); ClearVisuals(); }));
        toolbarPanel.Children.Add(Ui.Btn("保存到素材库", SaveToInk));
        toolbarPanel.Children.Add(Ui.Btn("结束标注", EndAnnotation, danger: true));
        _toolbarHost = new Border
        {
            Background = Ui.B(Ui.C2),
            BorderBrush = Ui.B(Ui.LineColor),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(8, 6, 8, 6),
            Child = new StackPanel { Children = { toolbarPanel, _hint } },
            Visibility = Visibility.Collapsed
        };
        _toolbar.Children.Add(_toolbarHost);
        _toolbarHost.MouseLeftButtonDown += (s, e) =>
        {
            _draggingToolbar = true;
            var pos = e.GetPosition(_canvas);
            _dragOffsetX = pos.X - Canvas.GetLeft(_toolbarHost);
            _dragOffsetY = pos.Y - Canvas.GetTop(_toolbarHost);
            e.Handled = true;
        };
        _toolbarHost.MouseMove += (s, e) =>
        {
            if (!_draggingToolbar) return;
            var pos = e.GetPosition(_canvas);
            Canvas.SetLeft(_toolbarHost, Math.Max(0, Math.Min(ActualWidth - 420, pos.X - _dragOffsetX)));
            Canvas.SetTop(_toolbarHost, Math.Max(0, Math.Min(ActualHeight - 60, pos.Y - _dragOffsetY)));
        };
        _toolbarHost.MouseLeftButtonUp += (s, e) => { _draggingToolbar = false; e.Handled = true; };
        _canvas.Children.Add(_toolbar);
        Canvas.SetLeft(_toolbarHost, 24);
        Canvas.SetTop(_toolbarHost, 24);
        _toolbar.IsHitTestVisible = true;

        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) EndAnnotation();
            else if (e.Key == Key.Z && Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) Undo();
            else if (e.Key == Key.Y && Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) Redo();
        };
        SourceInitialized += (_, _) => ApplyClickThrough(!_interactive);
    }

    public void SetInteractive(bool interactive)
    {
        _interactive = interactive;
        _toolbarHost.Visibility = interactive ? Visibility.Visible : Visibility.Collapsed;
        ApplyClickThrough(!interactive);
        if (interactive)
        {
            Show();
            Activate();
            Focus();
        }
        else
        {
            _drawing = false;
            _current = null;
            _currentLine = null;
            // 保留已画的标注直到自动淡出/清空
        }
    }

    public void BeginAnnotation()
    {
        Show();
        SetInteractive(true);
    }

    public void EndAnnotation()
    {
        SetInteractive(false);
        ScheduleFade();
    }

    public void ToggleAnnotation()
    {
        if (_interactive) EndAnnotation();
        else BeginAnnotation();
    }

    private void ApplyClickThrough(bool clickThrough)
    {
        var handle = new WindowInteropHelper(this).Handle;
        if (handle == IntPtr.Zero) return;
        var ex = GetWindowLong(handle, GWL_EXSTYLE);
        ex |= WS_EX_TOOLWINDOW | WS_EX_LAYERED;
        if (clickThrough)
        {
            ex |= WS_EX_TRANSPARENT | WS_EX_NOACTIVATE;
            _canvas.IsHitTestVisible = false;
            _toolbar.IsHitTestVisible = false;
        }
        else
        {
            ex &= ~(WS_EX_TRANSPARENT | WS_EX_NOACTIVATE);
            _canvas.IsHitTestVisible = true;
            _toolbar.IsHitTestVisible = true;
        }
        SetWindowLong(handle, GWL_EXSTYLE, ex);
    }

    private void SelectTool(string tool)
    {
        _tool = tool;
        _hint.Text = tool switch
        {
            "highlighter" => "荧光笔：拖动绘制半透明高亮 · Esc 退出标注层",
            "eraser" => "橡皮：划过线条删除 · Esc 退出标注层",
            _ => "桌面标注：画笔拖动绘制 · Esc 退出标注层"
        };
    }

    private void CanvasMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (!_interactive) return;
        var pos = e.GetPosition(_canvas);
        if (_tool == "eraser") { _drawing = true; EraseAt(pos); return; }
        CancelTimers();
        _redo.Clear();
        _drawing = true;
        _current = new Stroke
        {
            Color = _tool == "highlighter" ? Color.FromArgb(255, 255, 214, 64) : _color,
            Width = _tool == "highlighter" ? 16 : 3,
            Highlighter = _tool == "highlighter",
            Points = { pos }
        };
        _currentLine = new Polyline
        {
            Stroke = new SolidColorBrush(_current.Color),
            StrokeThickness = _current.Width,
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            Opacity = _current.Highlighter ? 0.35 : 1,
            IsHitTestVisible = false
        };
        _currentLine.Points.Add(pos);
        _canvas.Children.Add(_currentLine);
        _canvas.CaptureMouse();
    }

    private void CanvasMouseMove(object sender, MouseEventArgs e)
    {
        if (!_interactive || !_drawing) return;
        var pos = e.GetPosition(_canvas);
        if (_tool == "eraser") { EraseAt(pos); return; }
        if (_current is null || _currentLine is null) return;
        _current.Points.Add(pos);
        _currentLine.Points.Add(pos);
    }

    private void CanvasMouseUp(object sender, MouseButtonEventArgs e)
    {
        if (!_interactive) return;
        _drawing = false;
        _canvas.ReleaseMouseCapture();
        if (_tool == "eraser") return;
        if (_current is not null)
        {
            _strokes.Add(_current);
            _current = null;
            _currentLine = null;
        }
    }

    private void EraseAt(Point p)
    {
        var radius = 12.0;
        var removed = false;
        for (var i = _strokes.Count - 1; i >= 0; i--)
        {
            if (_strokes[i].Points.Any(q => (q - p).Length <= radius))
            {
                _strokes.RemoveAt(i);
                removed = true;
            }
        }
        if (removed) Rebuild();
    }

    private void PushUndoSnapshot()
    {
        if (_strokes.Count > 0)
        {
            // 清空操作：将全部线条压入重做栈，撤销可恢复
            _redo.Clear();
            foreach (var s in Enumerable.Reverse(_strokes)) _redo.Push(s);
        }
    }

    private void Undo()
    {
        if (_strokes.Count == 0) return;
        var last = _strokes[^1];
        _strokes.RemoveAt(_strokes.Count - 1);
        _redo.Push(last);
        Rebuild();
    }

    private void Redo()
    {
        if (_redo.Count == 0) return;
        _strokes.Add(_redo.Pop());
        Rebuild();
    }

    private void ClearVisuals()
    {
        _strokes.Clear();
        _redo.Clear();
        _extraVisuals.Clear();
        _invertTint = false;
        Rebuild();
    }

    private void Rebuild()
    {
        _canvas.Children.Clear();
        if (_invertTint)
            _canvas.Children.Add(new Rectangle { Width = ActualWidth, Height = ActualHeight, Fill = new SolidColorBrush(Color.FromArgb(70, 255, 255, 255)), IsHitTestVisible = false });
        foreach (var s in _strokes) AddStrokeVisual(s, 1.0, top: false);
        foreach (var el in _extraVisuals) _canvas.Children.Add(el);
        _canvas.Children.Add(_toolbar);
    }

    private void AddStrokeVisual(Stroke s, double scale, bool top)
    {
        if (s.Kind == "text" && s.Text is not null && s.Points.Count > 0)
        {
            var tb = new TextBlock
            {
                Text = s.Text,
                Foreground = new SolidColorBrush(s.Color),
                FontSize = Math.Max(12, s.Width * 6),
                FontFamily = Ui.Font,
                Background = new SolidColorBrush(Color.FromArgb(120, 0, 0, 0)),
                Padding = new Thickness(4, 2, 4, 2),
                IsHitTestVisible = false
            };
            Canvas.SetLeft(tb, s.Points[0].X * scale);
            Canvas.SetTop(tb, s.Points[0].Y * scale);
            _canvas.Children.Add(tb);
            return;
        }
        if (s.Points.Count == 1) return;
        var line = new Polyline
        {
            Stroke = new SolidColorBrush(s.Color),
            StrokeThickness = s.Width,
            Opacity = s.Highlighter ? 0.35 : 1,
            Fill = s.Filled ? new SolidColorBrush(Color.FromArgb(60, s.Color.R, s.Color.G, s.Color.B)) : null,
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            IsHitTestVisible = false
        };
        foreach (var p in s.Points) line.Points.Add(new Point(p.X * scale, p.Y * scale));
        _canvas.Children.Add(line);
    }

    /// <summary>执行模型协议中的桌面标注动作（坐标为物理屏幕像素）。</summary>
    public void ApplyAction(SkydiveRE.Core.Action action)
    {
        if (!IsVisible) Show();
        CancelTimers();
        var bounds = _services.Capture.VirtualScreenBounds();
        // 屏幕物理像素 → 覆盖层 DIP（简化：按窗口与虚拟桌面宽度比例缩放；混合 DPI 详见文档已知限制）
        var sx = ActualWidth > 0 ? ActualWidth / Math.Max(1, bounds.Width) : 1;
        var sy = ActualHeight > 0 ? ActualHeight / Math.Max(1, bounds.Height) : 1;
        double X(double px) => (px - bounds.X) * sx;
        double Y(double py) => (py - bounds.Y) * sy;
        var color = ParseColor(action.Color) ?? Ui.Accent;
        var width = Math.Max(1, action.LineWidth);
        switch (action.Kind)
        {
            case ActionKind.DrawArrow:
                _strokes.Add(new Stroke { Color = color, Width = width, Kind = "arrow", Points = { new Point(X(action.FromX), Y(action.FromY)), new Point(X(action.ToX), Y(action.ToY)) } });
                AddArrowHead(new Point(X(action.FromX), Y(action.FromY)), new Point(X(action.ToX), Y(action.ToY)), color, width + 2);
                break;
            case ActionKind.DrawLine:
                _strokes.Add(new Stroke { Color = color, Width = width, Kind = "line", Points = { new Point(X(action.FromX), Y(action.FromY)), new Point(X(action.ToX), Y(action.ToY)) } });
                break;
            case ActionKind.DrawRect:
                AddRect(X(action.X), Y(action.Y), action.Width * sx, action.Height * sy, color, width);
                break;
            case ActionKind.DrawEllipse:
                AddEllipse(X(action.X), Y(action.Y), action.Width * sx, action.Height * sy, color, width);
                break;
            case ActionKind.DrawHighlight:
                AddRect(X(action.X), Y(action.Y), action.Width * sx, action.Height * sy, Color.FromArgb(255, 255, 214, 64), 10, 0.35, radius: 6);
                break;
            case ActionKind.DrawText:
                _strokes.Add(new Stroke { Color = color, Width = Math.Max(2, action.Size / 6.0), Kind = "text", Text = action.Text ?? "", Points = { new Point(X(action.X), Y(action.Y)) } });
                break;
            case ActionKind.DrawPath:
                if (action.Points is { Count: > 1 })
                    _strokes.Add(new Stroke { Color = color, Width = width, Kind = "path", Points = action.Points.Select(p => new Point(X(p.X), Y(p.Y))).ToList() });
                break;
            case ActionKind.DrawBadge:
                AddBadge(X(action.X), Y(action.Y), action.Number ?? action.Count, color);
                break;
            case ActionKind.Spotlight:
                AddSpotlight(X(action.X), Y(action.Y), action.Width * sx, action.Height * sy);
                break;
            case ActionKind.DimScreen:
                AddRect(0, 0, ActualWidth, ActualHeight, Colors.Black, 0, 0.35);
                break;
            case ActionKind.InvertScreen:
                _invertTint = true;
                break;
            case ActionKind.UndoAnnotation:
                Undo();
                return;
            case ActionKind.RedoAnnotation:
                Redo();
                return;
            case ActionKind.ClearAnnotations:
                ClearVisuals();
                return;
            case ActionKind.RemoveAnnotation:
                RemoveByTarget(action.Target);
                return;
        }
        Rebuild();
        ScheduleFade();
    }

    public void ApplyCommand(string command)
    {
        switch (command)
        {
            case "undo": Undo(); break;
            case "redo": Redo(); break;
            case "clear": ClearVisuals(); break;
            case "invert":
                _invertTint = !_invertTint;
                Rebuild();
                break;
            default:
                if (command.StartsWith("remove:", StringComparison.Ordinal)) RemoveByTarget(command["remove:".Length..]);
                break;
        }
    }

    private void RemoveByTarget(string? target)
    {
        if (string.IsNullOrWhiteSpace(target)) return;
        if (int.TryParse(target, out var index))
        {
            // 编号形式：移除对应徽章及最后一条线
            var badges = _extraVisuals.OfType<Border>().Where(b => (b.Tag as string) == target).ToList();
            foreach (var b in badges) { _extraVisuals.Remove(b); _canvas.Children.Remove(b); }
            return;
        }
        // 文本/标记匹配
        _strokes.RemoveAll(s => s.Kind == "text" && (s.Text ?? "").Contains(target, StringComparison.Ordinal));
        Rebuild();
    }

    private void AddArrowHead(Point from, Point to, Color color, double size)
    {
        var angle = Math.Atan2(to.Y - from.Y, to.X - from.X);
        var len = Math.Max(10, size * 3);
        var p1 = new Point(to.X - len * Math.Cos(angle - 0.45), to.Y - len * Math.Sin(angle - 0.45));
        var p2 = new Point(to.X - len * Math.Cos(angle + 0.45), to.Y - len * Math.Sin(angle + 0.45));
        var poly = new Polygon { Fill = new SolidColorBrush(color), IsHitTestVisible = false };
        poly.Points.Add(to); poly.Points.Add(p1); poly.Points.Add(p2);
        _extraVisuals.Add(poly);
    }

    private void AddRect(double x, double y, double w, double h, Color color, double thickness, double opacity = 1, double radius = 0)
    {
        var r = new Rectangle
        {
            Width = Math.Max(1, w),
            Height = Math.Max(1, h),
            Stroke = new SolidColorBrush(color),
            StrokeThickness = thickness,
            Fill = thickness == 0 ? new SolidColorBrush(Color.FromArgb((byte)(opacity * 255), color.R, color.G, color.B)) : null,
            Opacity = opacity,
            RadiusX = radius,
            RadiusY = radius,
            IsHitTestVisible = false
        };
        Canvas.SetLeft(r, x); Canvas.SetTop(r, y);
        _extraVisuals.Add(r);
        _canvas.Children.Add(r);
    }

    private void AddEllipse(double x, double y, double w, double h, Color color, double thickness)
    {
        var e = new Ellipse
        {
            Width = Math.Max(1, w),
            Height = Math.Max(1, h),
            Stroke = new SolidColorBrush(color),
            StrokeThickness = thickness,
            IsHitTestVisible = false
        };
        Canvas.SetLeft(e, x); Canvas.SetTop(e, y);
        _extraVisuals.Add(e);
        _canvas.Children.Add(e);
    }

    private void AddBadge(double x, double y, int number, Color color)
    {
        var b = new Border
        {
            Width = 28, Height = 28, CornerRadius = new CornerRadius(14),
            Background = new SolidColorBrush(color),
            Child = new TextBlock { Text = number.ToString(), Foreground = Brushes.Black, FontWeight = FontWeights.Bold, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
            Tag = number.ToString(),
            IsHitTestVisible = false
        };
        Canvas.SetLeft(b, x - 14); Canvas.SetTop(b, y - 14);
        _extraVisuals.Add(b);
        _canvas.Children.Add(b);
    }

    private void AddSpotlight(double x, double y, double w, double h)
    {
        AddRect(0, 0, ActualWidth, ActualHeight, Colors.Black, 0, 0.32);
        var e = new Ellipse
        {
            Width = Math.Max(8, w), Height = Math.Max(8, h),
            Fill = Brushes.Transparent,
            Stroke = new SolidColorBrush(Color.FromArgb(230, 255, 255, 255)),
            StrokeThickness = 3,
            IsHitTestVisible = false
        };
        Canvas.SetLeft(e, x); Canvas.SetTop(e, y);
        _extraVisuals.Add(e);
        _canvas.Children.Add(e);
    }

    private static Color? ParseColor(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        try
        {
            var value = raw.Trim();
            if (value.StartsWith('#')) value = value[1..];
            if (value.Length == 6)
            {
                var r = Convert.ToByte(value[..2], 16);
                var g = Convert.ToByte(value.Substring(2, 2), 16);
                var b = Convert.ToByte(value.Substring(4, 2), 16);
                return Color.FromRgb(r, g, b);
            }
            return (Color)ColorConverter.ConvertFromString(raw);
        }
        catch { return null; }
    }

    private void CancelTimers()
    {
        _fadeTimer?.Stop(); _fadeTimer = null;
        _clearTimer?.Stop(); _clearTimer = null;
        Opacity = 1;
    }

    public void ScheduleFade()
    {
        CancelTimers();
        var s = _services.Settings;
        if (s.AnnotationAutoClearSeconds > 0)
        {
            _clearTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(s.AnnotationAutoClearSeconds) };
            _clearTimer.Tick += (_, _) =>
            {
                _clearTimer?.Stop();
                if (!_interactive) ClearVisuals();
            };
            _clearTimer.Start();
        }
        if (s.AnnotationAutoFadeSeconds > 0)
        {
            _fadeTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(s.AnnotationAutoFadeSeconds) };
            _fadeTimer.Tick += (_, _) =>
            {
                _fadeTimer?.Stop();
                if (_interactive) return;
                var anim = new DoubleAnimation(Opacity, 0, TimeSpan.FromMilliseconds(600));
                anim.Completed += (_, _) => { if (!_interactive) ClearVisuals(); Opacity = 1; };
                BeginAnimation(OpacityProperty, anim);
            };
            _fadeTimer.Start();
        }
    }

    /// <summary>画布上所有可见内容序列化为 Ink 素材（JSON）。</summary>
    private string SerializeInk()
    {
        var data = new
        {
            version = 1,
            width = ActualWidth,
            height = ActualHeight,
            created_at = DateTimeOffset.UtcNow,
            strokes = _strokes.Select(s => new
            {
                kind = s.Kind,
                color = $"#{s.Color.R:X2}{s.Color.G:X2}{s.Color.B:X2}",
                width = s.Width,
                highlighter = s.Highlighter,
                text = s.Text,
                points = s.Points.Select(p => new[] { p.X, p.Y })
            })
        };
        return JsonSerializer.Serialize(data, new JsonSerializerOptions { WriteIndented = true });
    }

    private void SaveToInk()
    {
        try
        {
            var name = "ink-" + DateTime.Now.ToString("yyyyMMdd-HHmmss");
            _services.Workspace.SaveInk(name, SerializeInk());
            _hint.Text = $"已保存到 Ink 素材库：{name} · Esc 退出标注层";
        }
        catch (Exception ex)
        {
            _hint.Text = "保存失败：" + ex.Message;
        }
    }
}
