using System.Runtime.InteropServices;
using System.Text;
using SkydiveRE.Core;
using static SkydiveRE.Windows.Native.Win32;

namespace SkydiveRE.Windows.Native;

/// <summary>Windows SendInput 键鼠/文本/剪贴板注入；所有注入事件带标记，物理输入监听会忽略自身注入。</summary>
public sealed class InputSimulator
{
    private static readonly IntPtr InjectionMarker = new(0x534B5956); // 'SKYV'
    private readonly object _lock = new();
    private readonly HashSet<string> _heldModifiers = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _heldMouse = new(StringComparer.OrdinalIgnoreCase);
    public int TextEventDelayMs { get; set; } = 250;
    public bool DryRunOnly { get; set; }

    public void ReleaseAll()
    {
        lock (_lock)
        {
            foreach (var mod in _heldModifiers.ToList()) { if (!DryRunOnly) SendKeyTokenUp(mod); }
            _heldModifiers.Clear();
            foreach (var b in _heldMouse.ToList()) SendMouseButton(b, down: false);
            _heldMouse.Clear();
        }
    }

    public void MoveTo(int x, int y)
    {
        if (DryRunOnly) return;
        SendAbsoluteMove(x, y);
    }

    public void MoveRelative(int dx, int dy)
    {
        if (DryRunOnly) return;
        GetCursorPos(out var p);
        SendAbsoluteMove(p.X + dx, p.Y + dy);
    }

    public void ClickAt(int x, int y, string button = "left", int count = 1, int pressMs = 0)
    {
        if (DryRunOnly) return;
        SendAbsoluteMove(x, y);
        Thread.Sleep(25);
        for (var i = 0; i < Math.Clamp(count, 1, 10); i++)
        {
            SendMouseButton(button, down: true);
            if (pressMs > 0) Thread.Sleep(Math.Min(pressMs, 3000));
            else Thread.Sleep(30);
            SendMouseButton(button, down: false);
            if (i + 1 < count) Thread.Sleep(70);
        }
    }

    public void Scroll(int dx, int dy)
    {
        if (DryRunOnly) return;
        var inputs = new List<INPUT>();
        if (dy != 0)
        {
            inputs.Add(MakeMouseInput(0, 0, unchecked((uint)dy), MOUSEEVENTF_WHEEL));
        }
        if (dx != 0)
        {
            inputs.Add(MakeMouseInput(0, 0, unchecked((uint)dx), MOUSEEVENTF_HWHEEL));
        }
        if (inputs.Count > 0) Send(inputs.ToArray());
    }

    public void Drag(int x1, int y1, int x2, int y2, int durationMs)
    {
        if (DryRunOnly) return;
        SendAbsoluteMove(x1, y1);
        Thread.Sleep(30);
        SendMouseButton("left", down: true);
        var steps = Math.Clamp(durationMs / 15, 4, 80);
        for (var i = 1; i <= steps; i++)
        {
            var t = (double)i / steps;
            SendAbsoluteMove((int)Math.Round(x1 + (x2 - x1) * t), (int)Math.Round(y1 + (y2 - y1) * t));
            Thread.Sleep(Math.Max(5, durationMs / steps));
        }
        SendMouseButton("left", down: false);
    }

    public void DragPath(IReadOnlyList<PointD> points, int durationMs)
    {
        if (DryRunOnly || points.Count < 2) return;
        SendAbsoluteMove((int)points[0].X, (int)points[0].Y);
        Thread.Sleep(25);
        SendMouseButton("left", down: true);
        var totalSegments = points.Count - 1;
        var per = Math.Max(4, durationMs / Math.Max(1, totalSegments));
        for (var i = 1; i < points.Count; i++)
        {
            var prev = points[i - 1];
            var cur = points[i];
            var steps = Math.Clamp(per / 15, 2, 20);
            for (var s = 1; s <= steps; s++)
            {
                var t = (double)s / steps;
                SendAbsoluteMove((int)Math.Round(prev.X + (cur.X - prev.X) * t), (int)Math.Round(prev.Y + (cur.Y - prev.Y) * t));
                Thread.Sleep(Math.Max(3, per / steps));
            }
        }
        SendMouseButton("left", down: false);
    }

    public void HoldMouse(string button)
    {
        if (DryRunOnly) return;
        lock (_lock)
        {
            if (_heldMouse.Add(button)) SendMouseButton(button, down: true);
        }
    }

    public void ReleaseMouse(string? button)
    {
        lock (_lock)
        {
            var targets = button is null ? _heldMouse.ToList() : _heldMouse.Where(b => b == button).ToList();
            foreach (var b in targets)
            {
                if (!DryRunOnly) SendMouseButton(b, down: false);
                _heldMouse.Remove(b);
            }
        }
    }

