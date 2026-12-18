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
using SkydiveRE.Windows.Native;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

/// <summary>
/// 桌面透明批注层：覆盖整个虚拟桌面（支持负坐标/多屏），默认鼠标穿透；画笔/荧光笔/橡皮、撤销重做、清空、
/// 保存到 Ink 素材库，以及模型协议里的箭头/文字/矩形/椭圆/高亮/路径/编号/聚光/变暗等标注指令。
/// 坐标使用物理像素 → 窗口 DIP 的按实际窗口矩形换算（混合 DPI 多屏为近似，详见文档）。
/// </summary>
public sealed class OverlayWindow : Window
{
    private const int GWL_EXSTYLE = -20;
    private const int WS_EX_TRANSPARENT = 0x20;
    private const int WS_EX_TOOLWINDOW = 0x80;
    private const int WS_EX_LAYERED = 0x80000;
    private const int WS_EX_NOACTIVATE = 0x08000000;
    private const uint SWP_NOACTIVATE = 0x0010;
    private static readonly IntPtr HWND_TOPMOST = new(-1);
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
        public double Opacity { get; init; } = 1.0;
    }

    private readonly AppServices _services;
    private readonly Canvas _canvas = new();
    private readonly Canvas _toolbar = new();
    private readonly List<Stroke> _strokes = new();
    private readonly Stack<Stroke> _redo = new();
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
        SourceInitialized += (_, _) =>
        {
            ApplyClickThrough(!_interactive);
            PositionOverVirtualDesktop();
        };
    }

    private void PositionOverVirtualDesktop()
    {
        try
        {
            var handle = new WindowInteropHelper(this).Handle;
            if (handle == IntPtr.Zero) return;
            var x = Win32.GetSystemMetrics(Win32.SM_XVIRTUALSCREEN);
            var y = Win32.GetSystemMetrics(Win32.SM_YVIRTUALSCREEN);
            var w = Math.Max(1, Win32.GetSystemMetrics(Win32.SM_CXVIRTUALSCREEN));
            var h = Math.Max(1, Win32.GetSystemMetrics(Win32.SM_CYVIRTUALSCREEN));
            Win32.SetWindowPos(handle, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE);
        }
        catch { }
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
        PositionOverVirtualDesktop();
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
            ScheduleFade();
        }
    }

    private void EraseAt(Point p)
    {
        var radius = 12.0;
        var removed = false;
        for (var i = _strokes.Count - 1; i >= 0; i--)
        {
            if (StrokeHit(_strokes[i], p, radius))
            {
                _strokes.RemoveAt(i);
                removed = true;
            }
        }
        if (removed) Rebuild();
    }

    private static bool StrokeHit(Stroke s, Point p, double radius)
    {
        if (s.Kind is "rect" or "ellipse" or "highlight" or "spotlight" or "dim" && s.Points.Count >= 2)
        {
            var r = new Rect(s.Points[0], s.Points[1]);
            r.Inflate(radius, radius);
            return r.Contains(p);
        }
        if (s.Kind == "badge" && s.Points.Count >= 1)
            return (s.Points[0] - p).Length <= 18 + radius;
        if (s.Kind == "text" && s.Points.Count >= 1)
        {
            var origin = s.Points[0];
            var estimated = new Rect(origin.X, origin.Y, Math.Max(60, (s.Text?.Length ?? 1) * Math.Max(12, s.Width * 6)), Math.Max(20, s.Width * 6 * 1.4));
            return estimated.Contains(p);
        }
        return s.Points.Any(q => (q - p).Length <= radius);
    }

    private void PushUndoSnapshot()
    {
        if (_strokes.Count > 0)
        {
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
        _invertTint = false;
        Rebuild();
    }

    private void Rebuild()
    {
        _canvas.Children.Clear();
        if (_invertTint || _strokes.Any(s => s.Kind == "dim"))
            _canvas.Children.Add(new Rectangle { Width = ActualWidth, Height = ActualHeight, Fill = new SolidColorBrush(Color.FromArgb(_invertTint ? (byte)70 : (byte)90, 0, 0, 0)), IsHitTestVisible = false });
        foreach (var s in _strokes) AddStrokeVisual(s);
        _canvas.Children.Add(_toolbar);
    }

    private void AddStrokeVisual(Stroke s)
    {
        switch (s.Kind)
        {
            case "text":
                if (s.Text is null || s.Points.Count == 0) return;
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
                Canvas.SetLeft(tb, s.Points[0].X);
                Canvas.SetTop(tb, s.Points[0].Y);
                _canvas.Children.Add(tb);
                return;
            case "rect":
            case "ellipse":
            case "highlight":
            case "spotlight":
                if (s.Points.Count < 2) return;
                var a = s.Points[0];
                var b = s.Points[1];
                var left = Math.Min(a.X, b.X);
                var top = Math.Min(a.Y, b.Y);
                var w = Math.Max(1, Math.Abs(b.X - a.X));
                var h = Math.Max(1, Math.Abs(b.Y - a.Y));
                if (s.Kind == "spotlight")
                {
                    var ring = new Ellipse
                    {
                        Width = w, Height = h,
                        Fill = Brushes.Transparent,
                        Stroke = new SolidColorBrush(Color.FromArgb(230, 255, 255, 255)),
                        StrokeThickness = 3,
                        IsHitTestVisible = false
                    };
                    Canvas.SetLeft(ring, left); Canvas.SetTop(ring, top);
                    _canvas.Children.Add(ring);
                    return;
                }
                if (s.Kind == "ellipse")
                {
                    var ellipse = new Ellipse
                    {
                        Width = w, Height = h,
                        Stroke = new SolidColorBrush(s.Color),
                        StrokeThickness = Math.Max(1, s.Width),
                        Fill = s.Filled ? new SolidColorBrush(Color.FromArgb(60, s.Color.R, s.Color.G, s.Color.B)) : null,
                        IsHitTestVisible = false
                    };
                    Canvas.SetLeft(ellipse, left); Canvas.SetTop(ellipse, top);
                    _canvas.Children.Add(ellipse);
                    return;
                }
                var rect = new Rectangle
                {
                    Width = w, Height = h,
                    Stroke = new SolidColorBrush(s.Color),
                    StrokeThickness = Math.Max(1, s.Width),
                    Fill = s.Kind == "highlight"
                        ? new SolidColorBrush(Color.FromArgb(89, s.Color.R, s.Color.G, s.Color.B))
                        : null,
                    RadiusX = s.Kind == "highlight" ? 6 : 0,
                    RadiusY = s.Kind == "highlight" ? 6 : 0,
                    IsHitTestVisible = false
                };
                Canvas.SetLeft(rect, left); Canvas.SetTop(rect, top);
                _canvas.Children.Add(rect);
                return;
            case "badge":
                if (s.Points.Count < 1) return;
                var badge = new Border
                {
                    Width = 28, Height = 28, CornerRadius = new CornerRadius(14),
                    Background = new SolidColorBrush(s.Color),
                    Child = new TextBlock
                    {
                        Text = s.Text ?? "1",
                        Foreground = Brushes.Black,
                        FontWeight = FontWeights.Bold,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center
                    },
                    IsHitTestVisible = false
                };
                Canvas.SetLeft(badge, s.Points[0].X - 14);
                Canvas.SetTop(badge, s.Points[0].Y - 14);
                _canvas.Children.Add(badge);
                return;
            case "dim":
                return; // Rebuild 已画整屏暗层
        }
        if (s.Points.Count < 2) return;
        var line = new Polyline
        {
            Stroke = new SolidColorBrush(s.Color),
            StrokeThickness = s.Width,
            Opacity = s.Highlighter ? 0.35 : s.Opacity,
            Fill = s.Filled ? new SolidColorBrush(Color.FromArgb(60, s.Color.R, s.Color.G, s.Color.B)) : null,
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            IsHitTestVisible = false
        };
        foreach (var p in s.Points) line.Points.Add(p);
        _canvas.Children.Add(line);
        if (s.Kind == "arrow")
        {
            var from = s.Points[0];
            var to = s.Points[^1];
            var angle = Math.Atan2(to.Y - from.Y, to.X - from.X);
            var len = Math.Max(10, (s.Width + 2) * 3);
            var p1 = new Point(to.X - len * Math.Cos(angle - 0.45), to.Y - len * Math.Sin(angle - 0.45));
            var p2 = new Point(to.X - len * Math.Cos(angle + 0.45), to.Y - len * Math.Sin(angle + 0.45));
            var head = new Polygon { Fill = new SolidColorBrush(s.Color), IsHitTestVisible = false };
            head.Points.Add(to); head.Points.Add(p1); head.Points.Add(p2);
            _canvas.Children.Add(head);
        }
    }

    private (double OriginX, double OriginY, double ScaleX, double ScaleY) GetPhysicalToDipMapping()
    {
        var handle = new WindowInteropHelper(this).Handle;
        if (handle != IntPtr.Zero && Win32.GetWindowRect(handle, out var rect) &&
            rect.Right > rect.Left && rect.Bottom > rect.Top && ActualWidth > 0 && ActualHeight > 0)
        {
            // 物理像素/窗口 DIP；覆盖负坐标与不同 DPI 缩放
            return (rect.Left, rect.Top, (rect.Right - rect.Left) / ActualWidth, (rect.Bottom - rect.Top) / ActualHeight);
        }
        var bounds = _services.Capture.VirtualScreenBounds();
        var sx = ActualWidth > 0 ? ActualWidth / Math.Max(1, bounds.Width) : 1;
        var sy = ActualHeight > 0 ? ActualHeight / Math.Max(1, bounds.Height) : 1;
        return (bounds.X, bounds.Y, 1.0 / Math.Max(0.1, sx), 1.0 / Math.Max(0.1, sy));
    }

    /// <summary>执行模型协议中的桌面标注动作（坐标为物理屏幕像素）。</summary>
    public void ApplyAction(SkydiveRE.Core.Action action)
    {
        if (!IsVisible) Show();
        PositionOverVirtualDesktop();
        CancelTimers();
        var map = GetPhysicalToDipMapping();
        double X(double px) => (px - map.OriginX) / Math.Max(0.1, map.ScaleX);
        double Y(double py) => (py - map.OriginY) / Math.Max(0.1, map.ScaleY);
        double W(double px) => px / Math.Max(0.1, map.ScaleX);
        double H(double py) => py / Math.Max(0.1, map.ScaleY);
        var color = ParseColor(action.Color) ?? Ui.Accent;
        var width = Math.Max(1, action.LineWidth);
        switch (action.Kind)
        {
            case ActionKind.DrawArrow:
                _strokes.Add(new Stroke
                {
                    Color = color, Width = width, Kind = "arrow",
                    Points = { new Point(X(action.FromX), Y(action.FromY)), new Point(X(action.ToX), Y(action.ToY)) }
                });
                break;
            case ActionKind.DrawLine:
                _strokes.Add(new Stroke
                {
                    Color = color, Width = width, Kind = "line",
                    Points = { new Point(X(action.FromX), Y(action.FromY)), new Point(X(action.ToX), Y(action.ToY)) }
                });
                break;
            case ActionKind.DrawRect:
                _strokes.Add(new Stroke
                {
                    Color = color, Width = width, Kind = "rect",
                    Points = { new Point(X(action.X), Y(action.Y)), new Point(X(action.X) + W(action.Width), Y(action.Y) + H(action.Height)) }
                });
                break;
            case ActionKind.DrawEllipse:
                _strokes.Add(new Stroke
                {
                    Color = color, Width = width, Kind = "ellipse",
                    Points = { new Point(X(action.X), Y(action.Y)), new Point(X(action.X) + W(action.Width), Y(action.Y) + H(action.Height)) }
                });
                break;
            case ActionKind.DrawHighlight:
                _strokes.Add(new Stroke
                {
                    Color = Color.FromRgb(255, 255, 214), Width = 10, Kind = "highlight",
                    Points = { new Point(X(action.X), Y(action.Y)), new Point(X(action.X) + W(action.Width), Y(action.Y) + H(action.Height)) }
                });
                break;
            case ActionKind.DrawText:
                _strokes.Add(new Stroke
                {
                    Color = color, Width = Math.Max(2, action.Size / 6.0), Kind = "text", Text = action.Text ?? "",
                    Points = { new Point(X(action.X), Y(action.Y)) }
                });
                break;
            case ActionKind.DrawPath:
                if (action.Points is { Count: > 1 })
                    _strokes.Add(new Stroke
                    {
                        Color = color, Width = width, Kind = "path",
                        Points = action.Points.Select(p => new Point(X(p.X), Y(p.Y))).ToList()
                    });
                break;
            case ActionKind.DrawBadge:
                _strokes.Add(new Stroke
                {
                    Color = color, Width = 3, Kind = "badge", Text = (action.Number ?? action.Count).ToString(),
                    Points = { new Point(X(action.X), Y(action.Y)) }
                });
                break;
            case ActionKind.Spotlight:
                _strokes.Add(new Stroke
                {
                    Color = color, Width = 3, Kind = "spotlight",
                    Points = { new Point(X(action.X), Y(action.Y)), new Point(X(action.X) + W(action.Width), Y(action.Y) + H(action.Height)) }
                });
                break;
            case ActionKind.DimScreen:
                _strokes.Add(new Stroke
                {
                    Color = Colors.Black, Width = 0, Kind = "dim",
                    Points = { new Point(0, 0), new Point(ActualWidth, ActualHeight) }
                });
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
        _redo.Clear();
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
        if (int.TryParse(target, out _))
        {
            _strokes.RemoveAll(s => s.Kind == "badge" && s.Text == target);
            Rebuild();
            return;
        }
        _strokes.RemoveAll(s => s.Kind == "text" && (s.Text ?? "").Contains(target, StringComparison.Ordinal));
        Rebuild();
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
            version = 2,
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
