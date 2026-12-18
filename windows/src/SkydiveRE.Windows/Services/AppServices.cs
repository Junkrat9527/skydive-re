using Action = System.Action;
using System.Windows;
using SkydiveRE.Core;
using SkydiveRE.Windows.Native;
using CoreAction = SkydiveRE.Core.Action;

namespace SkydiveRE.Windows.Services;

/// <summary>应用级服务装配：设置/工作区/断点/抓屏/输入/UIA/录音/语音/任务引擎与全局钩子。</summary>
public sealed class AppServices : IDisposable
{
    public SettingsStore SettingsStore { get; }
    public SkydiveRESettings Settings { get; private set; }
    public WorkspaceStore Workspace { get; }
    public TaskCheckpointStore Checkpoints { get; }
    public ScreenCaptureService Capture { get; }
    public AccessibilityService Accessibility { get; }
    public InputSimulator Input { get; }
    public DesktopPlatform Platform { get; }
    public Win32HookService Hooks { get; }
    public GlobalHotkeyService Hotkeys { get; }
    public ScreenRecorder Recorder { get; }
    public VoiceService Voice { get; }
    public TaskEngine Engine { get; }

    public Func<CoreAction, SafetyReviewFinding, CancellationToken, Task<bool>>? ApprovalHandler { get; set; }
    public event Action? SettingsChanged;
    public event Action? PhysicalInputAutoPaused;
    public event Action? EmergencyStopRequested;
    public event Action? LauncherHotkeyPressed;
    public event Action? StopHotkeyPressed;
    public event Action<string>? RecorderStatus;
    public event Action<string>? CaptureError;

    private DateTimeOffset _lastPhysicalInput = DateTimeOffset.MinValue;
    private int _pausedByPhysicalInput;
    private bool _disposed;

    public AppServices()
    {
        AppPaths.EnsureDirectories();
        var protector = new DpapiSecretProtector();
        SettingsStore = new SettingsStore(protector: protector);
        Settings = SettingsStore.Load();
        var hotkeyChanged = false;
        if (Settings.LauncherShortcutKeyCode == 0)
        {
            Settings.LauncherShortcutModifiers = 3;
            Settings.LauncherShortcutKeyCode = 0x20;
            hotkeyChanged = true;
        }
        if (Settings.StopShortcutKeyCode == 0)
        {
            Settings.StopShortcutModifiers = 3;
            Settings.StopShortcutKeyCode = 0x51;
            hotkeyChanged = true;
        }
        if (hotkeyChanged)
        {
            try { SettingsStore.Save(Settings); } catch { }
        }
        Workspace = new WorkspaceStore(notesDir: Settings.EffectiveNotesDirectory);
        try { StartupRegistration.Apply(Settings.LaunchAtLogin); } catch { }
        Checkpoints = new TaskCheckpointStore();
        CancelStaleCheckpoints();
        Capture = new ScreenCaptureService();
        Capture.CaptureError += msg => CaptureError?.Invoke(msg);
        Capture.BackendStatusChanged += status => Workspace.AppendConnectionLog("capture", status);
        Accessibility = new AccessibilityService();
        Input = new InputSimulator();
        Platform = new DesktopPlatform(Capture, Accessibility, Input, Workspace);
        Hooks = new Win32HookService();
        Hotkeys = new GlobalHotkeyService();
        Recorder = new ScreenRecorder(Capture);
        Recorder.StatusChanged += msg => RecorderStatus?.Invoke(msg);
        Voice = new VoiceService(() => Settings, Workspace);
        Engine = new TaskEngine(Platform, Workspace, Checkpoints, BuildConfig, () => Settings,
            new DynamicSafetyModelReviewer(BuildConfig), (action, finding, ct) =>
            {
                var handler = ApprovalHandler;
                if (handler is null) return Task.FromResult(false);
                return handler(action, finding, ct);
            });

        Hooks.PhysicalInputDetected += OnPhysicalInput;
        Hooks.PushToTalkDown += () => Application.Current?.Dispatcher.BeginInvoke(() => Voice.StartPushToTalk());
        Hooks.PushToTalkUp += () => _ = Voice.StopPushToTalkAsync();
        Hooks.EmergencyStopRequested += () =>
        {
            Application.Current?.Dispatcher.BeginInvoke(() =>
            {
                EmergencyStop();
                EmergencyStopRequested?.Invoke();
            });
        };
        Hotkeys.LauncherPressed += () => LauncherHotkeyPressed?.Invoke();
        Hotkeys.StopPressed += () => StopHotkeyPressed?.Invoke();
    }

    public AppConfig BuildConfig() => AppConfig.Load(settings: Settings);

    public void InitializeRuntime(Window mainWindow)
    {
        Hooks.PttEnabled = Settings.ControlShiftPTTEnabled;
        Hooks.MonitorPhysicalInput = Settings.PauseOnPhysicalInput;
        Hooks.Install();
        Hotkeys.Attach(mainWindow);
        ApplyHotkeys();
        ApplyCaptureSettings();
        ApplyObserverSettings();
    }

    private void CancelStaleCheckpoints()
    {
        try { Checkpoints.MarkRunningInterrupted(); } catch { }
    }

