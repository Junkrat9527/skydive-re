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
    private readonly System.Windows.Forms.ToolStripMenuItem _statusItem;
    private readonly System.Windows.Forms.ToolStripMenuItem _recordItem;
    private readonly System.Windows.Forms.ToolStripMenuItem _annotationItem;
    private readonly Action _exit;
    private bool _disposed;

    public TrayService(AppServices services, MainWindow main, Action exit)
    {
        _services = services;
        _main = main;
        _exit = exit;
        _menu = new System.Windows.Forms.ContextMenuStrip();
        _statusItem = new System.Windows.Forms.ToolStripMenuItem("状态：就绪") { Enabled = false };
        _menu.Items.Add(_statusItem);
        _menu.Items.Add(new System.Windows.Forms.ToolStripSeparator());
        Add("显示输入胶囊", () => ShowMain());
        Add("打开面板", () => Dispatcher(() => new HubWindow(_services, _main).Show()));
        Add("设置", () => Dispatcher(() => new SettingsWindow(_services).ShowDialog()));
        _annotationItem = Add("开始桌面标注", () => Dispatcher(() => { _main.Show(); _main.Overlay.ToggleAnnotation(); }));
        _recordItem = Add("开始录制", () => Dispatcher(() =>
        {
            if (_services.Recorder.IsRecording) _ = _services.StopRecordingAsync();
            else _services.StartRecording();
        }));
        Add("停止朗读 / 语音", () => Dispatcher(() =>
        {
            _services.Voice.StopSpeaking();
            _ = _services.Voice.StopPushToTalkAsync();
        }));
        Add("紧急停止当前任务", () => Dispatcher(() => _services.EmergencyStop()));
        Add("权限与说明", () => Dispatcher(() => new PermissionsWindow(_services, onboarding: false).ShowDialog()));
        Add("退出 SkydiveRE", () => Dispatcher(_exit));
        _menu.Opening += (_, _) => RefreshMenuState();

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

    private System.Windows.Forms.ToolStripMenuItem Add(string text, Action action)
    {
        var item = new System.Windows.Forms.ToolStripMenuItem(text, null, (_, _) => action());
        _menu.Items.Add(item);
        return item;
    }

    private void RefreshMenuState()
    {
        try
        {
            var status = _services.Recorder.IsRecording ? "录制中" : _services.Voice.IsListening ? "正在语音输入" : _services.Voice.IsSpeaking ? "正在朗读" : "就绪";
            _statusItem.Text = "状态：" + status + " · 采集后端：" + (_services.Capture.UsingWgc ? "WGC" : "GDI 回退");
            _recordItem.Text = _services.Recorder.IsRecording ? "停止录制" : "开始录制";
            _annotationItem.Text = _main.Overlay.IsInteractive ? "结束桌面标注" : "开始桌面标注";
        }
        catch { }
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
