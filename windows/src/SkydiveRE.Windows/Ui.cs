using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using SkydiveRE.Core;

namespace SkydiveRE.Windows;

/// <summary>统一深色现代风格与控件工厂，避免依赖外部样式库。</summary>
public static class Ui
{
    public static readonly Color C = Color.FromRgb(0x10, 0x16, 0x24);
    public static readonly Color C2 = Color.FromRgb(0x18, 0x21, 0x33);
    public static readonly Color C3 = Color.FromRgb(0x21, 0x2C, 0x42);
    public static readonly Color LineColor = Color.FromRgb(0x31, 0x3E, 0x5C);
    public static readonly Color Text = Color.FromRgb(0xEC, 0xF2, 0xFF);
    public static readonly Color Sub = Color.FromRgb(0x9B, 0xA9, 0xCA);
    public static readonly Color Accent = Color.FromRgb(0x55, 0xA9, 0xFF);
    public static readonly Color AccentDark = Color.FromRgb(0x2E, 0x7B, 0xD8);
    public static readonly Color Green = Color.FromRgb(0x3A, 0xD3, 0x8A);
    public static readonly Color Orange = Color.FromRgb(0xFF, 0xB4, 0x3A);
    public static readonly Color Red = Color.FromRgb(0xFF, 0x62, 0x74);
    public static readonly FontFamily Font = new("Microsoft YaHei UI, Segoe UI, Arial");

    public static SolidColorBrush B(Color c) => new(c);
    public static SolidColorBrush B(string hex) => new((Color)ColorConverter.ConvertFromString(hex));

    public static TextBlock T(string text, double size = 13, FontWeight? weight = null, Color? color = null, bool wrap = false)
    {
        return new TextBlock
        {
            Text = text,
            FontSize = size,
            FontFamily = Font,
            FontWeight = weight ?? FontWeights.Normal,
            Foreground = B(color ?? Text),
            TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            VerticalAlignment = VerticalAlignment.Center
        };
    }

    public static Border Card(UIElement child, Thickness? padding = null, double radius = 14, Color? bg = null)
    {
        return new Border
        {
            Background = B(bg ?? C2),
            BorderBrush = B(LineColor),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(radius),
            Padding = padding ?? new Thickness(14),
            Child = child
        };
    }

