using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using SkydiveRE.Core;
using SkydiveRE.Windows.Native;

namespace SkydiveRE.Windows;

/// <summary>
/// 安全复核“允许一次”确认框：高风险动作必须显式点击允许；超时自动拒绝。
/// 可选的 Windows Hello 验证仅作为附加确认方式，失败/不可用时回退到普通确认按钮，不改变安全边界。
/// </summary>
public sealed class ApprovalDialog : Window
{
    private readonly DispatcherTimer _timer;
    private int _remaining;
    private readonly CancellationTokenRegistration _reg;
    private readonly bool _useWindowsHello;
    private readonly Button _helloButton;
    private readonly Button _allowButton;
    private readonly TextBlock _helloStatus;
    private WindowsHelloAvailability _availability = WindowsHelloAvailability.Unknown;
    private bool _verifying;
    private int _countdownPaused;

    public string VerificationMethod { get; private set; } = "普通确认";

    public ApprovalDialog(SkydiveRE.Core.Action action, SafetyReviewFinding finding, double timeoutSeconds, CancellationToken ct,
        bool useWindowsHello = false)
    {
        _useWindowsHello = useWindowsHello;
        _summaryForHello = action.Summary;
        Title = "安全确认";
        Width = 560;
        Height = 400;
        MinWidth = 440;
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
        body.Children.Add(new Border { Height = 10 });

        _helloStatus = Ui.T(useWindowsHello ? WindowsHelloPolicy.AvailabilityText(WindowsHelloAvailability.Unknown) : "未启用 Windows Hello 验证", 12,
            color: Ui.Sub, wrap: true);
        _helloButton = Ui.Btn("使用 Windows Hello 验证", () => _ = VerifyWithHelloAsync(), primary: true, minWidth: 180);
        _helloButton.Visibility = Visibility.Collapsed;
        _allowButton = Ui.Btn("允许本次动作", () => Accept("普通确认"), minWidth: 130);
        var deny = Ui.Btn("拒绝", () => { DialogResult = false; Close(); }, minWidth: 100);
        deny.IsCancel = true;

        body.Children.Add(_helloStatus);
        body.Children.Add(new Border { Height = 6 });
        body.Children.Add(countdown);
        body.Children.Add(new Border { Height = 12 });
        var buttons = Ui.Row(_helloButton, _allowButton, deny);
        body.Children.Add(buttons);
        Content = body;

        _timer.Tick += (_, _) =>
        {
            if (_countdownPaused > 0) return;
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
        Loaded += (_, _) =>
        {
            deny.Focus();
            if (_useWindowsHello) _ = RefreshHelloAvailabilityAsync();
        };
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

    private async Task RefreshHelloAvailabilityAsync()
    {
        _availability = await WindowsHelloService.CheckAvailabilityAsync();
        if (!IsVisible) return;
        var offer = WindowsHelloPolicy.ShouldOffer(_useWindowsHello, _availability);
        _helloButton.Visibility = offer ? Visibility.Visible : Visibility.Collapsed;
        _helloStatus.Foreground = Ui.B(offer ? Ui.Sub : Ui.Orange);
        _helloStatus.Text = WindowsHelloPolicy.AvailabilityText(_availability) +
                            (offer ? "：可用 Hello 验证替代点击“允许本次动作”" : "；仍可使用普通确认（点击“允许本次动作”）。");
    }

    private async Task VerifyWithHelloAsync()
    {
        if (_verifying) return;
        _verifying = true;
        _countdownPaused++;
        _helloButton.IsEnabled = false;
        _allowButton.IsEnabled = false;
        _helloStatus.Foreground = Ui.B(Ui.Sub);
        _helloStatus.Text = "正在等待 Windows Hello 验证（PIN/指纹/人脸）…";
        try
        {
            // 只传入脱敏后的简短动作摘要，绝不放凭据/完整参数
            var summary = AppConfig.SanitizeForLog(_summaryForHello);
            var (verified, detail) = await WindowsHelloService.RequestVerificationAsync("确认执行高风险动作：" + summary);
            if (!IsVisible) return;
            if (verified)
            {
                VerificationMethod = "Windows Hello";
                DialogResult = true;
                Close();
                return;
            }
            _helloStatus.Foreground = Ui.B(Ui.Orange);
            _helloStatus.Text = detail + "；" + WindowsHelloPolicy.FailureFallbackMessage();
        }
        finally
        {
            _verifying = false;
            _countdownPaused = Math.Max(0, _countdownPaused - 1);
            if (IsVisible)
            {
                _helloButton.IsEnabled = true;
                _allowButton.IsEnabled = true;
                _allowButton.Focus();
            }
        }
    }

    private string _summaryForHello = "";

    private void Accept(string method)
    {
        VerificationMethod = method;
        DialogResult = true;
        Close();
    }
}