    public void SendKey(string rawKey)
    {
        if (DryRunOnly) return;
        var key = rawKey.Trim();
        if (key.Length == 0) return;
        var tokens = key.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (tokens.Length == 0) return;
        var mods = new List<ushort>();
        ushort vk = 0;
        foreach (var token in tokens)
        {
            if (TryModifierVk(token, out var modVk)) mods.Add(modVk);
            else vk = ParseKeyVk(token);
        }
        if (vk == 0 && mods.Count > 0) vk = mods[^1];
        var inputs = new List<INPUT>();
        foreach (var m in mods) inputs.Add(KeyInput(m, up: false));
        if (vk != 0)
        {
            inputs.Add(KeyInput(vk, up: false));
            inputs.Add(KeyInput(vk, up: true));
        }
        for (var i = mods.Count - 1; i >= 0; i--) inputs.Add(KeyInput(mods[i], up: true));
        Send(inputs.ToArray());
    }

    public void HoldKey(string rawKey)
    {
        if (DryRunOnly) return;
        lock (_lock)
        {
            var tokens = rawKey.Trim().Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            foreach (var token in tokens)
            {
                if (TryModifierVk(token, out var vk))
                {
                    if (_heldModifiers.Add(token)) Send(new[] { KeyInput(vk, up: false) });
                }
                else
                {
                    var keyVk = ParseKeyVk(token);
                    if (keyVk != 0 && _heldModifiers.Add("key:" + token)) Send(new[] { KeyInput(keyVk, up: false) });
                }
            }
        }
    }

    public void ReleaseKey(string? rawKey)
    {
        lock (_lock)
        {
            if (string.IsNullOrWhiteSpace(rawKey))
            {
                foreach (var token in _heldModifiers.ToList())
                {
                    if (!DryRunOnly) SendKeyTokenUp(token);
                    _heldModifiers.Remove(token);
                }
                return;
            }
            foreach (var token in rawKey.Trim().Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                if (_heldModifiers.Remove(token) && !DryRunOnly) SendKeyTokenUp(token);
                var keyName = "key:" + token;
                if (_heldModifiers.Remove(keyName) && !DryRunOnly)
                {
                    var vk = ParseKeyVk(token);
                    if (vk != 0) Send(new[] { KeyInput(vk, up: true) });
                }
            }
        }
    }

    public async Task TypeTextAsync(string text, CancellationToken ct = default)
    {
        if (DryRunOnly) return;
        foreach (var ch in text)
        {
            ct.ThrowIfCancellationRequested();
            SendUnicodeChar(ch);
            if (TextEventDelayMs > 0) await Task.Delay(Math.Min(TextEventDelayMs, 1000), ct).ConfigureAwait(false);
        }
    }

    public void SendUnicodeChar(char ch)
    {
        if (DryRunOnly) return;
        var inputs = new[]
        {
            new INPUT { type = INPUT_KEYBOARD, U = new INPUTUNION { ki = new KEYBDINPUT { wVk = 0, wScan = ch, dwFlags = KEYEVENTF_UNICODE, dwExtraInfo = InjectionMarker } } },
            new INPUT { type = INPUT_KEYBOARD, U = new INPUTUNION { ki = new KEYBDINPUT { wVk = 0, wScan = ch, dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP, dwExtraInfo = InjectionMarker } } }
        };
        Send(inputs);
    }

    public static void CopyToClipboard(string text)
    {
        Exception? last = null;
        for (var i = 0; i < 8; i++)
        {
            try
            {
                System.Windows.Clipboard.SetText(text ?? "");
                return;
            }
            catch (Exception ex)
            {
                last = ex;
                Thread.Sleep(40);
            }
        }
        throw new InvalidOperationException("写入剪贴板失败：" + (last?.Message ?? "未知错误"));
    }

    public static string ReadClipboard()
    {
        for (var i = 0; i < 8; i++)
        {
            try
            {
                if (System.Windows.Clipboard.ContainsText()) return System.Windows.Clipboard.GetText();
                return "";
            }
            catch { Thread.Sleep(40); }
        }
        return "";
    }

    private void SendKeyTokenUp(string token)
    {
        if (TryModifierVk(token, out var vk)) Send(new[] { KeyInput(vk, up: true) });
        else
        {
            var keyVk = ParseKeyVk(token);
            if (keyVk != 0) Send(new[] { KeyInput(keyVk, up: true) });
        }
    }

    private void SendMouseButton(string button, bool down)
    {
        var flag = (button.ToLowerInvariant(), down) switch
        {
            ("left", true) => MOUSEEVENTF_LEFTDOWN,
            ("left", false) => MOUSEEVENTF_LEFTUP,
            ("right", true) => MOUSEEVENTF_RIGHTDOWN,
            ("right", false) => MOUSEEVENTF_RIGHTUP,
            ("middle", true) => MOUSEEVENTF_MIDDLEDOWN,
            ("middle", false) => MOUSEEVENTF_MIDDLEUP,
            _ => 0u
        };
        if (flag == 0) return;
        Send(new[] { new INPUT { type = INPUT_MOUSE, U = new INPUTUNION { mi = new MOUSEINPUT { dwFlags = flag, dwExtraInfo = InjectionMarker } } } });
    }

