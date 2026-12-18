using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using NAudio.Wave;
using SkydiveRE.Core;
using SkydiveRE.Windows.Native;
using SkydiveRE.Windows.Services;

namespace SkydiveRE.Windows;

/// <summary>中文设置窗口：内容可滚动，底部保存/取消按钮固定可见，适配小屏窗口。</summary>
public sealed class SettingsWindow : Window
{
    private readonly AppServices _services;
    private readonly SkydiveRESettings _original;
    private readonly Dictionary<string, TextBox> _text = new();
    private readonly Dictionary<string, PasswordBox> _password = new();
    private readonly Dictionary<string, CheckBox> _check = new();
    private readonly Dictionary<string, ComboBox> _combo = new();
    private readonly Label _modelTestResult = new() { Foreground = Ui.B(Ui.Sub), FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
    private readonly Label _status = new() { Foreground = Ui.B(Ui.Red), FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock _asrDetail;
    private TextBlock _asrStatus = null!;
    private TextBlock _helloStatus = null!;
    private TextBlock _voiceStatus = null!;
    private string _selectedVoice = "";

    public SettingsWindow(AppServices services)
    {
        _services = services;
        _original = services.Settings;
        Title = "设置";
        Width = 900;
        Height = 760;
        MinWidth = 560;
        MinHeight = 480;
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
            Padding = new Thickness(20, 14, 20, 12),
            Child = Ui.VStack(Ui.T("设置", 20, FontWeights.SemiBold), Ui.T("所有配置只保存在本机；API Key 使用 Windows DPAPI 加密，绝不写入日志。", 12, color: Ui.Sub, wrap: true))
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
        var footerRow = new DockPanel();
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(Ui.Btn("取消", Close, ghost: true));
        buttons.Children.Add(new Border { Width = 8 });
        buttons.Children.Add(Ui.Btn("保存设置", Save, primary: true, minWidth: 110));
        DockPanel.SetDock(buttons, Dock.Right);
        footerRow.Children.Add(buttons);
        footerRow.Children.Add(_status);
        footer.Child = footerRow;
        DockPanel.SetDock(footer, Dock.Bottom);
        root.Children.Add(footer);

        var modelSection = BuildModelSection();
        var asrSection = BuildAsrSection();
        _asrDetail = (TextBlock)asrSection.Tag;
        var speedSection = BuildSpeedSection();
        var recordingSection = BuildRecordingSection();
        var captureSection = BuildCaptureSection();
        var inputSection = BuildInputSection();
        var safetySection = BuildSafetySection();
        var voiceSection = BuildVoiceSection();
        var hotkeySection = BuildHotkeySection();
        var contextSection = BuildContextSection();
        var advancedSection = BuildAdvancedSection();

        var content = new StackPanel { MaxWidth = 980 };
        content.Children.Add(modelSection);
        content.Children.Add(asrSection);
        content.Children.Add(speedSection);
        content.Children.Add(captureSection);
        content.Children.Add(inputSection);
        content.Children.Add(safetySection);
        content.Children.Add(voiceSection);
        content.Children.Add(recordingSection);
        content.Children.Add(hotkeySection);
        content.Children.Add(contextSection);
        content.Children.Add(advancedSection);
        root.Children.Add(Ui.Scroll(content));
        Content = root;
        if (_combo.TryGetValue("ASRMode", out var asrCombo))
            asrCombo.SelectionChanged += (_, _) => { UpdateAsrDetail(); UpdateAsrStatus(); };
        Loaded += (_, _) =>
        {
            UpdateAsrStatus();
            _ = RefreshHelloStatusAsync();
        };
    }

    private void UpdateAsrDetail()
    {
        if (_combo.TryGetValue("ASRMode", out var combo) && _asrDetail is not null)
        {
            var modes = Enum.GetValues<ASRMode>();
            if (combo.SelectedIndex >= 0 && combo.SelectedIndex < modes.Length)
                _asrDetail.Text = modes[combo.SelectedIndex].Detail();
        }
    }

    private void UpdateAsrStatus()
    {
        if (_asrStatus is null) return;
        var mode = _combo.TryGetValue("ASRMode", out var combo) ? SelectedEnum(combo, ASRMode.Off) : ASRMode.Off;
        var available = mode switch
        {
            ASRMode.Off => true,
            ASRMode.SystemSpeech => _services.Voice.IsAvailableForMode(ASRMode.SystemSpeech),
            ASRMode.BatchHTTP => !string.IsNullOrWhiteSpace(_text["ASRBaseURL"].Text) && !string.IsNullOrWhiteSpace(_text["ASRModel"].Text),
            ASRMode.StreamingWS => !string.IsNullOrWhiteSpace(_text["ASRWSURL"].Text),
            _ => false
        };
        _asrStatus.Foreground = Ui.B(available ? Ui.Green : Ui.Orange);
        _asrStatus.Text = (mode == ASRMode.Off ? "识别方式：关闭（文字输入仍可用）" : available ? "配置检查：当前模式所需地址/系统语音包已满足" : "配置检查：当前模式缺少必要地址、模型或系统语音包")
            + "；" + _services.Voice.DescribeSystemSpeechStatus();
    }

    private async Task RefreshHelloStatusAsync()
    {
        if (_helloStatus is null) return;
        var availability = await WindowsHelloService.CheckAvailabilityAsync();
        if (!IsLoaded) return;
        _helloStatus.Text = "当前状态：" + WindowsHelloPolicy.AvailabilityText(availability) +
                            (_original.UseWindowsHello && availability == WindowsHelloAvailability.Available
                                ? "；高风险确认框会显示 Hello 验证按钮，失败回退普通确认"
                                : "；仍使用普通确认框");
        _helloStatus.Foreground = Ui.B(availability == WindowsHelloAvailability.Available ? Ui.Sub : Ui.Orange);
    }

    private TextBox TextBox(string key, string initial, bool password = false, bool multiline = false, double height = 0)
    {
        var box = Ui.Input(initial, false, multiline, height);
        _text[key] = box;
        return box;
    }

    private PasswordBox PasswordInput(string key, string initial = "")
    {
        var box = Ui.Password(initial);
        _password[key] = box;
        return box;
    }

    private string SecretValue(string key) => _password.TryGetValue(key, out var box) ? box.Password : (_text.TryGetValue(key, out var text) ? text.Text : "");

    private CheckBox CheckBox(string key, string label, bool value)
    {
        var c = Ui.Check(label, value);
        _check[key] = c;
        return c;
    }

    private ComboBox Combo<T>(string key, IEnumerable<T> values, T selected, Func<T, string> label)
    {
        var c = Ui.Combo(values, selected, label);
        _combo[key] = c;
        return c;
    }

    private static Border Grid(params UIElement[] items)
    {
        var wrap = new WrapPanel { Orientation = Orientation.Horizontal };
        foreach (var item in items) wrap.Children.Add(item);
        return new Border { Child = wrap };
    }

    private Border BuildModelSection()
    {
        var keyState = string.IsNullOrEmpty(_original.ModelAPIKey) ? "未配置" : $"已配置（{AppConfig.MaskSecret(_original.ModelAPIKey)}）";
        var panel = new StackPanel();
        panel.Children.Add(Ui.Field("接口地址 Base URL", TextBox("ModelBaseURL", _original.ModelBaseURL), "OpenAI 兼容地址，例如 http://127.0.0.1:3000/v1；留空则读取本机 config.json / 环境变量 / 默认值。"));
        panel.Children.Add(Ui.Field("模型名称", TextBox("ModelName", _original.ModelName), "填写你的兼容服务提供的模型名称；留空使用本机配置默认值。"));
        panel.Children.Add(Ui.Field($"API Key（当前：{keyState}）", PasswordInput("ModelAPIKey"), "留空保持已保存的 Key 不变；输入新 Key 会覆盖旧值；勾选下方可明确清除。"));
        panel.Children.Add(CheckBox("ModelClearKey", "清除已保存的模型 API Key", false));
        var grid = Grid(
            Ui.Field("请求超时（秒）", TextBox("ModelTimeout", _original.ModelTimeoutSeconds.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("最大重试次数（0–5）", TextBox("ModelRetries", _original.ModelMaxRetries.ToString())));
        panel.Children.Add(grid);
        var test = Ui.Btn("测试连接（GET /models）", () => _ = TestModelAsync(), ghost: true);
        var row = Ui.Row(test);
        row.Children.Add(new Border { Width = 10 });
        row.Children.Add(_modelTestResult);
        panel.Children.Add(row);
        return Ui.Section("模型配置", "模型请求只走你填写的兼容接口；Key 仅用于 Authorization 头，不写入日志、不进入代码仓库。", panel);
    }

    private async Task TestModelAsync()
    {
        _modelTestResult.Foreground = Ui.B(Ui.Sub);
        _modelTestResult.Content = "正在测试连接…";
        try
        {
            var baseUrl = _text["ModelBaseURL"].Text.Trim();
            var model = _text["ModelName"].Text.Trim();
            var key = SecretValue("ModelAPIKey").Trim();
            var clear = _check["ModelClearKey"].IsChecked == true;
            var timeoutText = _text["ModelTimeout"].Text.Trim();
            var retriesText = _text["ModelRetries"].Text.Trim();
            var timeout = double.TryParse(timeoutText, NumberStyles.Float, CultureInfo.InvariantCulture, out var t) ? t : 60;
            var retries = int.TryParse(retriesText, out var r) ? r : 2;
            var baseForTest = baseUrl.Length == 0 ? AppConfig.DefaultBase : baseUrl;
            var modelForTest = model.Length == 0 ? AppConfig.DefaultModel : model;
            ModelConfigDraft.FromForm(baseForTest, modelForTest, key, timeout.ToString(CultureInfo.InvariantCulture), retries.ToString(), clear);
            if (clear && key.Length == 0) { }
            var effectiveKey = key.Length > 0 ? key : (clear ? null : _services.Settings.ModelAPIKey);
            var cfg = new AppConfig(baseForTest, modelForTest, effectiveKey, timeout, retries);
            var result = await new ModelClient(cfg).TestConnectionAsync();
            _modelTestResult.Foreground = Ui.B(result.Ok ? Ui.Green : Ui.Red);
            var models = result.Models.Count > 0 ? "；可用模型：" + string.Join("、", result.Models.Take(8)) : "";
            _modelTestResult.Content = (result.Ok ? "连接成功" : "连接失败") + $"（HTTP {result.StatusCode}，{result.Elapsed.TotalSeconds:F1}s）：{result.Message}{models}";
        }
        catch (Exception ex)
        {
            _modelTestResult.Foreground = Ui.B(Ui.Red);
            _modelTestResult.Content = "配置或连接错误：" + AppConfig.SanitizeForLog(ex.Message, SecretValue("ModelAPIKey"));
        }
    }

    private Border BuildAsrSection()
    {
        var modes = Enum.GetValues<ASRMode>();
        var current = _original.ASRMode ?? ASRMode.Off;
        var detail = Ui.T(current.Detail(), 12, color: Ui.Sub, wrap: true);
        var keyState = string.IsNullOrEmpty(_original.ASRAPIKey) ? "未配置" : $"已配置（{AppConfig.MaskSecret(_original.ASRAPIKey)}）";
        var panel = new StackPanel();
        panel.Children.Add(Ui.Field("识别方式", Combo("ASRMode", modes, current, m => m.Title())));
        panel.Children.Add(detail);
        panel.Children.Add(Ui.Field("整段转写 Base URL", TextBox("ASRBaseURL", _original.ASRBaseURL), "兼容 POST /v1/audio/transcriptions 的服务地址；流式模式失败时可回退到这里。"));
        panel.Children.Add(Ui.Field("流式 WebSocket 地址", TextBox("ASRWSURL", _original.ASRWSURL), "例如 ws://127.0.0.1:18310/v1/streaming-asr；不指向任何官方端点。"));
        panel.Children.Add(Ui.Field("ASR 模型名称", TextBox("ASRModel", _original.ASRModel), "本地无模型要求的服务可填占位名称 your-asr-model。"));
        panel.Children.Add(Ui.Field($"ASR API Key（当前：{keyState}）", PasswordInput("ASRAPIKey"), "留空保持不变；输入新 Key 覆盖；勾选下方明确清除。"));
        var clear = CheckBox("ASRClearKey", "清除已保存的 ASR API Key", false);
        panel.Children.Add(clear);
        panel.Children.Add(Grid(
            Ui.Field("语言", TextBox("ASRLanguage", _original.ASRLanguage), "例如 zh-CN"),
            Ui.Field("超时（秒）", TextBox("ASRTimeout", _original.ASRTimeoutSeconds.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("采样率", TextBox("ASRSampleRate", _original.ASRSampleRate.ToString())),
            Ui.Field("声道数", TextBox("ASRChannels", _original.ASRChannels.ToString())),
            Ui.Field("音频格式", TextBox("ASRFormat", _original.ASRFormat))));
        panel.Children.Add(CheckBox("ASRFallback", "流式识别失败时自动回退到整段 HTTP 转写", _original.ASRFallbackEnabled));
        panel.Children.Add(CheckBox("AutoSendVoice", "语音识别完成后自动发送任务", _original.AutoSendVoice));
        _asrStatus = Ui.T("", 12, color: Ui.Sub, wrap: true);
        panel.Children.Add(_asrStatus);
        panel.Children.Add(Ui.Row(Ui.Btn("检查 ASR 配置与系统语音包", () => UpdateAsrStatus(), ghost: true)));
        return Ui.Section("语音识别（ASR）", "关闭时仍可文字输入；系统语音识别优先 WinRT SpeechRecognizer（SAPI 回退），未安装语音包会给出中文提示。", panel) is var card ? TagAsr(card, detail) : card;
    }

    private static Border TagAsr(Border card, TextBlock detail)
    {
        card.Tag = detail;
        return card;
    }

    private Border BuildSpeedSection()
    {
        var speeds = Enum.GetValues<ModelSpeed>();
        var reasoning = Enum.GetValues<ReasoningEffort>();
        var panel = new StackPanel();
        panel.Children.Add(Grid(
            Ui.Field("思考与速度档位", Combo("ModelSpeed", speeds, _original.ModelSpeed, s => s.DisplayName() + " · " + s.DefaultMaxStepsValue())),
            Ui.Field("推理强度参数", Combo("ReasoningEffort", reasoning, _original.ReasoningEffort, r => r.DisplayName()), "默认不发送该参数；仅在你主动选择非默认档位时才随请求发送。")));
        panel.Children.Add(Ui.T("“不限轮数”不会设置固定步数上限，会持续推进直到模型输出完成、被安全策略阻断或你手动停止。", 12, color: Ui.Sub, wrap: true));
        return Ui.Section("思考与速度", "模型输出边收边执行；默认不发送 max_tokens，也不强制任何厂商私有思考参数。", panel);
    }

    private Border BuildCaptureSection()
    {
        var displays = new List<string> { "" };
        var displayLabels = new Dictionary<string, string> { [""] = "跟随模式自动选择" };
        try
        {
            foreach (var d in _services.Capture.GetDisplays())
            {
                displays.Add(d.UUID);
                displayLabels[d.UUID] = (d.IsMain ? "主屏 · " : "") + d.DisplayID + $" ({d.PixelWidth}×{d.PixelHeight})";
            }
        }
        catch { }
        var currentUuid = displays.Contains(_original.DisplayUUID) ? _original.DisplayUUID : "";
        var displayMode = Enum.GetValues<DisplaySelectionMode>();
        var panel = new StackPanel();
        panel.Children.Add(Grid(
            Ui.Field("截图显示器选择", Combo("DisplayMode", displayMode, _original.DisplaySelectionMode, m => m.DisplayName())),
            Ui.Field("指定显示器", Combo("DisplayUUID", displays, currentUuid, d => displayLabels.TryGetValue(d, out var label) ? label : d), "仅在“指定显示器”模式下生效。")));
        panel.Children.Add(CheckBox("CompositeCursor", "截图时合成鼠标指针", _original.CompositeVideoCursor));
        panel.Children.Add(CheckBox("ContinuousCapture", "启用连续最新帧缓存（避免每次临时抓屏闪烁）", _original.ContinuousCaptureEnabled));
        panel.Children.Add(Ui.Field("采集后端（WGC 优先，GDI 回退）", Combo("CaptureBackend", Enum.GetValues<CaptureBackend>(), _original.CaptureBackend, b => b.DisplayName()),
            "自动：Windows 10 2004+ 用 Windows.Graphics.Capture 连续采集，受保护内容/失败时自动回退 GDI BitBlt；也可强制 GDI 排障。"));
        panel.Children.Add(Grid(
            Ui.Field("连续抓帧 FPS（1–10）", TextBox("ContinuousFPS", _original.ContinuousCaptureFPS.ToString())),
            Ui.Field("截图最长边（像素）", TextBox("ContinuousEdge", _original.ContinuousCaptureMaxEdge.ToString())),
            Ui.Field("截图 JPEG 质量（0.1–1）", TextBox("ContinuousQuality", _original.ContinuousCaptureQuality.ToString(CultureInfo.InvariantCulture)))));
        panel.Children.Add(Ui.T($"当前 WGC 支持：{(_services.Capture.WgcSupported ? "是" : "否（可能系统低于 Win10 2004）")}；最近后端状态：{(_services.Capture.LastBackendStatus is { Length: > 0 } status ? status : "尚未采集")}。WGC 依赖真实桌面，CI 仅编译验证。", 12, color: Ui.Sub, wrap: true));
        return Ui.Section("屏幕捕捉与显示", "WGC 连续采集 + GDI 回退；多显示器按物理像素/虚拟桌面映射，支持负坐标与 Per-Monitor V2 DPI。", panel);
    }

    private Border BuildInputSection()
    {
        var panel = new StackPanel();
        panel.Children.Add(Grid(
            Ui.Field("点击后安静期（毫秒）", TextBox("ClickQuiet", _original.ClickQuietPeriodMs.ToString())),
            Ui.Field("指针安静期（毫秒）", TextBox("PointerQuiet", _original.PointerQuietPeriodMs.ToString())),
            Ui.Field("键盘安静期（毫秒）", TextBox("KeyboardQuiet", _original.KeyboardQuietPeriodMs.ToString())),
            Ui.Field("文字输入间隔（秒）", TextBox("TextDelay", _original.TextEventDelayMs.ToString(CultureInfo.InvariantCulture)))));
        panel.Children.Add(CheckBox("KeepFocus", "任务运行时保持 SkydiveRE 焦点策略", _original.KeepFocusInSkydive));
        panel.Children.Add(CheckBox("TypeWhileRunning", "运行中允许直接输入文字补充指令", _original.TypeToSkydiveWhileRunning));
        panel.Children.Add(CheckBox("PauseOnPhysical", "检测到真实键鼠输入时自动暂停（注入事件不会自触发）", _original.PauseOnPhysicalInput));
        panel.Children.Add(CheckBox("PTT", "启用 Ctrl+Shift 按住说话（用键盘钩子检测，不抢占系统热键）", _original.ControlShiftPTTEnabled));
        panel.Children.Add(CheckBox("PostKeyboard", "键盘输入优先投递到目标窗口（失败回退前景）", _original.PostKeyboardToTargetProcess));
        var micDevices = new List<string> { "" };
        try
        {
            for (var i = 0; i < WaveIn.DeviceCount; i++)
            {
                var name = WaveIn.GetCapabilities(i).ProductName;
                if (!string.IsNullOrWhiteSpace(name) && !micDevices.Contains(name)) micDevices.Add(name);
            }
        }
        catch { }
        if (!string.IsNullOrWhiteSpace(_original.AudioInputDevice) && !micDevices.Contains(_original.AudioInputDevice))
            micDevices.Add(_original.AudioInputDevice);
        var micSelected = micDevices.Contains(_original.AudioInputDevice) ? _original.AudioInputDevice : "";
        panel.Children.Add(Ui.Field("麦克风设备（用于语音识别与录制）", Combo("AudioInputDevice", micDevices, micSelected, d => d.Length == 0 ? "系统默认输入设备" : d)));
        return Ui.Section("输入与暂停", "输入执行通过 SendInput 注入并带注入标记；安全桌面/UAC/凭据界面/管理员前台窗口默认拒绝输入。", panel);
    }

    private Border BuildSafetySection()
    {
        var strict = Enum.GetValues<SafetyReviewStrictness>();
        var panel = new StackPanel();
        panel.Children.Add(CheckBox("AutoSafetyReview", "启用本地动作安全复核（危险命令/快捷键/凭据外传等）", _original.AutoSafetyReviewEnabled));
        panel.Children.Add(Ui.Field("严格程度", Combo("SafetyStrictness", strict, _original.SafetyReviewStrictness, s => s.DisplayName())));
        panel.Children.Add(Grid(
            Ui.Field("高风险确认超时（秒）", TextBox("ConfirmTimeout", _original.ConfirmationTimeoutSeconds.ToString())),
            Ui.Field("", CheckBox("DryRun", "默认仅演练（不执行真实输入）", _original.DryRunByDefault))));
        panel.Children.Add(CheckBox("WindowsHello", "高风险确认时提供 Windows Hello 验证（可选；失败/不可用自动回退普通确认）", _original.UseWindowsHello));
        _helloStatus = Ui.T("正在检测 Windows Hello 可用性…", 12, color: Ui.Sub, wrap: true);
        panel.Children.Add(_helloStatus);
        panel.Children.Add(Ui.T("标准模式：高风险动作弹出确认框，超时自动拒绝；严格模式：高风险直接阻断。Windows Hello 仅作为附加确认，不会绕过本地规则或安全桌面/UAC；模型复核只能升级为阻断。", 12, color: Ui.Sub, wrap: true));
        return Ui.Section("安全复核", "本地规则 + 可选模型复核；任何模式都不绕过 Windows 安全桌面或 UAC。", panel);
    }

    private Border BuildVoiceSection()
    {
        var policies = Enum.GetValues<SpeechOutputPolicy>();
        var voices = new List<string> { "" };
        try
        {
            using var synth = new System.Speech.Synthesis.SpeechSynthesizer();
            voices.AddRange(synth.GetInstalledVoices().Where(v => v.Enabled).Select(v => v.VoiceInfo.Name));
        }
        catch { }
        try
        {
            var winrtVoices = global::Windows.Media.SpeechSynthesis.SpeechSynthesizer.AllVoices;
            if (winrtVoices is not null)
            {
                foreach (var v in winrtVoices)
                {
                    var name = string.IsNullOrWhiteSpace(v.DisplayName) ? v.Id : v.DisplayName;
                    if (!string.IsNullOrWhiteSpace(name) && !voices.Contains(name)) voices.Add(name);
                }
            }
        }
        catch { }
        if (!string.IsNullOrWhiteSpace(_original.SpeechVoice) && !voices.Contains(_original.SpeechVoice)) voices.Add(_original.SpeechVoice);
        _selectedVoice = voices.Contains(_original.SpeechVoice) ? _original.SpeechVoice : "";
        var panel = new StackPanel();
        panel.Children.Add(Grid(
            Ui.Field("朗读策略", Combo("SpeechPolicy", policies, _original.SpeechOutputPolicy, p => p.DisplayName())),
            Ui.Field("语音（WinRT/SAPI 已安装音色）", Combo("SpeechVoice", voices, _selectedVoice, v => v.Length == 0 ? "自动选择中文音色" : v)),
            Ui.Field("语速（0.1–1.0）", TextBox("SpeechRate", _original.SpeechRate.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("音量（0–1）", TextBox("SpeechVolume", _original.SpeechVolume.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("最大朗读字数（40–1000）", TextBox("SpeechMaxChars", _original.SpeechMaxChars.ToString()))));
        _voiceStatus = Ui.T("系统语音合成：" + _services.Voice.DescribeSystemSpeechStatus(), 12, color: Ui.Sub, wrap: true);
        panel.Children.Add(_voiceStatus);
        panel.Children.Add(Ui.Row(Ui.Btn("朗读测试", () => _services.Voice.SpeakNotification("语音输出正常，这是一条测试朗读。"), ghost: true),
            Ui.Btn("停止朗读", () => _services.Voice.StopSpeaking(), ghost: true)));
        panel.Children.Add(Ui.T("朗读前会清洗动作协议、JSON、网址与 Markdown；优先使用 WinRT SpeechSynthesizer（中文音色、可停止打断），不可用时回退 SAPI。正在语音监听或安全审批时会自动静音防回声。", 12, color: Ui.Sub, wrap: true));
        return Ui.Section("语音朗读（TTS）", "只朗读关键结果、澄清提问与阻断/错误提示；可随时被停止或新任务打断。", panel);
    }

    private Border BuildRecordingSection()
    {
        var resolutions = Enum.GetValues<RecordingResolution>();
        var codecs = Enum.GetValues<RecordingCodec>();
        var audioModes = Enum.GetValues<RecordingAudioMode>();
        var panel = new StackPanel();
        panel.Children.Add(CheckBox("SaveRecordings", "保存任务录屏到本机目录", _original.SaveTaskRecordings));
        panel.Children.Add(Grid(
            Ui.Field("分辨率", Combo("RecordingResolution", resolutions, _original.RecordingResolution, r => r.DisplayName())),
            Ui.Field("视频编码器", Combo("RecordingCodec", codecs, _original.RecordingCodec, c => c.DisplayName()), "HEVC 不可用时自动回退 H.264 并明确提示。"),
            Ui.Field("录制音频", Combo("RecordingAudio", audioModes, _original.RecordingAudioMode, a => a.DisplayName())),
            Ui.Field("帧率（1–60）", TextBox("RecordFPS", _original.RecordFPS.ToString())),
            Ui.Field("画质（0.1–1，决定码率/JPEG 质量）", TextBox("RecordQuality", _original.RecordQuality.ToString(CultureInfo.InvariantCulture)))));
        panel.Children.Add(Grid(
            Ui.Field("麦克风增益（0–2）", TextBox("MicGain", _original.RecordingMicGain.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("系统声音增益（0–2）", TextBox("SystemGain", _original.RecordingSystemGain.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("分段时长（分钟）", TextBox("RotationMinutes", _original.RecordingRotationMinutes.ToString())),
            Ui.Field("任务结束后继续录制（秒）", TextBox("TrailingSeconds", _original.RecordingTrailingSeconds.ToString()))));
        panel.Children.Add(CheckBox("MixSingle", "麦克风与系统声音混合为单轨", _original.RecordingMixToSingleTrack));
        panel.Children.Add(CheckBox("SplitLong", "长录制自动分段", _original.SplitLongRecordings));
        panel.Children.Add(CheckBox("RecordAfter", "任务结束后保留尾段录制", _original.RecordAfterTaskEnds));
        panel.Children.Add(Ui.Field("录制目录（留空使用本机默认）", TextBox("RecordingsDir", _original.RecordingsDirectory)));
        panel.Children.Add(Ui.Row(
            Ui.Btn("打开录制目录", () => OpenFolder(string.IsNullOrWhiteSpace(_text["RecordingsDir"].Text) ? AppPaths.RecordingsDir : _text["RecordingsDir"].Text.Trim()), ghost: true),
            Ui.Btn("恢复默认目录", () => { _text["RecordingsDir"].Text = ""; }, ghost: true)));
        panel.Children.Add(Ui.T("录制优先 Media Foundation MP4：H.264/HEVC 视频 + AAC 音轨（麦克风/系统声音可混为单轨或双音轨），按分辨率/帧率/码率/分段时长保存；HEVC 编码器缺失自动回退 H.264 并提示。MP4 初始化或封装失败会明确回退 MJPEG AVI + 并排 WAV（不假装 MP4 成功）。", 12, color: Ui.Sub, wrap: true));
        return Ui.Section("录屏与录音", "使用 WASAPI 采集麦克风与系统回环声；录制文件保存在会话子目录 task-yyyyMMdd-HHmmss 中。", panel);
    }

    private Border BuildHotkeySection()
    {
        var panel = new StackPanel();
        panel.Children.Add(CheckBox("LauncherShortcut", "启用启动器全局快捷键", _original.LauncherShortcutEnabled));
        panel.Children.Add(Ui.Field("启动器快捷键", TextBox("LauncherHotkey", FormatHotkey(_original.LauncherShortcutModifiers, _original.LauncherShortcutKeyCode, "Ctrl+Alt+Space")), "例如 Ctrl+Alt+Space；若与其他程序冲突会提示且不抢占。"));
        panel.Children.Add(CheckBox("StopShortcut", "启用停止任务全局快捷键", _original.StopShortcutEnabled));
        panel.Children.Add(Ui.Field("停止快捷键", TextBox("StopHotkey", FormatHotkey(_original.StopShortcutModifiers, _original.StopShortcutKeyCode, "Ctrl+Alt+Q")), "例如 Ctrl+Alt+Q；连续按两次 Esc 始终作为紧急停止。"));
        return Ui.Section("全局快捷键", "使用 RegisterHotKey 注册，不安装键盘驱动，不占用已被系统拒绝的组合。", panel);
    }

    private Border BuildContextSection()
    {
        var panel = new StackPanel();
        panel.Children.Add(Ui.Field("笔记目录（留空使用本机默认）", TextBox("NotesDirectory", _original.NotesDirectory), "笔记以 Markdown + YAML front matter 保存；路径穿越会被拒绝。"));
        panel.Children.Add(CheckBox("NotesContext", "启用笔记上下文注入", _original.NotesContextEnabled));
        panel.Children.Add(CheckBox("NotesRecent", "包含最近笔记", _original.NotesContextIncludeRecent));
        panel.Children.Add(Ui.Field("笔记上下文最大字符数", TextBox("NotesMaxChars", _original.NotesContextMaxChars.ToString())));
        panel.Children.Add(CheckBox("AXContext", "启用 UI 自动化界面上下文注入", _original.AccessibilityContextEnabled));
        panel.Children.Add(CheckBox("AXObserver", "启用界面变化监听（UIA Event Hook）", _original.AccessibilityObserverEnabled));
        panel.Children.Add(Ui.Field("界面上下文最大字符数", TextBox("AXMaxChars", _original.AccessibilityContextMaxChars.ToString())));
        panel.Children.Add(Ui.T("笔记与界面上下文都会包裹在数据标签中并限制长度；密码框/安全字段的内容不会采集。", 12, color: Ui.Sub, wrap: true));
        return Ui.Section("笔记与界面上下文", "本地多轮上下文；仅发送当前最新一张截图；系统提示词保持稳定。", panel);
    }

    private Border BuildAdvancedSection()
    {
        var panel = new StackPanel();
        panel.Children.Add(Ui.Field("自定义指令（追加到系统提示词）", TextBox("CustomInstructions", _original.CustomInstructions, multiline: true, height: 88)));
        panel.Children.Add(Grid(
            Ui.Field("输入胶囊顶部偏移（像素）", TextBox("TopOffset", _original.ComposerTopOffset.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("标注自动淡出（秒，0 关闭）", TextBox("AnnotationFade", _original.AnnotationAutoFadeSeconds.ToString(CultureInfo.InvariantCulture))),
            Ui.Field("标注自动清空（秒，0 关闭）", TextBox("AnnotationClear", _original.AnnotationAutoClearSeconds.ToString(CultureInfo.InvariantCulture)))));
        panel.Children.Add(CheckBox("KeepSessions", "窗口隐藏时保持会话运行", _original.KeepSessionsActiveWhenHidden));
        panel.Children.Add(CheckBox("LaunchAtLogin", "登录 Windows 时自动启动 SkydiveRE（写入当前用户启动项）", _original.LaunchAtLogin));
        panel.Children.Add(CheckBox("NotesTop", "笔记窗口始终置顶", _original.NotesAlwaysOnTop));
        panel.Children.Add(Ui.Row(
            Ui.Btn("重新查看权限与新手引导", () => { new PermissionsWindow(_services).ShowDialog(); }, ghost: true),
            Ui.Btn("打开配置目录", () => OpenFolder(AppPaths.RoamingRoot), ghost: true),
            Ui.Btn("打开日志目录", () => OpenFolder(AppPaths.LogsDir), ghost: true),
            Ui.Btn("重置新手引导完成标记", () => { _resetOnboarding = true; _status.Foreground = Ui.B(Ui.Green); _status.Content = "已标记：保存后下次启动显示引导"; }, ghost: true)));
        panel.Children.Add(Ui.T("配置文件：%APPDATA%\\SkydiveRE\\settings.json；工作区与日志：%LOCALAPPDATA%\\SkydiveRE\\。", 12, color: Ui.Sub, wrap: true));
        return Ui.Section("高级与界面", "所有配置仅保存在本机，不包含任何预置账号、模型厂商或内部地址。", panel);
    }

    private bool _resetOnboarding;

    private static string FormatHotkey(uint mods, uint vk, string fallback) =>
        vk == 0 ? fallback : HotkeySpec.Format(mods, vk);

    private static void OpenFolder(string path)
    {
        try
        {
            Directory.CreateDirectory(path);
            Process.Start(new ProcessStartInfo("explorer.exe", "\"" + path + "\"") { UseShellExecute = true });
        }
        catch { }
    }

    private static double D(string raw) => double.TryParse(raw.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out var v) ? v : 0;
    private static int I(string raw) => int.TryParse(raw.Trim(), out var v) ? v : 0;

    private static T SelectedEnum<T>(ComboBox combo, T fallback) where T : struct, Enum
    {
        var values = Enum.GetValues<T>();
        if (combo.SelectedIndex >= 0 && combo.SelectedIndex < values.Length) return values[combo.SelectedIndex];
        return fallback;
    }

    private static string SelectedString(ComboBox combo, string fallback)
    {
        if (combo.SelectedItem is null) return fallback;
        var prop = combo.SelectedItem.GetType().GetProperty("Value");
        return prop?.GetValue(combo.SelectedItem) as string ?? combo.SelectedItem.ToString() ?? fallback;
    }

    private void Save()
    {
        try
        {
            var s = _original with { };
            var baseUrl = _text["ModelBaseURL"].Text.Trim();
            var model = _text["ModelName"].Text.Trim();
            var timeout = _text["ModelTimeout"].Text.Trim();
            var retries = _text["ModelRetries"].Text.Trim();
            // 留空字段不强制覆盖本机 config/env 默认：仅当用户填写时写入设置
            if (baseUrl.Length > 0) s.ModelBaseURL = baseUrl;
            if (model.Length > 0) s.ModelName = model;
            var modelDraft = ModelConfigDraft.FromForm(
                baseUrl.Length == 0 ? (string.IsNullOrWhiteSpace(_original.ModelBaseURL) ? AppConfig.DefaultBase : _original.ModelBaseURL) : baseUrl,
                model.Length == 0 ? (string.IsNullOrWhiteSpace(_original.ModelName) ? AppConfig.DefaultModel : _original.ModelName) : model,
                SecretValue("ModelAPIKey"),
                timeout.Length == 0 ? _original.ModelTimeoutSeconds.ToString(CultureInfo.InvariantCulture) : timeout,
                retries.Length == 0 ? _original.ModelMaxRetries.ToString() : retries,
                _check["ModelClearKey"].IsChecked == true);
            if (baseUrl.Length > 0) SettingsStore.ApplyModelDraft(s, modelDraft);
            else
            {
                s.ModelTimeoutSeconds = modelDraft.TimeoutSeconds;
                s.ModelMaxRetries = modelDraft.MaxRetries;
                if (modelDraft.ClearStoredKey) s.ModelAPIKey = "";
                else if (modelDraft.ApiKey.Length > 0) s.ModelAPIKey = modelDraft.ApiKey;
            }

            var asrDraft = new ASRConfigDraft
            {
                Mode = SelectedEnum(_combo["ASRMode"], ASRMode.Off),
                BaseURL = _text["ASRBaseURL"].Text,
                WSURL = _text["ASRWSURL"].Text,
                Model = _text["ASRModel"].Text,
                APIKey = SecretValue("ASRAPIKey"),
                Language = _text["ASRLanguage"].Text,
                TimeoutSeconds = D(_text["ASRTimeout"].Text),
                FallbackEnabled = _check["ASRFallback"].IsChecked == true,
                ClearStoredKey = _check["ASRClearKey"].IsChecked == true,
                HasExistingKey = !string.IsNullOrEmpty(_original.ASRAPIKey),
                StreamSampleRate = I(_text["ASRSampleRate"].Text),
                StreamFormat = _text["ASRFormat"].Text,
                StreamChannels = I(_text["ASRChannels"].Text)
            }.Validated();
            ASRConfigDraft.Apply(s, asrDraft);
            s.AutoSendVoice = _check["AutoSendVoice"].IsChecked == true;

            s.ModelSpeed = SelectedEnum(_combo["ModelSpeed"], _original.ModelSpeed);
            s.ReasoningEffort = SelectedEnum(_combo["ReasoningEffort"], _original.ReasoningEffort);

            s.DisplaySelectionMode = SelectedEnum(_combo["DisplayMode"], _original.DisplaySelectionMode);
            s.DisplayUUID = SelectedString(_combo["DisplayUUID"], _original.DisplayUUID);
            s.CaptureBackend = SelectedEnum(_combo["CaptureBackend"], _original.CaptureBackend);
            s.CompositeVideoCursor = _check["CompositeCursor"].IsChecked == true;
            s.ContinuousCaptureEnabled = _check["ContinuousCapture"].IsChecked == true;
            s.ContinuousCaptureFPS = I(_text["ContinuousFPS"].Text);
            s.ContinuousCaptureMaxEdge = I(_text["ContinuousEdge"].Text);
            s.ContinuousCaptureQuality = D(_text["ContinuousQuality"].Text);

            s.ClickQuietPeriodMs = I(_text["ClickQuiet"].Text);
            s.PointerQuietPeriodMs = I(_text["PointerQuiet"].Text);
            s.KeyboardQuietPeriodMs = I(_text["KeyboardQuiet"].Text);
            s.TextEventDelayMs = D(_text["TextDelay"].Text);
            s.KeepFocusInSkydive = _check["KeepFocus"].IsChecked == true;
            s.TypeToSkydiveWhileRunning = _check["TypeWhileRunning"].IsChecked == true;
            s.PauseOnPhysicalInput = _check["PauseOnPhysical"].IsChecked == true;
            s.ControlShiftPTTEnabled = _check["PTT"].IsChecked == true;
            s.PostKeyboardToTargetProcess = _check["PostKeyboard"].IsChecked == true;
            s.AudioInputDevice = SelectedString(_combo["AudioInputDevice"], _original.AudioInputDevice).Trim();

            s.AutoSafetyReviewEnabled = _check["AutoSafetyReview"].IsChecked == true;
            s.SafetyReviewStrictness = SelectedEnum(_combo["SafetyStrictness"], _original.SafetyReviewStrictness);
            s.ConfirmationTimeoutSeconds = D(_text["ConfirmTimeout"].Text);
            s.DryRunByDefault = _check["DryRun"].IsChecked == true;
            s.UseWindowsHello = _check["WindowsHello"].IsChecked == true;

            s.SpeechOutputPolicy = SelectedEnum(_combo["SpeechPolicy"], _original.SpeechOutputPolicy);
            s.SpeechVoice = SelectedString(_combo["SpeechVoice"], _original.SpeechVoice);
            s.SpeechRate = D(_text["SpeechRate"].Text);
            s.SpeechVolume = D(_text["SpeechVolume"].Text);
            s.SpeechMaxChars = I(_text["SpeechMaxChars"].Text);

            s.SaveTaskRecordings = _check["SaveRecordings"].IsChecked == true;
            s.RecordingResolution = SelectedEnum(_combo["RecordingResolution"], _original.RecordingResolution);
            s.RecordingCodec = SelectedEnum(_combo["RecordingCodec"], _original.RecordingCodec);
            s.RecordingAudioMode = SelectedEnum(_combo["RecordingAudio"], _original.RecordingAudioMode);
            s.RecordFPS = I(_text["RecordFPS"].Text);
            s.RecordQuality = D(_text["RecordQuality"].Text);
            s.RecordingMicGain = D(_text["MicGain"].Text);
            s.RecordingSystemGain = D(_text["SystemGain"].Text);
            s.RecordingRotationMinutes = I(_text["RotationMinutes"].Text);
            s.RecordingTrailingSeconds = I(_text["TrailingSeconds"].Text);
            s.RecordingMixToSingleTrack = _check["MixSingle"].IsChecked == true;
            s.SplitLongRecordings = _check["SplitLong"].IsChecked == true;
            s.RecordAfterTaskEnds = _check["RecordAfter"].IsChecked == true;
            s.RecordingsDirectory = _text["RecordingsDir"].Text.Trim();

            s.LauncherShortcutEnabled = _check["LauncherShortcut"].IsChecked == true;
            if (!HotkeySpec.TryParse(_text["LauncherHotkey"].Text, out var launcherSpec, out var launcherError))
                throw new InvalidOperationException("启动器快捷键无效：" + launcherError);
            s.LauncherShortcutModifiers = launcherSpec.Modifiers;
            s.LauncherShortcutKeyCode = launcherSpec.Vk;
            s.StopShortcutEnabled = _check["StopShortcut"].IsChecked == true;
            if (!HotkeySpec.TryParse(_text["StopHotkey"].Text, out var stopSpec, out var stopError))
                throw new InvalidOperationException("停止快捷键无效：" + stopError);
            s.StopShortcutModifiers = stopSpec.Modifiers;
            s.StopShortcutKeyCode = stopSpec.Vk;

            s.NotesDirectory = _text["NotesDirectory"].Text.Trim();
            s.NotesContextEnabled = _check["NotesContext"].IsChecked == true;
            s.NotesContextIncludeRecent = _check["NotesRecent"].IsChecked == true;
            s.NotesContextMaxChars = I(_text["NotesMaxChars"].Text);
            s.AccessibilityContextEnabled = _check["AXContext"].IsChecked == true;
            s.AccessibilityObserverEnabled = _check["AXObserver"].IsChecked == true;
            s.AccessibilityContextMaxChars = I(_text["AXMaxChars"].Text);

            s.CustomInstructions = _text["CustomInstructions"].Text;
            s.ComposerTopOffset = D(_text["TopOffset"].Text);
            s.AnnotationAutoFadeSeconds = D(_text["AnnotationFade"].Text);
            s.AnnotationAutoClearSeconds = D(_text["AnnotationClear"].Text);
            s.KeepSessionsActiveWhenHidden = _check["KeepSessions"].IsChecked == true;
            s.LaunchAtLogin = _check["LaunchAtLogin"].IsChecked == true;
            s.NotesAlwaysOnTop = _check["NotesTop"].IsChecked == true;
            if (_resetOnboarding)
            {
                s.HasCompletedOnboarding = false;
                s.OnboardingCompletedVersion = 0;
            }
            _services.SaveSettings(s);
            DialogResult = true;
            Close();
        }
        catch (Exception ex)
        {
            _status.Foreground = Ui.B(Ui.Red);
            _status.Content = "无法保存：" + AppConfig.SanitizeForLog(ex.Message, SecretValue("ModelAPIKey"));
        }
    }
}

internal static class SpeedDisplayExtensions
{
    public static string DefaultMaxStepsValue(this ModelSpeed speed)
    {
        var steps = speed.DefaultMaxSteps();
        return steps == int.MaxValue ? "不限轮数" : $"默认 {steps} 步";
    }
}
