using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using SkydiveRE.Core;

namespace SkydiveRE.Windows;

/// <summary>安全复核“允许一次”确认框：高风险动作必须显式点击允许；超时自动拒绝。</summary>
public sealed class ApprovalDialog : Window
{
    private readonly DispatcherTimer _timer;
    private int _remaining;
    private readonly CancellationTokenRegistration _reg;

    public ApprovalDialog(SkydiveRE.Core.Action action, SafetyReviewFinding finding, double timeoutSeconds, CancellationToken ct)
    {
        Title = "安全确认";
        Width = 520;
        Height = 340;
        MinWidth = 420;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Topmost = true;
        ResizeMode = ResizeMode.NoResize;
        Background = Ui.B(Ui.C);
        Foreground = Ui.B(Ui.Text);
        FontFamily = Ui.Font;
        ShowInTaskbar = false;
        _remaining = (int)Math.Ceiling(Math.Clamp(timeoutSeconds, 5, 300));
        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };

        var countdown = Ui.T($"将在 {_remaining} 秒后自动拒绝", 12.5, color: Ui.Orange);
        var body = new StackPanel { Margin = new Thickness(18) };
        body.Children.Add(Ui.T("高风险动作需要你确认", 18, FontWeights.SemiBold));
        body.Children.Add(new Border { Height = 8 });
        body.Children.Add(Ui.T("动作内容", 12.5, FontWeights.Medium, Ui.Sub));
        body.Children.Add(Ui.Card(Ui.T(action.Summary, 13.5, wrap: true), new Thickness(10), 10, Ui.C));
        body.Children.Add(new Border { Height = 10 });
        body.Children.Add(Ui.T("风险原因", 12.5, FontWeights.Medium, Ui.Sub));
        body.Children.Add(Ui.Card(Ui.T($"规则 {finding.RuleID}：{finding.Reason}", 13.5, wrap: true), new Thickness(10), 10, Ui.C));
        body.Children.Add(new Border { Height = 10 });
        body.Children.Add(Ui.T("注意：安全桌面、UAC、凭据界面等系统保护区域任何情况下都不会被自动操作。", 12, color: Ui.Sub, wrap: true));
        body.Children.Add(new Border { Height = 12 });
        body.Children.Add(countdown);
        body.Children.Add(new Border { Height = 12 });
        var allow = Ui.Btn("允许本次动作", () => { DialogResult = true; Close(); }, primary: true, minWidth: 130);
        var deny = Ui.Btn("拒绝", () => { DialogResult = false; Close(); }, minWidth: 100);
        deny.IsCancel = true;
        body.Children.Add(Ui.Row(allow, deny));
        Content = body;

        _timer.Tick += (_, _) =>
        {
            _remaining--;
            if (_remaining <= 0)
            {
                _timer.Stop();
                DialogResult = false;
                Close();
                return;
            }
            countdown.Text = $"将在 {_remaining} 秒后自动拒绝";
        };
        _timer.Start();
        Loaded += (_, _) => deny.Focus();
        Closed += (_, _) => { _timer.Stop(); _reg.Dispose(); };
        _reg = ct.Register(() => Dispatcher.BeginInvoke(() =>
        {
            if (IsVisible)
            {
                _timer.Stop();
                DialogResult = false;
                Close();
            }
        }));
        KeyDown += (_, e) =>
        {
            if (e.Key == System.Windows.Input.Key.Escape)
            {
                DialogResult = false;
                Close();
            }
        };
    }
}
