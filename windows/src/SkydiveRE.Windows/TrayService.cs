using System.Windows;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

/// <summary>系统托盘图标与右键菜单（WinForms NotifyIcon，仅托盘用途）。</summary>
public sealed class TrayService : IDisposable
{
    private readonly AppServices _services;
    private readonly MainWindow _main;
    private readonly System.Windows.Forms.NotifyIcon _icon;
    private readonly System.Windows.Forms.ContextMenuStrip _menu;
    private readonly Action _exit;
    private bool _disposed;

    public TrayService(AppServices services, MainWindow main, Action exit)
    {
        _services = services;
        _main = main;
        _exit = exit;
        _menu = new System.Windows.Forms.ContextMenuStrip();
        Add("显示输入胶囊", () => ShowMain());
        Add("打开面板", () => Dispatcher(() => new HubWindow(_services, _main).Show()));
        Add("设置", () => Dispatcher(() => new SettingsWindow(_services).ShowDialog()));
        Add("切换桌面标注", () => Dispatcher(() => { _main.Show(); _main.Overlay.ToggleAnnotation(); }));
        Add("开始 / 停止录制", () => Dispatcher(() =>
        {
            if (_services.Recorder.IsRecording) _ = _services.StopRecordingAsync();
            else _services.StartRecording();
        }));
        Add("权限与说明", () => Dispatcher(() => new PermissionsWindow(_services, onboarding: false).ShowDialog()));
        Add("退出 SkydiveRE", () => Dispatcher(_exit));

        System.Drawing.Icon icon;
        try
        {
            var path = Environment.ProcessPath;
            icon = !string.IsNullOrEmpty(path) ? System.Drawing.Icon.ExtractAssociatedIcon(path) ?? System.Drawing.SystemIcons.Application : System.Drawing.SystemIcons.Application;
        }
        catch { icon = System.Drawing.SystemIcons.Application; }
        _icon = new System.Windows.Forms.NotifyIcon
        {
            Icon = icon,
            Text = "SkydiveRE",
            Visible = true,
            ContextMenuStrip = _menu
        };
        _icon.DoubleClick += (_, _) => ShowMain();
        _icon.MouseClick += (_, e) =>
        {
            if (e.Button == System.Windows.Forms.MouseButtons.Left) ShowMain();
        };
    }

    private void Add(string text, Action action)
    {
        _menu.Items.Add(new System.Windows.Forms.ToolStripMenuItem(text, null, (_, _) => action()));
    }

    private void Dispatcher(Action action)
    {
        Application.Current?.Dispatcher.BeginInvoke(action);
    }

    private void ShowMain()
    {
        Dispatcher(() =>
        {
            if (!_main.IsVisible) _main.Show();
            if (_main.WindowState == WindowState.Minimized) _main.WindowState = WindowState.Normal;
            _main.Activate();
            _main.Focus();
        });
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        try { _icon.Visible = false; } catch { }
        try { _icon.Dispose(); } catch { }
        try { _menu.Dispose(); } catch { }
    }
}