    private static void SendAbsoluteMove(int x, int y)
    {
        var vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
        var vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
        var vw = Math.Max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
        var vh = Math.Max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));
        var nx = (int)Math.Round((x - vx) * 65535.0 / Math.Max(1, vw - 1));
        var ny = (int)Math.Round((y - vy) * 65535.0 / Math.Max(1, vh - 1));
        Send(new[]
        {
            new INPUT
            {
                type = INPUT_MOUSE,
                U = new INPUTUNION { mi = new MOUSEINPUT { dx = nx, dy = ny, dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, dwExtraInfo = InjectionMarker } }
            }
        });
    }

    private static INPUT MakeMouseInput(int dx, int dy, uint data, uint flags) =>
        new() { type = INPUT_MOUSE, U = new INPUTUNION { mi = new MOUSEINPUT { dx = dx, dy = dy, mouseData = data, dwFlags = flags, dwExtraInfo = InjectionMarker } } };

    private static INPUT KeyInput(ushort vk, bool up) =>
        new()
        {
            type = INPUT_KEYBOARD,
            U = new INPUTUNION
            {
                ki = new KEYBDINPUT
                {
                    wVk = vk,
                    wScan = (ushort)MapVirtualKey(vk, 0),
                    dwFlags = (up ? KEYEVENTF_KEYUP : 0u) | (IsExtendedVk(vk) ? KEYEVENTF_EXTENDEDKEY : 0u),
                    dwExtraInfo = InjectionMarker
                }
            }
        };

    private static bool IsExtendedVk(ushort vk) => vk is 0x21 or 0x22 or 0x23 or 0x24 or 0x25 or 0x26 or 0x27 or 0x28 or 0x2D or 0x2E or 0x5B or 0x5C or 0x5D;

    private static void Send(INPUT[] inputs)
    {
        if (inputs.Length == 0) return;
        var sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
        if (sent == 0)
            throw new InvalidOperationException($"SendInput 失败（Win32 错误 {Marshal.GetLastWin32Error()}）；可能被桌面安全策略阻止");
    }

    private static bool TryModifierVk(string token, out ushort vk)
    {
        switch (token.ToLowerInvariant())
        {
            case "ctrl": case "control": vk = 0x11; return true;
            case "shift": vk = 0x10; return true;
            case "alt": case "opt": case "option": vk = 0x12; return true;
            case "win": case "cmd": case "command": case "meta": case "windows": vk = 0x5B; return true;
            default: vk = 0; return false;
        }
    }

    public static ushort ParseKeyVk(string raw)
    {
        var key = raw.Trim().ToLowerInvariant().Replace(" ", "");
        if (key.StartsWith("0x", StringComparison.Ordinal) && ushort.TryParse(key[2..], System.Globalization.NumberStyles.HexNumber, null, out var hex))
            return hex;
        if (key.Length == 1)
        {
            var ch = key[0];
            if (ch is >= 'a' and <= 'z') return (ushort)(0x41 + (ch - 'a'));
            if (ch is >= '0' and <= '9') return (ushort)(0x30 + (ch - '0'));
            return ch switch
            {
                ',' => 0xBC, '.' => 0xBE, '/' => 0xBF, ';' => 0xBA, '\'' => 0xDE,
                '[' => 0xDB, ']' => 0xDD, '\\' => 0xDC, '-' => 0xBD, '=' => 0xBB, '`' => 0xC0,
                _ => 0
            };
        }
        if (key.Length >= 2 && key[0] == 'f' && int.TryParse(key[1..], out var fn) && fn is >= 1 and <= 24)
            return (ushort)(0x70 + fn - 1);
        return key switch
        {
            "return" or "enter" => 0x0D,
            "esc" or "escape" => 0x1B,
            "tab" => 0x09,
            "space" or "spacebar" => 0x20,
            "backspace" or "delete" or "del" or "forwarddelete" => 0x08,
            "deletekey" or "forward_delete" => 0x2E,
            "insert" or "ins" => 0x2D,
            "home" => 0x24,
            "end" => 0x23,
            "pageup" or "page_up" or "pgup" => 0x21,
            "pagedown" or "page_down" or "pgdn" => 0x22,
            "left" or "leftarrow" or "←" => 0x25,
            "up" or "uparrow" or "↑" => 0x26,
            "right" or "rightarrow" or "→" => 0x27,
            "down" or "downarrow" or "↓" => 0x28,
            "capslock" => 0x14,
            "printscreen" or "prtsc" => 0x2C,
            "pause" => 0x13,
            "apps" or "contextmenu" => 0x5D,
            "numpad0" or "num0" => 0x60,
            "numpad1" or "num1" => 0x61,
            "numpad2" or "num2" => 0x62,
            "numpad3" or "num3" => 0x63,
            "numpad4" or "num4" => 0x64,
            "numpad5" or "num5" => 0x65,
            "numpad6" or "num6" => 0x66,
            "numpad7" or "num7" => 0x67,
            "numpad8" or "num8" => 0x68,
            "numpad9" or "num9" => 0x69,
            "plus" or "add" => 0xBB,
            "minus" or "subtract" => 0xBD,
            "multiply" => 0x6A,
            "divide" => 0x6F,
            "decimal" => 0x6E,
            _ => 0
        };
    }
}
