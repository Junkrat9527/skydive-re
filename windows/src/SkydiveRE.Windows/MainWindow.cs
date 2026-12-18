using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shell;
using SkydiveRE.Core;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

/// <summary>置顶输入胶囊主窗口：中文状态、回复区、步骤提示、发送/暂停/继续/停止、按住说话与快捷入口。</summary>
public sealed class MainWindow : Window
{
    private readonly AppServices _services;
    private readonly TextBox _input;
    private readonly TextBlock _statusText;
    private readonly Border _statusDot;
    private readonly Border _replyCard;
    private readonly TextBlock _replyText;
    private readonly TextBlock _stepText;
    private readonly ScrollViewer _replyScroll;
    private readonly Button _pauseButton;
    private readonly Button _stopButton;
    private readonly Button _recordButton;
    private readonly Button _micButton;
    private readonly TextBlock _hint;
    private readonly StringBuilder _assistant = new();
    private readonly List<string> _steps = new();
    private bool _running;
    private bool _paused;
    private bool _voiceOrigin;
    private CancellationTokenSource? _runCts;
    private TaskCheckpoint? _lastCheckpoint;
    private string _lastStatus = "";
    private bool _autoRecording;
    private HubWindow? _hub;
    private OverlayWindow? _overlay;

    public MainWindow(AppServices services)
    {
        _services = services;
        Title = "SkydiveRE";
        Width = 680;
        SizeToContent = SizeToContent.Height;
        MinWidth = 520;
        MinHeight = 120;
        MaxHeight = 720;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = services.Settings.RemoteAlwaysOnTop;
        ShowInTaskbar = true;
        ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.Manual;
        FontFamily = Ui.Font;
        UseLayoutRounding = true;

        _statusDot = new Border { Width = 9, Height = 9, CornerRadius = new CornerRadius(5), Background = Ui.B(Ui.Sub), VerticalAlignment = VerticalAlignment.Center };
        _statusText = Ui.T("就绪", 12.5, FontWeights.Medium, Ui.Sub);
        _micButton = Ui.Btn("按住说话", () => { }, ghost: true);
        _micButton.PreviewMouseLeftButtonDown += (_, _) => { _services.Voice.StartPushToTalk(); };
        _micButton.PreviewMouseLeftButtonUp += (_, _) => { _ = _services.Voice.StopPushToTalkAsync(); };
        _micButton.MouseLeave += (_, e) => { if (e.LeftButton == MouseButtonState.Pressed) _ = _services.Voice.StopPushToTalkAsync(); };
        var panelButton = Ui.Btn("面板", ShowHub, ghost: true);
        var settingsButton = Ui.Btn("设置", () => new SettingsWindow(_services).ShowDialog(), ghost: true);
        var overlayButton = Ui.Btn("标注", ToggleOverlay, ghost: true);
        _recordButton = Ui.Btn("录制", ToggleRecording, ghost: true);
        var hideButton = Ui.Btn("—", () => WindowState = WindowState.Minimized, ghost: true);

        var topBar = new Grid { Margin = new Thickness(0, 0, 0, 8), Background = Brushes.Transparent };
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var dragArea = new StackPanel { Orientation = Orientation.Horizontal, Background = Brushes.Transparent };
        dragArea.Children.Add(Ui.T("SkydiveRE", 15, FontWeights.SemiBold));
        dragArea.Children.Add(new Border { Width = 10 });
        dragArea.Children.Add(_statusDot);
        dragArea.Children.Add(new Border { Width = 6 });
        dragArea.Children.Add(_statusText);
        dragArea.MouseLeftButtonDown += (_, e) => { if (e.LeftButton == MouseButtonState.Pressed) { try { DragMove(); } catch { } } };
        Grid.SetColumn(dragArea, 0);
        topBar.Children.Add(dragArea);
        var actions = new StackPanel { Orientation = Orientation.Horizontal };
        actions.Children.Add(_recordButton);
        actions.Children.Add(overlayButton);
        actions.Children.Add(panelButton);
        actions.Children.Add(settingsButton);
        actions.Children.Add(hideButton);
        Grid.SetColumn(actions, 3);
        topBar.Children.Add(actions);

        _replyText = Ui.T("", 13, color: Ui.Text, wrap: true);
        _stepText = Ui.T("", 12, color: Ui.Sub, wrap: true);
        _stepText.Margin = new Thickness(0, 6, 0, 0);
        var replyPanel = new StackPanel();
        replyPanel.Children.Add(_replyText);
        replyPanel.Children.Add(_stepText);
        _replyScroll = new ScrollViewer
        {
            Content = replyPanel,
            MaxHeight = 250,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        _replyCard = Ui.Card(_replyScroll, new Thickness(12, 8, 12, 8), 12, Ui.C2);
        _replyCard.Margin = new Thickness(0, 0, 0, 8);
        _replyCard.Visibility = Visibility.Collapsed;

        _input = Ui.Input("", multiline: true, height: 58);
        _input.AcceptsTab = false;
        _input.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter && !Keyboard.Modifiers.HasFlag(ModifierKeys.Shift))
            {
                e.Handled = true;
                _ = SendOrSteerAsync();
            }
        };
        _input.Text = _services.Workspace.ComposerDraft;
        _input.TextChanged += (_, _) => { try { _services.Workspace.SaveComposerDraft(_input.Text); } catch { } };

