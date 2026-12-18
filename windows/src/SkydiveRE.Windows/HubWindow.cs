using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using SkydiveRE.Core;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

/// <summary>启动器与功能面板：启动器、历史/断点、笔记、反馈、连接日志、权限与状态。</summary>
public sealed class HubWindow : Window
{
    private readonly AppServices _services;
    private readonly MainWindow _main;
    private readonly ContentControl _body = new();
    private readonly StackPanel _nav = new();
    private string _view = "launcher";
    private NoteRecord? _selectedNote;

    public HubWindow(AppServices services, MainWindow main)
    {
        _services = services;
        _main = main;
        Title = "SkydiveRE 面板";
        Width = 900;
        Height = 680;
        MinWidth = 600;
        MinHeight = 460;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Ui.B(Ui.C);
        Foreground = Ui.B(Ui.Text);
        FontFamily = Ui.Font;
        UseLayoutRounding = true;

        var root = new DockPanel();
        var header = new Border
        {
            Background = Ui.B(Ui.C2),
            BorderBrush = Ui.B(Ui.LineColor),
            BorderThickness = new Thickness(0, 0, 0, 1),
            Padding = new Thickness(18, 12, 18, 10),
            Child = Ui.VStack(Ui.T("控制面板", 18, FontWeights.SemiBold), Ui.T("启动器、历史断点、笔记、反馈、连接日志与系统状态", 12, color: Ui.Sub))
        };
        DockPanel.SetDock(header, Dock.Top);
        root.Children.Add(header);

        var navHost = new Border
        {
            Width = 168,
            Background = Ui.B(Ui.C2),
            BorderBrush = Ui.B(Ui.LineColor),
            BorderThickness = new Thickness(0, 0, 1, 0),
            Padding = new Thickness(10, 12, 10, 12),
            Child = _nav
        };
        DockPanel.SetDock(navHost, Dock.Left);
        root.Children.Add(navHost);
        root.Children.Add(new Border { Padding = new Thickness(16, 12, 12, 12), Child = _body });
        Content = root;

        AddNav("launcher", "启动器");
        AddNav("history", "历史与断点");
        AddNav("notes", "笔记");
        AddNav("feedback", "发送反馈");
        AddNav("logs", "连接日志");
        AddNav("permissions", "权限与状态");
        ShowView("launcher");
    }

    private void AddNav(string key, string title)
    {
        var b = new Button
        {
            Content = title,
            FontFamily = Ui.Font,
            FontSize = 13,
            Foreground = Ui.B(Ui.Text),
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(12, 9, 12, 9),
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Cursor = System.Windows.Input.Cursors.Hand,
            Margin = new Thickness(0, 2, 0, 2)
        };
        b.Click += (_, _) => ShowView(key);
        _nav.Children.Add(b);
    }

    private void ShowView(string key)
    {
        _view = key;
        _body.Content = key switch
        {
            "history" => BuildHistory(),
            "notes" => BuildNotes(),
            "feedback" => BuildFeedback(),
            "logs" => BuildLogs(),
            "permissions" => BuildPermissions(),
            _ => BuildLauncher()
        };
    }