    public void ApplyHotkeys()
    {
        var ok = Hotkeys.Register(
            Settings.LauncherShortcutEnabled, Settings.LauncherShortcutModifiers, Settings.LauncherShortcutKeyCode,
            Settings.StopShortcutEnabled, Settings.StopShortcutModifiers, Settings.StopShortcutKeyCode);
        if (!ok)
        {
            var failed = new List<string>();
            if (Settings.LauncherShortcutEnabled && !Hotkeys.LauncherRegistered) failed.Add("启动器");
            if (Settings.StopShortcutEnabled && !Hotkeys.StopRegistered) failed.Add("停止");
            if (failed.Count > 0)
                Workspace.AppendConnectionLog("hotkey", $"快捷键注册失败（可能已被其他程序占用）：{string.Join("、", failed)}");
        }
    }

    public void ApplyCaptureSettings()
    {
        Capture.ConfigureContinuous(Settings.ContinuousCaptureEnabled, Settings.ContinuousCaptureFPS,
            Settings.ContinuousCaptureMaxEdge, Settings.ContinuousCaptureQuality, Settings.DisplaySelectionMode,
            Settings.DisplayUUID, Settings.CompositeVideoCursor, Settings.CaptureBackend);
    }

    public void ApplyObserverSettings()
    {
        try
        {
            if (Settings.AccessibilityObserverEnabled) Accessibility.StartObserver();
            else Accessibility.StopObserver();
        }
        catch { }
    }

    public void SaveSettings(SkydiveRESettings updated)
    {
        Settings = SkydiveRESettings.Normalize(updated);
        SettingsStore.Save(Settings);
        Hooks.PttEnabled = Settings.ControlShiftPTTEnabled;
        Hooks.MonitorPhysicalInput = Settings.PauseOnPhysicalInput;
        ApplyHotkeys();
        ApplyCaptureSettings();
        ApplyObserverSettings();
        try { StartupRegistration.Apply(Settings.LaunchAtLogin); } catch { }
        SettingsChanged?.Invoke();
    }

    private void OnPhysicalInput()
    {
        _lastPhysicalInput = DateTimeOffset.UtcNow;
        if (!Settings.PauseOnPhysicalInput) return;
        if (Engine.IsPaused || Engine.IsCancelled) return;
        // 只对运行中任务触发，延迟一个安静窗口，避免滚动/点击抖动误暂停
        var quiet = Math.Max(Settings.ClickQuietPeriodMs, Math.Max(Settings.PointerQuietPeriodMs, Settings.KeyboardQuietPeriodMs));
        _ = Task.Run(async () =>
        {
            await Task.Delay(Math.Clamp(quiet + 60, 80, 2000)).ConfigureAwait(false);
            if (DateTimeOffset.UtcNow - _lastPhysicalInput < TimeSpan.FromMilliseconds(quiet)) return;
            if (!Settings.PauseOnPhysicalInput) return;
            if (Engine.IsPaused || Engine.IsCancelled) return;
            if (Interlocked.Exchange(ref _pausedByPhysicalInput, 1) == 1) return;
            // 任务未在运行时暂停只是置标志，无副作用；UI 会在任务结束时清理
            Engine.Pause();
            Application.Current?.Dispatcher.BeginInvoke(() => PhysicalInputAutoPaused?.Invoke());
        });
    }

    public void NotifyTaskStarted() => Interlocked.Exchange(ref _pausedByPhysicalInput, 0);
    public void NotifyTaskEnded() => Interlocked.Exchange(ref _pausedByPhysicalInput, 0);

    public void EmergencyStop()
    {
        Engine.Cancel();
        Voice.StopSpeaking();
        try { Voice.StopPushToTalkAsync().GetAwaiter().GetResult(); } catch { }
    }

    public void StartRecording()
    {
        if (Recorder.IsRecording) return;
        Recorder.Start(Settings);
    }

    public async Task StopRecordingAsync()
    {
        try { await Recorder.StopAsync().ConfigureAwait(false); } catch { }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        try { Engine.Cancel(); } catch { }
        try { Hooks.Dispose(); } catch { }
        try { Hotkeys.Dispose(); } catch { }
        try { Recorder.Dispose(); } catch { }
        try { Voice.Dispose(); } catch { }
        try { Accessibility.Dispose(); } catch { }
        try { Capture.Dispose(); } catch { }
    }
}

/// <summary>每次复核时按当前设置构建模型复核适配器，避免设置修改后仍用旧模型/旧 Key。</summary>
internal sealed class DynamicSafetyModelReviewer : ISafetyModelReviewer
{
    private readonly Func<AppConfig> _config;
    private static readonly HttpClient Http = new();

    public DynamicSafetyModelReviewer(Func<AppConfig> config) => _config = config;

    public async Task<SafetyModelReviewVerdict> ReviewAsync(CoreAction action, SafetyReviewFinding finding, TimeSpan timeout, CancellationToken ct = default)
    {
        AppConfig cfg;
        try { cfg = _config(); }
        catch { return SafetyModelReviewVerdict.RequiresApproval; }
        var adapter = new ModelSafetyReviewAdapter(cfg, Http);
        return await adapter.ReviewAsync(action, finding, timeout, ct).ConfigureAwait(false);
    }
}
