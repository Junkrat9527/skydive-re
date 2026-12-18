using System.Threading;
using System.Windows;
using System.Windows.Threading;
using SkydiveRE.Core;
using SkydiveRE.Windows.Native;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

public static class Program
{
    private const string InstanceMutexName = @"Local\SkydiveRE.SingleInstance";
    private const string ActivateEventName = @"Local\SkydiveRE.Activate";

    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Any(a => a.Equals("--selftest", StringComparison.OrdinalIgnoreCase)))
            return SelfTest.Run(args);

        // 单实例：已有实例时通知它显示主窗口，然后退出
        using var instanceMutex = new Mutex(true, InstanceMutexName, out var isFirstInstance);
        if (!isFirstInstance)
        {
            try
            {
                using var activate = EventWaitHandle.OpenExisting(ActivateEventName);
                activate.Set();
            }
            catch { }
            return 0;
        }

        try { Win32.SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        // 所有应用窗口默认不出现在截图/录屏中（Win10 2004+，失败静默忽略）
        try
        {
            EventManager.RegisterClassHandler(typeof(Window), Window.LoadedEvent, new RoutedEventHandler((sender, _) =>
            {
                if (sender is Window w) Win32.ExcludeWindowFromCapture(w);
            }));
        }
        catch { }
        AppServices? services = null;
        TrayService? tray = null;
        MainWindow? main = null;
        Window? onboarding = null;
        var exiting = false;
        var activationCts = new CancellationTokenSource();
        EventWaitHandle? activateEvent = null;
        app.DispatcherUnhandledException += (_, e) =>
        {
            try { services?.Workspace.AppendConnectionLog("error", AppConfig.SanitizeForLog(e.Exception.Message, services.Settings.ModelAPIKey)); } catch { }
            try
            {
                MessageBox.Show("发生未处理错误：" + AppConfig.SanitizeForLog(e.Exception.Message, services?.Settings.ModelAPIKey), "SkydiveRE", MessageBoxButton.OK, MessageBoxImage.Warning);
                e.Handled = true;
            }
            catch { }
        };
        try
        {
            services = new AppServices();
            services.ApprovalHandler = (action, finding, ct) =>
            {
                if (ct.IsCancellationRequested) return Task.FromResult(false);
                var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                app.Dispatcher.BeginInvoke(() =>
                {
                    try
                    {
                        var useHello = services.Settings.UseWindowsHello;
                        var dialog = new ApprovalDialog(action, finding, services.Settings.ConfirmationTimeoutSeconds, ct, useHello);
                        var approved = dialog.ShowDialog() == true;
                        try
                        {
                            services.Workspace.AppendAudit("approval",
                                $"{(approved ? "已允许" : "已拒绝")}（{dialog.VerificationMethod}）：{AppConfig.SanitizeForLog(action.Summary)}");
                        }
                        catch { }
                        tcs.TrySetResult(approved);
                    }
                    catch { tcs.TrySetResult(false); }
                });
                return tcs.Task;
            };
            main = new MainWindow(services);
            app.MainWindow = main;
            services.InitializeRuntime(main);
            tray = new TrayService(services, main, () =>
            {
                exiting = true;
                try { tray?.Dispose(); } catch { }
                try { services.Dispose(); } catch { }
                app.Shutdown();
            });
            main.Closing += (_, e) =>
            {
                if (exiting) return;
                var s = services.Settings;
                if (s.KeepSessionsActiveWhenHidden)
                {
                    e.Cancel = true;
                    main.Hide();
                }
                else
                {
                    exiting = true;
                    app.Shutdown();
                }
            };
            app.Exit += (_, _) =>
            {
                try { activationCts.Cancel(); } catch { }
                try { activateEvent?.Dispose(); } catch { }
                try { tray?.Dispose(); } catch { }
                try { services?.Dispose(); } catch { }
            };
            main.Show();

            // 激活已有实例：监听命名事件，在 UI 线程显示主窗口
            try
            {
                activateEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ActivateEventName);
                var ct = activationCts.Token;
                _ = Task.Run(() =>
                {
                    while (!ct.IsCancellationRequested)
                    {
                        try
                        {
                            if (!activateEvent.WaitOne(500)) continue;
                            app.Dispatcher.BeginInvoke(() =>
                            {
                                try
                                {
                                    if (main is null) return;
                                    if (!main.IsVisible) main.Show();
                                    if (main.WindowState == WindowState.Minimized) main.WindowState = WindowState.Normal;
                                    main.Activate();
                                    main.Focus();
                                }
                                catch { }
                            });
                        }
                        catch { }
                    }
                });
            }
            catch { }

            if (!services.Settings.HasCompletedOnboarding)
            {
                onboarding = new PermissionsWindow(services, onboarding: true);
                onboarding.ShowDialog();
            }
            app.Run();
            return 0;
        }
        catch (Exception ex)
        {
            try
            {
                MessageBox.Show("启动失败：" + AppConfig.SanitizeForLog(ex.Message), "SkydiveRE", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            catch { }
            return 1;
        }
        finally
        {
            try { activationCts.Cancel(); } catch { }
            try { activateEvent?.Dispose(); } catch { }
            try { tray?.Dispose(); } catch { }
            try { services?.Dispose(); } catch { }
        }
    }
}
