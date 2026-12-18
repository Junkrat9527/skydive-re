using System.Windows;
using System.Windows.Threading;
using SkydiveRE.Core;
using SkydiveRE.Windows.Native;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

public static class Program
{
    [STAThread]
    public static void Main()
    {
        try { Win32.SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        AppServices? services = null;
        TrayService? tray = null;
        var exiting = false;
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
                        var dialog = new ApprovalDialog(action, finding, services.Settings.ConfirmationTimeoutSeconds, ct);
                        tcs.TrySetResult(dialog.ShowDialog() == true);
                    }
                    catch { tcs.TrySetResult(false); }
                });
                return tcs.Task;
            };
            var main = new MainWindow(services);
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
                try { tray?.Dispose(); } catch { }
                try { services?.Dispose(); } catch { }
            };
            main.Show();
            if (!services.Settings.HasCompletedOnboarding)
            {
                var onboarding = new PermissionsWindow(services, onboarding: true);
                onboarding.ShowDialog();
            }
            app.Run();
        }
        catch (Exception ex)
        {
            try
            {
                MessageBox.Show("启动失败：" + AppConfig.SanitizeForLog(ex.Message), "SkydiveRE", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            catch { }
        }
        finally
        {
            try { tray?.Dispose(); } catch { }
            try { services?.Dispose(); } catch { }
        }
    }
}