    private UIElement BuildLauncher()
    {
        var panel = new StackPanel();
        var grid = new WrapPanel();
        grid.Children.Add(ActionButton("打开输入胶囊", () => { _main.Show(); _main.Activate(); _main.Focus(); }));
        grid.Children.Add(ActionButton("设置", () => new SettingsWindow(_services).ShowDialog()));
        grid.Children.Add(ActionButton("桌面标注", () => { _main.Show(); _main.Overlay.ToggleAnnotation(); }));
        grid.Children.Add(ActionButton(_services.Recorder.IsRecording ? "停止录制" : "开始录制", () =>
        {
            if (_services.Recorder.IsRecording) _ = _services.StopRecordingAsync();
            else _services.StartRecording();
            ShowView("launcher");
        }));
        grid.Children.Add(ActionButton("恢复最近未完成断点", () => ResumeLatest()));
        grid.Children.Add(ActionButton("权限与新手引导", () => new PermissionsWindow(_services).ShowDialog()));
        grid.Children.Add(ActionButton("朗读测试", () => _services.Voice.SpeakNotification("语音输出正常，这是一条测试朗读。")));
        grid.Children.Add(ActionButton("打开笔记目录", () => OpenPath(_services.Workspace.NotesDirectory)));
        grid.Children.Add(ActionButton("打开 Ink 素材库", () => OpenPath(AppPaths.InkDir)));
        grid.Children.Add(ActionButton("打开录制目录", () => OpenPath(_services.Settings.EffectiveRecordingsDirectory)));
        grid.Children.Add(ActionButton("打开配置目录", () => OpenPath(AppPaths.RoamingRoot)));
        grid.Children.Add(ActionButton("停止朗读", () => _services.Voice.StopSpeaking()));
        grid.Children.Add(ActionButton("紧急停止", () => _services.EmergencyStop()));
        panel.Children.Add(Ui.Section("快捷操作", "也可以按全局启动器快捷键唤出此面板（默认 Ctrl+Alt+Space）。", grid));
        var latest = _services.Checkpoints.All().Take(5).ToList();
        var list = new StackPanel();
        if (latest.Count == 0) list.Children.Add(Ui.T("暂无断点。", 12.5, color: Ui.Sub));
        foreach (var cp in latest)
        {
            var row = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
            var text = Ui.T($"[{Ui.StatusDisplay(cp.Status)}] {Shorten(cp.Prompt, 52)} · 第 {cp.Step} 步 · {cp.UpdatedAt.ToLocalTime():MM-dd HH:mm}", 12.5, wrap: true);
            DockPanel.SetDock(text, Dock.Left);
            row.Children.Add(text);
            if (cp.Status is TaskCheckpoint.StatusPaused or TaskCheckpoint.StatusInterrupted or TaskCheckpoint.StatusMaxSteps or TaskCheckpoint.StatusFailed)
            {
                var btn = Ui.Btn("恢复", () => { _main.Show(); _main.Activate(); _ = _main.ResumeCheckpointAsync(cp); }, primary: true);
                btn.HorizontalAlignment = HorizontalAlignment.Right;
                row.Children.Add(btn);
            }
            list.Children.Add(row);
        }
        panel.Children.Add(Ui.Section("最近断点", "每步自动保存；暂停/中断后可以继续执行。", list));
        return new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private void ResumeLatest()
    {
        var cp = _services.Checkpoints.All().FirstOrDefault(c => c.Status is TaskCheckpoint.StatusPaused or TaskCheckpoint.StatusInterrupted or TaskCheckpoint.StatusMaxSteps or TaskCheckpoint.StatusFailed);
        if (cp is null)
        {
            MessageBox.Show(this, "没有可恢复的未完成断点。", "SkydiveRE", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        _main.Show();
        _main.Activate();
        _ = _main.ResumeCheckpointAsync(cp);
    }

    private Button ActionButton(string text, System.Action click)
    {
        var b = Ui.Btn(text, click);
        b.Margin = new Thickness(0, 0, 8, 8);
        b.Padding = new Thickness(14, 9, 14, 9);
        return b;
    }

    private UIElement BuildHistory()
    {
        var panel = new StackPanel();
        var checkpoints = _services.Checkpoints.All().Take(50).ToList();
        var cpPanel = new StackPanel();
        if (checkpoints.Count == 0) cpPanel.Children.Add(Ui.T("暂无断点记录。", 12.5, color: Ui.Sub));
        foreach (var cp in checkpoints)
        {
            var card = new DockPanel { Margin = new Thickness(0, 4, 0, 4) };
            var info = Ui.VStack(
                Ui.T($"[{Ui.StatusDisplay(cp.Status)}] {Shorten(cp.Prompt, 80)}", 13, FontWeights.Medium, wrap: true),
                Ui.T($"任务 ID：{cp.TaskID} · 第 {cp.Step} 步 / 共 {(TaskStepBudget.IsUnlimited(cp.TotalSteps) ? "不限" : cp.TotalSteps.ToString())} · {(cp.DryRun ? "演练" : "真实执行")} · {cp.UpdatedAt.ToLocalTime():yyyy-MM-dd HH:mm:ss}", 11.5, color: Ui.Sub, wrap: true));
            DockPanel.SetDock(info, Dock.Left);
            card.Children.Add(info);
            if (cp.Status is not (TaskCheckpoint.StatusCompleted or TaskCheckpoint.StatusStopped))
            {
                var b = Ui.Btn("恢复", () => { _main.Show(); _main.Activate(); _ = _main.ResumeCheckpointAsync(cp); }, primary: true);
                b.HorizontalAlignment = HorizontalAlignment.Right;
                card.Children.Add(b);
            }
            cpPanel.Children.Add(Ui.Card(card, new Thickness(10), 10));
        }
        panel.Children.Add(Ui.Section("任务断点", "断点最多保留 200 条，包含多轮上下文与已执行步骤。", cpPanel));

        var tasks = _services.Workspace.Tasks.Take(50).ToList();
        var taskPanel = new StackPanel();
        if (tasks.Count == 0) taskPanel.Children.Add(Ui.T("暂无任务历史。", 12.5, color: Ui.Sub));
        foreach (var t in tasks)
        {
            taskPanel.Children.Add(Ui.Card(Ui.VStack(
                Ui.T($"[{Ui.StatusDisplay(t.Status)}] {Shorten(t.Task, 90)}", 13, FontWeights.Medium, wrap: true),
                Ui.T($"{(t.DryRun ? "演练" : "真实执行")} · 步数 {t.Steps}/{(TaskStepBudget.IsUnlimited(t.MaxSteps) ? "不限" : t.MaxSteps.ToString())} · {t.UpdatedAt.ToLocalTime():yyyy-MM-dd HH:mm}" + (string.IsNullOrWhiteSpace(t.Summary) ? "" : " · " + Shorten(t.Summary, 80)), 11.5, color: Ui.Sub, wrap: true)),
                new Thickness(10), 10));
        }
        taskPanel.Children.Add(Ui.Row(Ui.Btn("清空任务历史", () => { _services.Workspace.ClearTasks(); ShowView("history"); }, danger: true)));
        panel.Children.Add(Ui.Section("任务历史", "最近 50 条本地记录；不包含 API Key。", taskPanel));
        return new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private UIElement BuildNotes()
    {
        var notes = _services.Workspace.Notes.ToList();
        if (_selectedNote is not null) _selectedNote = notes.FirstOrDefault(n => n.ID == _selectedNote.ID);
        var root = new Grid();
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(260) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var left = new DockPanel();
        var list = new ListBox
        {
            Background = Ui.B(Ui.C2),
            Foreground = Ui.B(Ui.Text),
            BorderBrush = Ui.B(Ui.LineColor),
            FontFamily = Ui.Font,
            FontSize = 13
        };
        foreach (var n in notes)
        {
            var item = new ListBoxItem { Content = (n.IncludeInContext ? "★ " : "") + n.Title + " · " + n.UpdatedAt.ToLocalTime().ToString("MM-dd HH:mm"), Tag = n.ID, Foreground = Ui.B(Ui.Text), Background = Ui.B(Ui.C2), Padding = new Thickness(8, 6, 8, 6) };
            list.Items.Add(item);
            if (_selectedNote is not null && n.ID == _selectedNote.ID) list.SelectedItem = item;
        }
        list.SelectionChanged += (_, _) =>
        {
            if (list.SelectedItem is ListBoxItem li && li.Tag is Guid id)
            {
                _selectedNote = _services.Workspace.Note(id);
                ShowView("notes");
            }
        };
        var newBtn = Ui.Btn("+ 新建笔记", () => { _selectedNote = _services.Workspace.CreateNote("新笔记", ""); ShowView("notes"); }, primary: true);
        DockPanel.SetDock(newBtn, Dock.Top);
        left.Children.Add(newBtn);
        left.Children.Add(list);
        Grid.SetColumn(left, 0);
        root.Children.Add(left);

        NoteRecord? current = _selectedNote;
        var titleBox = Ui.Input(current?.Title ?? "");
        var bodyBox = Ui.Input(current?.Body ?? "", multiline: true, height: 280);
        var include = Ui.Check("注入到模型笔记上下文", current?.IncludeInContext ?? false);
        var status = Ui.T(current is null ? "选择左侧笔记，或新建一条。" : $"文件：{current.FileName ?? "（尚未保存文件名）"} · 更新于 {current.UpdatedAt.ToLocalTime():yyyy-MM-dd HH:mm:ss}", 12, color: Ui.Sub, wrap: true);
        var right = new StackPanel { Margin = new Thickness(14, 0, 0, 0) };
        right.Children.Add(Ui.Field("标题", titleBox));
        right.Children.Add(Ui.Field("正文（Markdown）", bodyBox));
        right.Children.Add(include);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 8) };
        buttons.Children.Add(Ui.Btn("保存", () =>
        {
            try
            {
                if (current is null)
                {
                    current = _services.Workspace.CreateNote(titleBox.Text.Trim(), bodyBox.Text, includeInContext: include.IsChecked == true);
                    _selectedNote = current;
                }
                else
                {
                    _selectedNote = _services.Workspace.UpdateNote(current.ID, title: titleBox.Text.Trim(), body: bodyBox.Text, includeInContext: include.IsChecked == true);
                }
                ShowView("notes");
            }
            catch (Exception ex) { status.Text = "保存失败：" + ex.Message; }
        }, primary: true));
        buttons.Children.Add(Ui.Btn("追加内容", () =>
        {
            if (current is null) return;
            _selectedNote = _services.Workspace.AppendNote(current.ID, "\n" + bodyBox.Text);
            ShowView("notes");
        }, ghost: true));
        buttons.Children.Add(Ui.Btn("删除", () =>
        {
            if (current is null) return;
            if (MessageBox.Show(this, "确认删除这条笔记？", "SkydiveRE", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
            _services.Workspace.DeleteNote(current.ID);
            _selectedNote = null;
            ShowView("notes");
        }, danger: true));
        right.Children.Add(buttons);
        right.Children.Add(status);
        Grid.SetColumn(right, 1);
        root.Children.Add(right);
        return new Border { Child = root, Padding = new Thickness(0, 4, 0, 4) };
    }

    private UIElement BuildFeedback()
    {
        var panel = new StackPanel();
        var box = Ui.Input("", multiline: true, height: 120);
        var list = new StackPanel();
        void Refresh()
        {
            list.Children.Clear();
            var items = _services.Workspace.Feedback.Take(30).ToList();
            if (items.Count == 0) list.Children.Add(Ui.T("还没有反馈记录。", 12.5, color: Ui.Sub));
            foreach (var f in items)
                list.Children.Add(Ui.Card(Ui.T($"{f.CreatedAt.ToLocalTime():yyyy-MM-dd HH:mm} · {f.Message}", 12.5, wrap: true), new Thickness(10), 10));
        }
        panel.Children.Add(Ui.Section("发送反馈", "反馈只保存在本机工作区，方便你整理问题；不会自动上传或包含 API Key。", Ui.VStack(
            box,
            new Border { Height = 6 },
            Ui.Btn("保存反馈", () => { if (box.Text.Trim().Length == 0) return; _services.Workspace.AddFeedback(box.Text.Trim()); box.Text = ""; Refresh(); }, primary: true))));
        Refresh();
        panel.Children.Add(Ui.Section("历史反馈", null, list));
        return new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private UIElement BuildLogs()
    {
        var panel = new StackPanel();
        var logPanel = new StackPanel();
        var logs = _services.Workspace.ReadConnectionLogs(200);
        if (logs.Count == 0) logPanel.Children.Add(Ui.T("暂无连接日志。", 12.5, color: Ui.Sub));
        foreach (var l in logs)
            logPanel.Children.Add(Ui.T($"{l.Timestamp.ToLocalTime():MM-dd HH:mm:ss} [{l.Kind}] {l.Message}", 12, color: Ui.Sub, wrap: true));
        var refresh = Ui.Btn("刷新", () => ShowView("logs"));
        panel.Children.Add(Ui.Section("连接与语音日志", "仅记录脱敏后的连接结果、重试与语音识别概要；Key 不会出现在这里。", Ui.VStack(refresh, new Border { Height = 8 }, logPanel)));
        var auditPanel = new StackPanel();
        var audit = _services.Workspace.Audit.Take(60).ToList();
        if (audit.Count == 0) auditPanel.Children.Add(Ui.T("暂无审计记录。", 12.5, color: Ui.Sub));
        foreach (var a in audit)
            auditPanel.Children.Add(Ui.T($"{a.Timestamp.ToLocalTime():MM-dd HH:mm:ss} [{a.Kind}] {a.Message}", 12, color: Ui.Sub, wrap: true));
        panel.Children.Add(Ui.Section("安全与任务审计", "记录阻断、允许一次、任务状态与语音跳过原因等摘要。", auditPanel));
        return new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private UIElement BuildPermissions()
    {
        var s = _services.Settings;
        var panel = new StackPanel();
        var status = new StackPanel();
        var captureStatus = _services.Capture.LastBackendStatus;
        status.Children.Add(Ui.T($"• 屏幕捕获：WGC 支持={(_services.Capture.WgcSupported ? "是" : "否")}，当前后端={(_services.Capture.UsingWgc ? "WGC 连续采集" : "GDI BitBlt 回退")}" +
                                 (string.IsNullOrWhiteSpace(captureStatus) ? "" : "（" + captureStatus + "）") +
                                 "；受保护内容/锁定桌面时自动回退 GDI，Windows 无 macOS 式屏幕录制授权弹窗", 12.5, wrap: true));
        status.Children.Add(Ui.T($"• 界面自动化（UI Automation）：{(s.AccessibilityContextEnabled ? "已开启，仅采集当前活动窗口控件文本" : "已关闭")}；Windows 无 macOS 辅助功能 TCC 授权，但以管理员身份运行的目标程序可能拒绝普通权限输入（UIPI）", 12.5, wrap: true));
        status.Children.Add(Ui.T($"• 麦克风：{(s.ASRMode is null or ASRMode.Off ? "语音识别关闭" : "在 Windows 设置 → 隐私和安全性 → 麦克风 中允许桌面应用访问")}；" + _services.Voice.DescribeSystemSpeechStatus(), 12.5, wrap: true));
        status.Children.Add(Ui.T("• 录制：优先 Media Foundation MP4（H.264/HEVC + AAC，按分辨率/帧率/码率/分段）；HEVC 缺失回退 H.264；MP4 初始化或封装失败明确回退 MJPEG AVI + WAV。" + (_services.Recorder.LastUsedMp4 ? "最近一次成功输出 MP4。" : "当前/最近未输出 MP4。") + (_services.Recorder.LastFallbackMessage is { Length: > 0 } fb ? fb : ""), 12.5, wrap: true));
        status.Children.Add(Ui.T($"• Windows Hello：{(s.UseWindowsHello ? "高风险确认框提供可选 Hello 验证（失败回退普通确认）" : "未启用，使用普通确认框")}；不绕过 UAC/安全桌面", 12.5, wrap: true));
        status.Children.Add(Ui.T($"• 输入监听与注入：使用低级钩子 + SendInput；系统不会弹出授权框，但部分安全软件可能提示", 12.5, wrap: true));
        status.Children.Add(Ui.T($"• 安全桌面 / UAC / 锁屏：检测到 Secure Desktop 或提升权限窗口时自动拒绝输入，绝不绕过", 12.5, wrap: true));
        status.Children.Add(Ui.T($"• 全局快捷键：启动器 {(_services.Hotkeys.LauncherRegistered ? "已注册" : "未注册")}，停止 {(_services.Hotkeys.StopRegistered ? "已注册" : "未注册")}；Ctrl+Shift 按住说话，双击 Esc 急停；冲突时会提示", 12.5, wrap: true));
        status.Children.Add(Ui.T($"• 开机启动：{(s.LaunchAtLogin ? "已启用（当前用户启动项）" : "未启用")}", 12.5, wrap: true));
        status.Children.Add(Ui.T($"• API Key：Windows DPAPI 当前用户加密保存；未配置时文字输入仍可用", 12.5, wrap: true));
        panel.Children.Add(Ui.Section("权限与能力状态", "Windows 没有 macOS 的 TCC/辅助功能授权体系；以下条目说明当前实现与系统限制。", status));
        var links = new WrapPanel();
        foreach (var (title, uri) in WindowsPermissionGuide.Links)
            links.Children.Add(ActionButton("打开" + title, () => OpenSettingsPage(uri)));
        links.Children.Add(ActionButton("查看新手引导", () => new PermissionsWindow(_services).ShowDialog()));
        panel.Children.Add(Ui.Section("系统设置入口", "这些按钮只打开 Windows 自带设置页，不修改系统策略、不绕过权限。", links));
        return new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private static void OpenSettingsPage(string uri)
    {
        try { Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true }); } catch { }
    }

    private void OpenPath(string path)
    {
        try
        {
            System.IO.Directory.CreateDirectory(path);
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{path}\"") { UseShellExecute = true });
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, "无法打开目录：" + ex.Message, "SkydiveRE", MessageBoxButton.OK, MessageBoxImage.Information);
        }
    }

    private static string Shorten(string text, int max)
    {
        text = (text ?? "").Replace("\r", " ").Replace("\n", " ").Trim();
        return text.Length <= max ? text : text[..max] + "…";
    }
}