        var sendButton = Ui.Btn("发送", () => _ = SendOrSteerAsync(), primary: true, minWidth: 72);
        _pauseButton = Ui.Btn("暂停", TogglePause, minWidth: 64);
        _stopButton = Ui.Btn("停止", StopTask, danger: true, minWidth: 64);
        _pauseButton.IsEnabled = false;
        _stopButton.IsEnabled = false;
        var composerRow = new Grid();
        composerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        composerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        composerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var left = new StackPanel { Orientation = Orientation.Vertical, Margin = new Thickness(0, 0, 8, 0) };
        left.Children.Add(_micButton);
        Grid.SetColumn(left, 0);
        composerRow.Children.Add(left);
        Grid.SetColumn(_input, 1);
        composerRow.Children.Add(_input);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Bottom };
        right.Children.Add(sendButton);
        right.Children.Add(_pauseButton);
        right.Children.Add(_stopButton);
        Grid.SetColumn(right, 2);
        composerRow.Children.Add(right);

        _hint = Ui.T("Enter 发送 · Shift+Enter 换行 · Ctrl+Shift 按住说话 · 双击 Esc 紧急停止", 11.5, color: Ui.Sub);
        _hint.Margin = new Thickness(0, 8, 0, 0);

        var stack = new StackPanel { Margin = new Thickness(14, 10, 14, 12) };
        stack.Children.Add(topBar);
        stack.Children.Add(_replyCard);
        stack.Children.Add(composerRow);
        stack.Children.Add(_hint);
        var outer = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(236, Ui.C.R, Ui.C.G, Ui.C.B)),
            BorderBrush = Ui.B(Ui.LineColor),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(18),
            Child = stack,
            Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 24, ShadowDepth = 4, Opacity = 0.35, Color = Colors.Black }
        };
        outer.MouseLeftButtonDown += (_, e) =>
        {
            if (e.OriginalSource is FrameworkElement fe && (fe == outer || fe == stack))
            {
                try { DragMove(); } catch { }
            }
        };
        Content = outer;

        Loaded += (_, _) => PositionComposer();
        _services.SettingsChanged += OnSettingsChanged;
        _services.PhysicalInputAutoPaused += () =>
        {
            if (_running)
            {
                _paused = true;
                _pauseButton.Content = "继续";
                SetStatus("已暂停·已保存断点", Ui.Orange);
                AppendStep("检测到真实键鼠输入，任务已自动暂停；点击“继续”恢复。");
            }
        };
        _services.EmergencyStopRequested += () => { if (_running) StopTask(); };
        _services.LauncherHotkeyPressed += () => Dispatcher.BeginInvoke(ShowHub);
        _services.StopHotkeyPressed += () => Dispatcher.BeginInvoke(() => { if (_running) StopTask(); });
        _services.CaptureError += msg => Dispatcher.BeginInvoke(() => AppendStep("截屏提示：" + msg));
        _services.RecorderStatus += msg => Dispatcher.BeginInvoke(() => { UpdateRecordButton(); _hint.Text = msg; });
        _services.Voice.ListeningChanged += listening => Dispatcher.BeginInvoke(() =>
        {
            _micButton.Content = listening ? "松开识别" : "按住说话";
            if (listening) SetStatus("正在听写…", Ui.Accent);
            else if (!_running) SetStatus("就绪", Ui.Sub);
        });
        _services.Voice.PartialTranscript += text => Dispatcher.BeginInvoke(() => { if (!_running) _input.Text = text; });
        _services.Voice.FinalTranscript += text => Dispatcher.BeginInvoke(() =>
        {
            _input.Text = text;
            _voiceOrigin = true;
            if (_services.Settings.AutoSendVoice && !_running) _ = SendOrSteerAsync(true);
        });
        _services.Voice.Error += msg => Dispatcher.BeginInvoke(() =>
        {
            SetStatus("语音识别不可用", Ui.Orange);
            AppendStep(msg);
            _hint.Text = msg;
        });
        _services.Voice.Info += msg => Dispatcher.BeginInvoke(() => _hint.Text = msg);
        _services.Platform.AnnotationRequested += action => Dispatcher.BeginInvoke(() => GetOverlay().ApplyAction(action));
        _services.Platform.OverlayCommandRequested += cmd => Dispatcher.BeginInvoke(() => GetOverlay().ApplyCommand(cmd));
        Closed += (_, _) => _services.SettingsChanged -= OnSettingsChanged;
    }

    private void OnSettingsChanged()
    {
        Topmost = _services.Settings.RemoteAlwaysOnTop;
        UpdateRecordButton();
    }

    private void PositionComposer()
    {
        var wa = SystemParameters.WorkArea;
        Left = wa.Left + Math.Max(0, (wa.Width - ActualWidth) / 2);
        Top = wa.Top + Math.Clamp(_services.Settings.ComposerTopOffset, 0, Math.Max(0, wa.Height - ActualHeight));
    }

    private OverlayWindow GetOverlay()
    {
        if (_overlay is null || !_overlay.IsLoaded)
        {
            _overlay = new OverlayWindow(_services);
            _overlay.Show();
        }
        return _overlay;
    }

    private void ToggleOverlay()
    {
        var overlay = GetOverlay();
        overlay.ToggleAnnotation();
    }

    private void ShowHub()
    {
        if (_hub is null || !_hub.IsLoaded)
        {
            _hub = new HubWindow(_services, this);
            _hub.Closed += (_, _) => _hub = null;
            _hub.Show();
        }
        else
        {
            _hub.Activate();
        }
    }

    public OverlayWindow Overlay => GetOverlay();

    private void ToggleRecording()
    {
        if (_services.Recorder.IsRecording)
        {
            _ = _services.StopRecordingAsync();
        }
        else
        {
            _services.StartRecording();
            _hint.Text = "录制中（优先 MP4 H.264/HEVC + AAC，失败回退 MJPEG AVI + WAV；停止后保存到 " + _services.Settings.EffectiveRecordingsDirectory + "）";
        }
        UpdateRecordButton();
    }

    private void UpdateRecordButton()
    {
        _recordButton.Content = _services.Recorder.IsRecording ? "停止录制" : "录制";
    }

    private void SetStatus(string text, Color color)
    {
        _lastStatus = text;
        _statusText.Text = text;
        _statusText.Foreground = Ui.B(color);
        _statusDot.Background = Ui.B(color);
    }

    private void ShowReplyPanel()
    {
        _replyCard.Visibility = Visibility.Visible;
    }

    private void AppendStep(string line)
    {
        if (string.IsNullOrWhiteSpace(line)) return;
        _steps.Add(line);
        if (_steps.Count > 80) _steps.RemoveAt(0);
        _stepText.Text = string.Join("\n", _steps);
        ShowReplyPanel();
        _replyScroll.ScrollToEnd();
    }

    private void AppendAssistant(string text)
    {
        if (string.IsNullOrEmpty(text)) return;
        _assistant.Append(text);
        if (_assistant.Length > 12000) _assistant.Remove(0, _assistant.Length - 12000);
        _replyText.Text = _assistant.ToString();
        ShowReplyPanel();
        _replyScroll.ScrollToEnd();
    }

    private async Task SendOrSteerAsync(bool fromVoice = false)
    {
        var text = _input.Text.Trim();
        if (text.Length == 0) return;
        if (_running)
        {
            _services.Engine.EnqueueSteering(text, fromVoice ? "voice" : "text");
            _input.Text = "";
            AppendStep(fromVoice ? "已加入语音补充指令（队列 FIFO）" : "已加入补充指令（队列 FIFO）");
            return;
        }
        _input.Text = "";
        await StartTaskAsync(new TaskRunRequest { Prompt = text, Origin = fromVoice || _voiceOrigin ? SpeechTaskOrigin.Voice : SpeechTaskOrigin.Text });
        _voiceOrigin = false;
    }

    public async Task StartTaskAsync(TaskRunRequest request)
    {
        if (_running) return;
        _running = true;
        _paused = false;
        _assistant.Clear();
        _steps.Clear();
        _replyText.Text = "";
        _stepText.Text = "";
        _replyCard.Visibility = Visibility.Collapsed;
        _pauseButton.IsEnabled = true;
        _stopButton.IsEnabled = true;
        _pauseButton.Content = "暂停";
        _services.NotifyTaskStarted();
        SetStatus("等待模型响应", Ui.Accent);
        if (_services.Settings.SaveTaskRecordings && !_services.Recorder.IsRecording)
        {
            _services.StartRecording();
            _autoRecording = true;
            UpdateRecordButton();
        }
        _runCts = new CancellationTokenSource();
        TaskRunResult? result = null;
        try
        {
            result = await _services.Engine.RunAsync(request, HandleEvent, _runCts.Token);
        }
        catch (Exception ex)
        {
            AppendStep("任务异常：" + AppConfig.SanitizeForLog(ex.Message, _services.Settings.ModelAPIKey));
            SetStatus("错误", Ui.Red);
        }
        finally
        {
            _runCts?.Dispose();
            _runCts = null;
            _running = false;
            _paused = false;
            _pauseButton.IsEnabled = false;
            _stopButton.IsEnabled = false;
            _pauseButton.Content = "暂停";
            _services.NotifyTaskEnded();
            if (_autoRecording && _services.Settings.RecordAfterTaskEnds && _services.Settings.RecordingTrailingSeconds > 0)
            {
                var trailing = _services.Settings.RecordingTrailingSeconds;
                _ = Task.Run(async () =>
                {
                    try { await Task.Delay(TimeSpan.FromSeconds(trailing)).ConfigureAwait(false); } catch { }
                    await _services.StopRecordingAsync().ConfigureAwait(false);
                    await Dispatcher.BeginInvoke(() => { UpdateRecordButton(); _autoRecording = false; });
                });
            }
            else if (_autoRecording)
            {
                await _services.StopRecordingAsync();
                _autoRecording = false;
                UpdateRecordButton();
            }
        }
        if (result is not null)
        {
            if (_paused)
            {
                SetStatus("已暂停·已保存断点", Ui.Orange);
            }
            else
            {
                var color = result.Status switch
                {
                    TaskCheckpoint.StatusCompleted => Ui.Green,
                    TaskCheckpoint.StatusBlocked => Ui.Orange,
                    TaskCheckpoint.StatusFailed => Ui.Red,
                    TaskCheckpoint.StatusPaused => Ui.Orange,
                    _ => Ui.Sub
                };
                SetStatus(Ui.StatusDisplay(result.Status), color);
                if (!string.IsNullOrWhiteSpace(result.FinalMessage))
                    AppendStep((result.Status == TaskCheckpoint.StatusCompleted ? "完成：" : "结果：") + result.FinalMessage);
                if (result.Status == TaskCheckpoint.StatusPaused)
                {
                    _paused = true;
                    _pauseButton.IsEnabled = true;
                    _pauseButton.Content = "继续";
                    _stopButton.IsEnabled = true;
                }
            }
            try
            {
                var origin = request.Origin == SpeechTaskOrigin.Voice || request.Resume?.TaskOrigin == "voice"
                    ? SpeechTaskOrigin.Voice : SpeechTaskOrigin.Text;
                _services.Voice.SpeakTaskResult(result.Status, result.FinalMessage, origin);
            }
            catch { }
        }
    }

    private void HandleEvent(TaskRunEvent ev)
    {
        Dispatcher.BeginInvoke(() =>
        {
            switch (ev.Kind)
            {
                case TaskRunEventKind.Status:
                    if (ev.Status == TaskCheckpoint.StatusPaused)
                    {
                        _paused = true;
                        _pauseButton.Content = "继续";
                        SetStatus("已暂停·已保存断点", Ui.Orange);
                    }
                    else if (!_paused)
                    {
                        var text = string.IsNullOrWhiteSpace(ev.Message) ? "执行中" : ev.Message!;
                        SetStatus(text == "生成中" ? "生成中" : text, text == "等待模型响应" ? Ui.Accent : text == "生成中" ? Ui.Accent : Ui.Green);
                    }
                    break;
                case TaskRunEventKind.ContentDelta:
                    AppendAssistant(ev.Message ?? "");
                    if (!_paused) SetStatus("生成中", Ui.Accent);
                    break;
                case TaskRunEventKind.ActionStarted:
                    if (!_paused) SetStatus("执行中", Ui.Green);
                    AppendStep("▶ " + (ev.Message ?? ev.Action?.Summary ?? "执行动作"));
                    break;
                case TaskRunEventKind.ActionFinished:
                    AppendStep("✓ " + (ev.Action?.Summary ?? "动作") + (string.IsNullOrWhiteSpace(ev.Message) ? "" : " → " + ev.Message));
                    break;
                case TaskRunEventKind.ActionBlocked:
                    AppendStep("⛔ 已阻断：" + ev.Message);
                    break;
                case TaskRunEventKind.WaitingForApproval:
                    SetStatus("等待用户确认", Ui.Orange);
                    AppendStep("安全确认：" + ev.Action?.Summary + "（" + ev.Message + "）");
                    break;
                case TaskRunEventKind.Retry:
                    AppendStep("↻ " + ev.Message);
                    break;
                case TaskRunEventKind.Checkpoint:
                    _lastCheckpoint = ev.Checkpoint;
                    break;
                case TaskRunEventKind.SteeringInjected:
                    AppendStep("↪ 已注入补充指令：" + ev.Message);
                    break;
                case TaskRunEventKind.Error:
                    SetStatus("错误", Ui.Red);
                    AppendStep("错误：" + ev.Message);
                    break;
                case TaskRunEventKind.Done:
                    if (ev.Status == TaskCheckpoint.StatusPaused)
                    {
                        _paused = true;
                        _pauseButton.Content = "继续";
                        SetStatus("已暂停·已保存断点", Ui.Orange);
                    }
                    else
                    {
                        var color = ev.Status == TaskCheckpoint.StatusCompleted ? Ui.Green : ev.Status == TaskCheckpoint.StatusFailed ? Ui.Red : Ui.Orange;
                        SetStatus(Ui.StatusDisplay(ev.Status ?? ""), color);
                    }
                    break;
            }
        });
    }

    private void TogglePause()
    {
        if (!_running) return;
        if (_paused)
        {
            _paused = false;
            _services.Engine.Resume();
            _pauseButton.Content = "暂停";
            SetStatus("执行中", Ui.Green);
            return;
        }
        _services.Engine.Pause();
        _pauseButton.Content = "继续";
        _pauseButton.IsEnabled = true;
        SetStatus("正在暂停…", Ui.Orange);
    }

    private void StopTask()
    {
        if (!_running && _runCts is null)
        {
            _services.Engine.Cancel();
            _paused = false;
            SetStatus("已停止", Ui.Sub);
            return;
        }
        _services.Engine.Cancel();
        try { _runCts?.Cancel(); } catch { }
        _paused = false;
        SetStatus("正在停止…", Ui.Orange);
    }

    public async Task ResumeCheckpointAsync(TaskCheckpoint checkpoint)
    {
        if (_running) return;
        var prepared = _services.Checkpoints.PrepareResume(checkpoint.ID);
        if (prepared is null)
        {
            AppendStep("该断点已不存在。");
            return;
        }
        var origin = prepared.TaskOrigin == "voice" ? SpeechTaskOrigin.Voice : SpeechTaskOrigin.Text;
        await StartTaskAsync(new TaskRunRequest
        {
            Prompt = prepared.Prompt,
            Resume = prepared,
            Origin = origin,
            LinkedNoteIDs = prepared.LinkedNoteIDs
        });
    }
}