    public static Button Btn(string text, System.Action click, bool primary = false, bool danger = false, bool ghost = false, double minWidth = 0)
    {
        var b = new Button
        {
            Content = text,
            FontFamily = Font,
            FontSize = 13,
            FontWeight = primary ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = B(ghost ? Sub : Text),
            Background = B(danger ? Red : primary ? AccentDark : ghost ? Colors.Transparent : C3),
            BorderBrush = B(ghost ? LineColor : Colors.Transparent),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14, 7, 14, 7),
            Cursor = Cursors.Hand,
            MinWidth = minWidth,
            ToolTip = text
        };
        b.Click += (_, _) => click();
        return b;
    }

    public static TextBox Input(string initial = "", bool password = false, bool multiline = false, double height = 0, bool wrap = true)
    {
        var t = new TextBox
        {
            Text = initial,
            FontFamily = Font,
            FontSize = 13,
            Foreground = B(Text),
            Background = B(C),
            BorderBrush = B(LineColor),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 6, 8, 6),
            CaretBrush = B(Text),
            SelectionBrush = B(Accent),
            AcceptsReturn = multiline,
            TextWrapping = multiline && wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            VerticalContentAlignment = multiline ? VerticalAlignment.Top : VerticalAlignment.Center,
            Height = height > 0 ? height : double.NaN,
            MinHeight = multiline ? (height > 0 ? height : 80) : 32
        };
        return t;
    }

    public static PasswordBox Password(string initial = "")
    {
        return new PasswordBox
        {
            Password = initial,
            FontFamily = Font,
            FontSize = 13,
            Foreground = B(Text),
            Background = B(C),
            BorderBrush = B(LineColor),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 6, 8, 6),
            CaretBrush = B(Text),
            MinHeight = 32,
            VerticalContentAlignment = VerticalAlignment.Center
        };
    }

    public static CheckBox Check(string text, bool value, System.Action<bool>? changed = null)
    {
        var c = new CheckBox
        {
            Content = text,
            IsChecked = value,
            Foreground = B(Text),
            FontFamily = Font,
            FontSize = 13,
            Margin = new Thickness(0, 4, 12, 4),
            VerticalContentAlignment = VerticalAlignment.Center
        };
        if (changed is not null) c.Click += (_, _) => changed(c.IsChecked == true);
        return c;
    }

    public static ComboBox Combo<T>(IEnumerable<T> items, T selected, Func<T, string> label, System.Action<T>? changed = null)
    {
        var c = new ComboBox
        {
            FontFamily = Font,
            FontSize = 13,
            Foreground = B(Text),
            Background = B(C),
            BorderBrush = B(LineColor),
            MinHeight = 32,
            ItemContainerStyle = ComboItemStyle()
        };
        var list = items.ToList();
        foreach (var item in list) c.Items.Add(new ComboItem<T>(item, label(item)));
        c.SelectedIndex = Math.Max(0, list.FindIndex(x => EqualityComparer<T>.Default.Equals(x, selected)));
        if (changed is not null)
            c.SelectionChanged += (_, _) => { if (c.SelectedItem is ComboItem<T> ci) changed(ci.Value); };
        return c;
    }

    private sealed record ComboItem<T>(T Value, string Label) { public override string ToString() => Label; }

    private static Style ComboItemStyle()
    {
        var style = new Style(typeof(ComboBoxItem));
        style.Setters.Add(new Setter(Control.ForegroundProperty, B(Text)));
        style.Setters.Add(new Setter(Control.BackgroundProperty, B(C2)));
        style.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(8, 5, 8, 5)));
        return style;
    }

    public static StackPanel Row(params UIElement[] children)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 3, 0, 3) };
        foreach (var c in children) p.Children.Add(c);
        return p;
    }

    public static StackPanel VStack(params UIElement[] children)
    {
        var p = new StackPanel { Orientation = Orientation.Vertical };
        foreach (var c in children) p.Children.Add(c);
        return p;
    }

    public static Border Field(string label, UIElement control, string? hint = null)
    {
        var p = new StackPanel { Margin = new Thickness(0, 6, 0, 6) };
        p.Children.Add(T(label, 12.5, FontWeights.Medium, Sub));
        p.Children.Add(control);
        if (!string.IsNullOrWhiteSpace(hint)) p.Children.Add(T(hint!, 11.5, color: Sub, wrap: true));
        return new Border { Child = p, Margin = new Thickness(0, 0, 14, 4) };
    }

    public static Border Section(string title, string? subtitle, UIElement content)
    {
        var stack = new StackPanel();
        stack.Children.Add(T(title, 15, FontWeights.SemiBold, Text));
        if (!string.IsNullOrWhiteSpace(subtitle)) stack.Children.Add(T(subtitle!, 12, color: Sub, wrap: true));
        stack.Children.Add(new Border { Height = 6 });
        stack.Children.Add(content);
        return Card(stack, new Thickness(16), 14) is var card ? AddMargin(card) : card;
    }

    private static Border AddMargin(Border b)
    {
        b.Margin = new Thickness(0, 0, 0, 12);
        return b;
    }

    public static Window Window(string title, double width, double height, bool topmost = false)
    {
        return new Window
        {
            Title = title,
            Width = width,
            Height = height,
            MinWidth = Math.Min(width, 720),
            MinHeight = Math.Min(height, 520),
            Background = B(C),
            Foreground = B(Text),
            FontFamily = Font,
            WindowStartupLocation = WindowStartupLocation.CenterScreen,
            Topmost = topmost,
            UseLayoutRounding = true,
            SnapsToDevicePixels = true
        };
    }

    public static ScrollViewer Scroll(UIElement content)
    {
        return new ScrollViewer
        {
            Content = content,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Padding = new Thickness(16, 12, 10, 12),
            CanContentScroll = false
        };
    }

    public static string StatusDisplay(string status) => status switch
    {
        TaskCheckpoint.StatusRunning => "执行中",
        TaskCheckpoint.StatusPaused => "已暂停·已保存断点",
        TaskCheckpoint.StatusInterrupted => "已中断（可恢复）",
        TaskCheckpoint.StatusStopped => "已停止",
        TaskCheckpoint.StatusCompleted => "完成",
        TaskCheckpoint.StatusBlocked => "已阻断",
        TaskCheckpoint.StatusFailed => "错误",
        TaskCheckpoint.StatusMaxSteps => "达到最大步数",
        _ => status
    };
}
