using Action = System.Action;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Interop;
using SkydiveRE.Core;
using static SkydiveRE.Windows.Native.Win32;

namespace SkydiveRE.Windows.Native;

/// <summary>全局低级键盘/鼠标钩子：物理输入检测（自动暂停）、按住 Ctrl+Shift 说话、双击 Esc 紧急停止。</summary>
public sealed class Win32HookService : IDisposable
{
    private IntPtr _keyboardHook;
    private IntPtr _mouseHook;
    private readonly LowLevelHookProc _keyProc;
    private readonly LowLevelHookProc _mouseProc;
    private bool _installed;
    private bool _ctrlDown, _shiftDown, _pttActive;
    private long _lastEscAt;
    private uint _lastTick;
    private int _physicalEvents;

    public event Action? PhysicalInputDetected;
    public event Action? PauseToggleRequested;
    public event Action? EmergencyStopRequested;
    public event Action? PushToTalkDown;
    public event Action? PushToTalkUp;
    public bool PttEnabled { get; set; } = true;
    public bool MonitorPhysicalInput { get; set; } = true;

    public Win32HookService()
    {
        _keyProc = KeyboardProc;
        _mouseProc = MouseProc;
    }

    public bool Install()
    {
        if (_installed) return true;
        var module = GetModuleHandle(null);
        _keyboardHook = SetWindowsHookEx(WH_KEYBOARD_LL, _keyProc, module, 0);
        _mouseHook = SetWindowsHookEx(WH_MOUSE_LL, _mouseProc, module, 0);
        _installed = _keyboardHook != IntPtr.Zero || _mouseHook != IntPtr.Zero;
        return _installed;
    }

    public void Dispose()
    {
        if (_keyboardHook != IntPtr.Zero) UnhookWindowsHookEx(_keyboardHook);
        if (_mouseHook != IntPtr.Zero) UnhookWindowsHookEx(_mouseHook);
        _keyboardHook = IntPtr.Zero;
        _mouseHook = IntPtr.Zero;
        _installed = false;
    }

    public int ConsumePhysicalEventCount()
    {
        var value = Interlocked.Exchange(ref _physicalEvents, 0);
        return value;
    }

    private IntPtr KeyboardProc(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            var info = Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(lParam);
            var injected = (info.flags & LLKHF_INJECTED) != 0;
            var msg = wParam.ToInt32();
            var isDown = msg is WM_KEYDOWN or WM_SYSKEYDOWN;
            var isUp = msg is WM_KEYUP or WM_SYSKEYUP;
            var vk = (int)info.vkCode;
            if (!injected)
            {
                Tick();
                if (isDown && MonitorPhysicalInput)
                {
                    Interlocked.Increment(ref _physicalEvents);
                    PhysicalInputDetected?.Invoke();
                }
                var now = Environment.TickCount64;
                if (isDown && vk == 0x1B)
                {
                    if (now - _lastEscAt <= 650)
                    {
                        _lastEscAt = 0;
                        EmergencyStopRequested?.Invoke();
                    }
                    else _lastEscAt = now;
                }
                if (vk is 0x11 or 0xA2 or 0xA3)
                {
                    var was = _ctrlDown;
                    _ctrlDown = isDown;
                    if (was != _ctrlDown) UpdatePtt();
                }
                else if (vk is 0x10 or 0xA0 or 0xA1)
                {
                    var was = _shiftDown;
                    _shiftDown = isDown;
                    if (was != _shiftDown) UpdatePtt();
                }
                if (isUp && vk == 0x1B) { }
            }
            else if (isUp || isDown)
            {
                // 注入事件不触发物理输入/PTT/Esc，避免自触发
            }
        }
        return CallNextHookEx(_keyboardHook, nCode, wParam, lParam);
    }

    private void UpdatePtt()
    {
        if (!PttEnabled) { if (_pttActive) { _pttActive = false; PushToTalkUp?.Invoke(); } return; }
        var active = _ctrlDown && _shiftDown;
        if (active == _pttActive) return;
        _pttActive = active;
        if (active) PushToTalkDown?.Invoke();
        else PushToTalkUp?.Invoke();
    }

    private void Tick()
    {
        var now = (uint)Environment.TickCount;
        if (_lastTick != 0 && unchecked(now - _lastTick) > 500)
        {
            // 长时间无键盘事件后可能漏过释放，重置修饰键状态
            if (_ctrlDown || _shiftDown)
            {
                _ctrlDown = (GetAsyncKeyState(0x11) & 0x8000) != 0;
                _shiftDown = (GetAsyncKeyState(0x10) & 0x8000) != 0;
                UpdatePtt();
            }
        }
        _lastTick = now;
    }

    private IntPtr MouseProc(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            var info = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
            var injected = (info.flags & LLMHF_INJECTED) != 0;
            if (!injected && MonitorPhysicalInput)
            {
                var msg = wParam.ToInt32();
                if (msg is 0x0200 or 0x0201 or 0x0202 or 0x0207 or 0x0208 or 0x0209)
                {
                    Interlocked.Increment(ref _physicalEvents);
                    PhysicalInputDetected?.Invoke();
                }
            }
        }
        return CallNextHookEx(_mouseHook, nCode, wParam, lParam);
    }
}

/// <summary>全局热键（RegisterHotKey）：启动器与停止快捷键；冲突时不抢占，返回失败由 UI 提示。</summary>
public sealed class GlobalHotkeyService : IDisposable
{
    public const int HotkeyLauncher = 0x5101;
    public const int HotkeyStop = 0x5102;
    private IntPtr _hwnd;
    private HwndSource? _source;
    public bool LauncherRegistered { get; private set; }
    public bool StopRegistered { get; private set; }
    public event Action? LauncherPressed;
    public event Action? StopPressed;

    public void Attach(System.Windows.Window window)
    {
        _hwnd = new System.Windows.Interop.WindowInteropHelper(window).Handle;
        _source = System.Windows.Interop.HwndSource.FromHwnd(_hwnd);
        _source?.AddHook(WndProc);
    }

    public bool Register(bool launcher, uint modifiers, uint vk, bool stop, uint stopModifiers, uint stopVk)
    {
        if (_hwnd == IntPtr.Zero) return false;
        Unregister();
        if (launcher) LauncherRegistered = RegisterHotKey(_hwnd, HotkeyLauncher, modifiers | MOD_NOREPEAT, vk);
        if (stop) StopRegistered = RegisterHotKey(_hwnd, HotkeyStop, stopModifiers | MOD_NOREPEAT, stopVk);
        return (!launcher || LauncherRegistered) && (!stop || StopRegistered);
    }

    public void Unregister()
    {
        if (_hwnd != IntPtr.Zero)
        {
            if (LauncherRegistered) UnregisterHotKey(_hwnd, HotkeyLauncher);
            if (StopRegistered) UnregisterHotKey(_hwnd, HotkeyStop);
        }
        LauncherRegistered = false;
        StopRegistered = false;
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WM_HOTKEY)
        {
            var id = wParam.ToInt32();
            if (id == HotkeyLauncher) { LauncherPressed?.Invoke(); handled = true; }
            else if (id == HotkeyStop) { StopPressed?.Invoke(); handled = true; }
        }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        Unregister();
        _source?.RemoveHook(WndProc);
        _source = null;
    }
}
