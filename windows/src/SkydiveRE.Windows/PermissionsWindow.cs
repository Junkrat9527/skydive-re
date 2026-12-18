using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using SkydiveRE.Core;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

/// <summary>权限说明与首次启动引导：说明 Windows 与 macOS TCC 的差异，打开系统隐私页，不绕过安全限制。</summary>
public sealed class PermissionsWindow : Window
{
    private readonly AppServices _services;
    private readonly bool _onboarding;

    public PermissionsWindow(AppServices services, bool onboarding = true)
    {
        _services = services;
        _onboarding = onboarding;
        Title = "权限与新手引导";
        Width = 720;
        Height = 680;
        MinWidth = 520;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Ui.B(Ui.C);
        Foreground = Ui.B(Ui.Text);
        FontFamily = Ui.Font;
        ResizeMode = ResizeMode.CanResize;
        UseLayoutRounding = true;

        var root = new DockPanel();
        var header = new Border
        {
            Background = Ui.B(Ui.C2),
            BorderBrush = Ui.B(Ui.LineColor),
            BorderThickness = new Thickness(0, 0, 0, 1),
            Padding = new Thickness(20, 14, 20, 12),
            Child = Ui.VStack(Ui.T(_onboarding ? "欢迎使用 SkydiveRE（Windows）" : "权限与系统状态说明", 20, FontWeights.SemiBold),
                Ui.T("本应用是独立清理室实现，仅使用你自己的兼容模型接口与本机配置。", 12.5, color: Ui.Sub, wrap: true))
        };
        DockPanel.SetDock(header, Dock.Top);
        root.Children.Add(header);

        var footer = new Border
        {
            Background = Ui.B(Ui.C2),
            BorderBrush = Ui.B(Ui.LineColor),
            BorderThickness = new Thickness(0, 1, 0, 0),
            Padding = new Thickness(20, 10, 20, 10)
        };
        var footerRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        footerRow.Children.Add(Ui.Btn("以后再说", Close, ghost: true));
        footerRow.Children.Add(new Border { Width = 8 });
        footerRow.Children.Add(Ui.Btn(_onboarding ? "完成并开始使用" : "知道了", Complete, primary: true));
        footer.Child = footerRow;
        DockPanel.SetDock(footer, Dock.Bottom);
        root.Children.Add(footer);

        var panel = new StackPanel();
        panel.Children.Add(Ui.Section("1. 配置模型接口", "打开 设置 → 模型配置，填写兼容 OpenAI 的 Base URL、模型名称与 API Key；可点“测试连接”。Key 用 Windows DPAPI 加密存在本机，不进入日志与仓库。", Ui.Row(
            Ui.Btn("打开设置", () => new SettingsWindow(_services).ShowDialog(), primary: true))));
        panel.Children.Add(Ui.Section("2. 语音输入（可选）", "默认关闭语音识别，文字输入完全可用。可在 设置 → 语音识别 选择 Windows 系统语音识别、兼容接口整段转写，或流式 WebSocket 转写（失败可回退 HTTP）。若系统未安装中文语音包，会显示中文提示。", Ui.Row(
            Ui.Btn("打开麦克风隐私设置", () => Open("ms-settings:privacy-microphone"), ghost: true),
            Ui.Btn("打开语音隐私设置", () => Open("ms-settings:privacy-speech"), ghost: true))));
        panel.Children.Add(Ui.Section("3. 屏幕捕获与输入执行", "屏幕抓取使用 GDI BitBlt（按当前显示器物理像素），输入使用带注入标记的 SendInput；任务运行中检测到真实键鼠输入会自动暂停。若目标程序以管理员身份运行，Windows 的 UIPI 可能阻止普通权限的输入注入；本应用不会提权绕过。", Ui.T("未执行真实任务时可以先在 设置 → 安全复核 勾选“默认仅演练”。", 12.5, color: Ui.Sub, wrap: true)));
        panel.Children.Add(Ui.Section("4. 系统保护边界", null, Ui.T("Windows 没有 macOS 的屏幕录制/辅助功能 TCC 授权弹窗，但以下边界同样严格：\n• 不绕过 UAC、安全桌面、锁屏或凭据界面；检测到安全桌面/提升权限前台窗口时直接阻断输入。\n• 不关闭 Defender、防火墙或修改系统安全策略；相关命令会被本地安全复核阻断或要求确认。\n• 不采集密码框内容；UI 自动化上下文只读取当前活动窗口的控件文本并限长。\n• 全局快捷键用 RegisterHotKey 注册；Ctrl+Shift 说话与双击 Esc 用低级钩子检测，不安装驱动。", 13, wrap: true)));
        var state = Ui.T("当前状态：" + (string.IsNullOrWhiteSpace(_services.Settings.ModelAPIKey) ? "模型 Key 尚未配置（可稍后在设置中填写）" : "模型 Key 已配置（已加密隐藏）")
            + " · 语音识别：" + (_services.Settings.ASRMode ?? ASRMode.Off).Title()
            + " · 快捷键：启动器 " + (_services.Hotkeys.LauncherRegistered ? "已注册" : "未注册") + " / 停止 " + (_services.Hotkeys.StopRegistered ? "已注册" : "未注册"), 12.5, color: Ui.Sub, wrap: true);
        panel.Children.Add(Ui.Section("当前状态", null, state));
        root.Children.Add(Ui.Scroll(panel));
        Content = root;
    }

    private void Open(string uri)
    {
        try { Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true }); } catch { }
    }

    private void Complete()
    {
        if (!_services.Settings.HasCompletedOnboarding || !_onboarding)
        {
            var s = _services.Settings with { };
            s.HasCompletedOnboarding = true;
            if (s.OnboardingCompletedVersion == 0) s.OnboardingCompletedVersion = 1;
            try { _services.SaveSettings(s); } catch { }
        }
        Close();
    }
}
