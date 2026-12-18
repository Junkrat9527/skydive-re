using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using SkydiveRE.Core;
using static SkydiveRE.Windows.Native.Win32;

namespace SkydiveRE.Windows.Native;

/// <summary>
/// 屏幕抓取实现：优先 Windows.Graphics.Capture (WGC) 连续/单帧采集，失败或用户选择 GDI 时回退 GDI BitBlt。
/// 坐标统一为 Per-Monitor V2 物理像素（支持负坐标多显示器）；连续模式缓存最新帧并做变化检测。
/// </summary>
public sealed class ScreenCaptureService : IDisposable
{
    private readonly object _lock = new();
    private CaptureFrame? _latestFrame;
    private DateTimeOffset _latestAt = DateTimeOffset.MinValue;
    private CancellationTokenSource? _loopCts;
    private Task? _loopTask;
    private int _captureFps = 3;
    private int _maxEdge = 1280;
    private double _quality = 0.7;
    private DisplaySelectionMode _mode = DisplaySelectionMode.FollowMouse;
    private string _displayUuid = "";
    private bool _includeCursor = true;
    private CaptureBackend _backend = CaptureBackend.Auto;
    private readonly WgcCaptureService _wgc = new();
    private DateTimeOffset _wgcOneShotCooldownUntil = DateTimeOffset.MinValue;
    private string _lastBackendStatus = "";
    private string _lastFallbackReason = "";

    public event Action<string>? CaptureError;
    public event Action<string>? BackendStatusChanged;
    public string LastBackendStatus { get { lock (_lock) return _lastBackendStatus; } }
    public string LastFallbackReason { get { lock (_lock) return _lastFallbackReason; } }
    public bool UsingWgc { get { lock (_lock) return _wgc.IsRunning; } }
    public bool WgcSupported => WgcCaptureService.IsSupported();

    public ScreenCaptureService()
    {
        _wgc.Error += msg =>
        {
            lock (_lock) _lastFallbackReason = msg;
            CaptureError?.Invoke(msg);
        };
    }

    public IReadOnlyList<DisplayInfo> GetDisplays()
    {
        var list = new List<DisplayInfo>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMonitor, IntPtr hdc, ref RECT rect, IntPtr data) =>
        {
            var info = new MONITORINFOEX { cbSize = Marshal.SizeOf<MONITORINFOEX>() };
            if (GetMonitorInfo(hMonitor, ref info))
            {
                var b = info.rcMonitor;
                var device = (info.szDevice ?? "").TrimEnd('\0');
                var isMain = (info.dwFlags & 1) != 0;
                var hash = Math.Abs((device + ":" + b.Left + "," + b.Top + "," + b.Right + "," + b.Bottom).GetHashCode());
                var scale = 1.0;
                try
                {
                    if (GetDpiForMonitor(hMonitor, 0, out var dpiX, out _) == 0 && dpiX > 0)
                        scale = CaptureGeometry.DpiScaleFromDpi((int)dpiX);
                }
                catch { }
                list.Add(new DisplayInfo
                {
                    DisplayID = device.Length > 0 ? device : "display-" + hash,
                    UUID = device.Length > 0 ? device : "uuid-" + hash.ToString("x8"),
                    IsMain = isMain,
                    Bounds = new RectD(b.Left, b.Top, Math.Max(1, b.Right - b.Left), Math.Max(1, b.Bottom - b.Top)),
                    Scale = scale,
                    PixelWidth = Math.Max(1, b.Right - b.Left),
                    PixelHeight = Math.Max(1, b.Bottom - b.Top)
                });
            }
            return true;
        }, IntPtr.Zero);
        if (list.Count == 0)
        {
            var w = GetSystemMetrics(SM_CXSCREEN);
            var h = GetSystemMetrics(SM_CYSCREEN);
            list.Add(new DisplayInfo
            {
                DisplayID = "primary",
                UUID = "primary",
                IsMain = true,
                Bounds = new RectD(0, 0, Math.Max(1, w), Math.Max(1, h)),
                PixelWidth = Math.Max(1, w),
                PixelHeight = Math.Max(1, h)
            });
        }
        return list;
    }

    public PointD? GetCursorPosition()
    {
        return GetCursorPos(out var p) ? new PointD(p.X, p.Y) : null;
    }

    public RectD VirtualScreenBounds()
    {
        var x = GetSystemMetrics(SM_XVIRTUALSCREEN);
        var y = GetSystemMetrics(SM_YVIRTUALSCREEN);
        var w = GetSystemMetrics(SM_CXVIRTUALSCREEN);
        var h = GetSystemMetrics(SM_CYVIRTUALSCREEN);
        return new RectD(x, y, Math.Max(1, w), Math.Max(1, h));
    }

    public CaptureFrame Capture(DisplaySelectionMode mode, string displayUUID, bool includeCursor, int maxLongEdge, double jpegQuality)
    {
        var displays = GetDisplays();
        var cursor = GetCursorPosition();
        var display = DisplaySelector.Select(mode, displayUUID, cursor, displays)
            ?? throw new InvalidOperationException("未找到可用显示器");

        // 1) 连续 WGC 会话已有该显示器的新鲜帧
        if (_wgc.TryGetLatest(TimeSpan.FromMilliseconds(1200), out var live) && live is not null &&
            SameDisplay(_wgc.CurrentDisplay, display))
        {
            return BuildFrameFromBgra(live, display, displays, cursor, includeCursor, maxLongEdge, jpegQuality);
        }

        // 2) 单帧 WGC 尝试（Auto/Wgc 且当前没有连续 WGC 会话）
        var backend = _backend;
        if (backend != CaptureBackend.Gdi && !_wgc.IsRunning && WgcCaptureService.IsSupported() &&
            DateTimeOffset.UtcNow >= _wgcOneShotCooldownUntil)
        {
            var oneShot = TryCaptureWgcOneShot(display, includeCursor, out var wgcFrame, out var reason);
            if (oneShot && wgcFrame is not null)
                return BuildFrameFromBgra(wgcFrame, display, displays, cursor, includeCursor, maxLongEdge, jpegQuality);
            if (!oneShot && !string.IsNullOrEmpty(reason))
            {
                _wgcOneShotCooldownUntil = DateTimeOffset.UtcNow.AddSeconds(15);
                ReportFallback(reason);
            }
        }

        // 3) 回退 GDI BitBlt
        return CaptureGdi(display, displays, cursor, includeCursor, maxLongEdge, jpegQuality);
    }

    private bool TryCaptureWgcOneShot(DisplayInfo display, bool includeCursor, out WgcFrame? frame, out string reason)
    {
        frame = null;
        reason = "";
        using var temp = new WgcCaptureService();
        if (!temp.TryStart(display, includeCursor, out reason)) return false;
        if (temp.WaitForFrame(TimeSpan.FromMilliseconds(1500), out frame) && frame is not null) return true;
        reason = "WGC 单帧等待超时（可能受保护内容或桌面锁定）";
        return false;
    }

    private void ReportFallback(string reason)
    {
        lock (_lock) _lastFallbackReason = reason;
        SetBackendStatus("GDI BitBlt 回退" + (string.IsNullOrWhiteSpace(reason) ? "" : "：" + reason));
    }

    private void SetBackendStatus(string status)
    {
        var changed = false;
        lock (_lock)
        {
            if (_lastBackendStatus != status) { _lastBackendStatus = status; changed = true; }
        }
        if (changed) BackendStatusChanged?.Invoke(status);
    }

    private static bool SameDisplay(DisplayInfo? a, DisplayInfo b)
    {
        if (a is null) return false;
        if (!string.IsNullOrEmpty(a.UUID) && a.UUID.Equals(b.UUID, StringComparison.OrdinalIgnoreCase)) return true;
        return Math.Abs(a.Bounds.X - b.Bounds.X) < 1 && Math.Abs(a.Bounds.Y - b.Bounds.Y) < 1 &&
               a.PixelWidth == b.PixelWidth && a.PixelHeight == b.PixelHeight;
    }

    private CaptureFrame BuildFrameFromBgra(WgcFrame frame, DisplayInfo display, IReadOnlyList<DisplayInfo> displays,
        PointD? cursor, bool includeCursor, int maxLongEdge, double jpegQuality)
    {
        var w = frame.Width;
        var h = frame.Height;
        var (outW, outH) = CaptureGeometry.FitWithin(w, h, maxLongEdge);
        var jpeg = EncodeJpeg(frame.Bgra, w, h, outW, outH, Math.Clamp(jpegQuality, 0.1, 1.0));
        var currentDisplay = display with { PixelWidth = w, PixelHeight = h };
        var ctx = new ScreenshotContext
        {
            Display = currentDisplay,
            ImageWidth = outW,
            ImageHeight = outH,
            CursorLocation = cursor,
            CursorOnSelectedDisplay = cursor is PointD p && DisplaySelector.Contains(p, display.Bounds),
            Displays = displays
        };
        return new CaptureFrame
        {
            Jpeg = jpeg,
            PixelWidth = outW,
            PixelHeight = outH,
            Context = ctx,
            Fingerprint = frame.Fingerprint
        };
    }

    /// <summary>
    /// 为 MP4 录制抓取所选显示器的原始 BGRA 像素（WGC 最新帧优先，失败回退 GDI BitBlt 原始缓冲，不经过 JPEG）。
    /// 输出尺寸为所选显示器物理像素；多屏负坐标由显示器 bounds 决定。
    /// </summary>
    public bool TryCaptureBgra(DisplaySelectionMode mode, string displayUUID, bool includeCursor,
        out byte[] bgra, out int width, out int height)
    {
        bgra = Array.Empty<byte>();
        width = 0;
        height = 0;
        try
        {
            var displays = GetDisplays();
            var cursor = GetCursorPosition();
            var display = DisplaySelector.Select(mode, displayUUID, cursor, displays);
            if (display is null) return false;

            if (_wgc.TryGetLatest(TimeSpan.FromMilliseconds(1200), out var live) && live is not null &&
                SameDisplay(_wgc.CurrentDisplay, display))
            {
                bgra = live.Bgra;
                width = live.Width;
                height = live.Height;
                return width > 0 && height > 0;
            }

            var backend = _backend;
            if (backend != CaptureBackend.Gdi && !_wgc.IsRunning && WgcCaptureService.IsSupported() &&
                DateTimeOffset.UtcNow >= _wgcOneShotCooldownUntil)
            {
                if (TryCaptureWgcOneShot(display, includeCursor, out var wgcFrame, out var reason) &&
                    wgcFrame is not null)
                {
                    bgra = wgcFrame.Bgra;
                    width = wgcFrame.Width;
                    height = wgcFrame.Height;
                    return width > 0 && height > 0;
                }
                if (!string.IsNullOrEmpty(reason))
                {
                    _wgcOneShotCooldownUntil = DateTimeOffset.UtcNow.AddSeconds(15);
                    ReportFallback(reason);
                }
            }

            var pixels = GrabGdiBgra(display, cursor, includeCursor, out width, out height);
            bgra = pixels;
            return width > 0 && height > 0;
        }
        catch (Exception ex)
        {
            CaptureError?.Invoke("录制抓帧失败：" + ex.Message);
            return false;
        }
    }

    private static byte[] GrabGdiBgra(DisplayInfo display, PointD? cursor, bool includeCursor, out int w, out int h)
    {
        var bounds = display.Bounds;
        w = (int)Math.Max(1, Math.Round(bounds.Width));
        h = (int)Math.Max(1, Math.Round(bounds.Height));
        var width = w;
        var height = h;
        var screenDc = GetDC(IntPtr.Zero);
        var memDc = CreateCompatibleDC(screenDc);
        var hbm = CreateCompatibleBitmap(screenDc, width, height);
        var old = SelectObject(memDc, hbm);
        try
        {
            if (!BitBlt(memDc, 0, 0, width, height, screenDc, (int)Math.Round(bounds.X), (int)Math.Round(bounds.Y), SRCCOPY | CAPTUREBLT))
                throw new InvalidOperationException($"BitBlt 抓屏失败（Win32 错误 {Marshal.GetLastWin32Error()}）");
            if (includeCursor && cursor is PointD cp && DisplaySelector.Contains(cp, bounds))
            {
                try
                {
                    if (GetCursorInfo(out var ci) && (ci.flags & 1) != 0 && ci.hCursor != IntPtr.Zero)
                    {
                        var ox = 0;
                        var oy = 0;
                        if (GetIconInfo(ci.hCursor, out var iconInfo))
                        {
                            ox = iconInfo.xHotspot;
                            oy = iconInfo.yHotspot;
                            if (iconInfo.hbmMask != IntPtr.Zero) DeleteObject(iconInfo.hbmMask);
                            if (iconInfo.hbmColor != IntPtr.Zero) DeleteObject(iconInfo.hbmColor);
                        }
                        var dx = (int)Math.Round(cp.X - bounds.X) - ox;
                        var dy = (int)Math.Round(cp.Y - bounds.Y) - oy;
                        DrawIconEx(memDc, dx, dy, ci.hCursor, 0, 0, 0, IntPtr.Zero, 3);
                    }
                }
                catch { }
            }
            var bmi = new BITMAPINFO
            {
                bmiHeader = new BITMAPINFOHEADER
                {
                    biSize = (uint)Marshal.SizeOf<BITMAPINFOHEADER>(),
                    biWidth = width,
                    biHeight = -height,
                    biPlanes = 1,
                    biBitCount = 32,
                    biCompression = BI_RGB
                },
                bmiColors = new uint[3]
            };
            var pixels = new byte[width * height * 4];
            var lines = GetDIBits(memDc, hbm, 0, (uint)height, pixels, ref bmi, DIB_RGB_COLORS);
            if (lines == 0) throw new InvalidOperationException("GetDIBits 读取像素失败");
            return pixels;
        }
        finally
        {
            SelectObject(memDc, old);
            DeleteObject(hbm);
            DeleteDC(memDc);
            ReleaseDC(IntPtr.Zero, screenDc);
        }
    }

    private CaptureFrame CaptureGdi(DisplayInfo display, IReadOnlyList<DisplayInfo> displays, PointD? cursor,
        bool includeCursor, int maxLongEdge, double jpegQuality)
    {
        var bounds = display.Bounds;
        var pixels = GrabGdiBgra(display, cursor, includeCursor, out var w, out var h);
        var fingerprint = FrameFingerprint.FromBgra(pixels, w, h, w * 4);

        var (outW, outH) = CaptureGeometry.FitWithin(w, h, maxLongEdge);
        var jpeg = EncodeJpeg(pixels, w, h, outW, outH, Math.Clamp(jpegQuality, 0.1, 1.0));

        var currentDisplay = display with { PixelWidth = w, PixelHeight = h };
        var ctx = new ScreenshotContext
        {
            Display = currentDisplay,
            ImageWidth = outW,
            ImageHeight = outH,
            CursorLocation = cursor,
            CursorOnSelectedDisplay = cursor is PointD p && DisplaySelector.Contains(p, bounds),
            Displays = displays
        };
        return new CaptureFrame
        {
            Jpeg = jpeg,
            PixelWidth = outW,
            PixelHeight = outH,
            Context = ctx,
            Fingerprint = fingerprint
        };
    }

    private static byte[] EncodeJpeg(byte[] bgra, int srcW, int srcH, int outW, int outH, double quality)
    {
        using var src = new Bitmap(srcW, srcH, PixelFormat.Format32bppArgb);
        var rect = new Rectangle(0, 0, srcW, srcH);
        var data = src.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
        try
        {
            for (var y = 0; y < srcH; y++)
            {
                Marshal.Copy(bgra, y * srcW * 4, data.Scan0 + y * data.Stride, srcW * 4);
            }
        }
        finally { src.UnlockBits(data); }

        Bitmap output;
        if (outW == srcW && outH == srcH)
        {
            output = src;
        }
        else
        {
            output = new Bitmap(outW, outH, PixelFormat.Format24bppRgb);
            using var g = Graphics.FromImage(output);
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.CompositingQuality = CompositingQuality.HighSpeed;
            g.DrawImage(src, new Rectangle(0, 0, outW, outH));
        }
        try
        {
            using var ms = new MemoryStream();
            var codec = ImageCodecInfo.GetImageEncoders().FirstOrDefault(c => c.FormatID == ImageFormat.Jpeg.Guid)
                ?? throw new InvalidOperationException("系统缺少 JPEG 编码器");
            using var parameters = new EncoderParameters(1);
            parameters.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, (long)Math.Round(quality * 100));
            output.Save(ms, codec, parameters);
            var bytes = ms.ToArray();
            if (bytes.Length == 0) throw new InvalidOperationException("JPEG 编码结果为空");
            return bytes;
        }
        finally
        {
            if (!ReferenceEquals(output, src)) output.Dispose();
        }
    }

    public void ConfigureContinuous(bool enabled, int fps, int maxEdge, double quality,
        DisplaySelectionMode mode, string displayUuid, bool includeCursor, CaptureBackend backend = CaptureBackend.Auto)
    {
        lock (_lock)
        {
            _captureFps = Math.Clamp(fps, 1, 10);
            _maxEdge = Math.Clamp(maxEdge, 320, 2560);
            _quality = Math.Clamp(quality, 0.1, 1.0);
            _mode = mode;
            _displayUuid = displayUuid;
            _includeCursor = includeCursor;
            _backend = backend;
            if (!enabled) { StopContinuousLocked(); return; }
        }
        if (enabled) StartContinuous(includeCursor);
    }

    public void StartContinuous(bool includeCursor)
    {
        lock (_lock)
        {
            if (_loopTask is { IsCompleted: false }) return;
            _loopCts = new CancellationTokenSource();
            var ct = _loopCts.Token;
        }
        if (_backend != CaptureBackend.Gdi && WgcCaptureService.IsSupported())
        {
            if (TryStartWgcLocked(out var reason))
            {
                SetBackendStatus("WGC 连续采集");
                StartWgcWatchdog();
                return;
            }
            ReportFallback(reason);
        }
        else if (_backend == CaptureBackend.Wgc && !WgcCaptureService.IsSupported())
        {
            ReportFallback("当前系统不支持 WGC");
        }
        else
        {
            SetBackendStatus(_backend == CaptureBackend.Gdi ? "GDI BitBlt（用户选择）" : "GDI BitBlt 连续缓存");
        }
        StartGdiLoop();
    }

    private bool TryStartWgcLocked(out string reason)
    {
        var displays = GetDisplays();
        var cursor = GetCursorPosition();
        var display = DisplaySelector.Select(_mode, _displayUuid, cursor, displays);
        if (display is null) { reason = "没有可选显示器"; return false; }
        var ok = _wgc.TryStart(display, _includeCursor, out reason);
        return ok;
    }

    private void StartWgcWatchdog()
    {
        var ct = _loopCts!.Token;
        _loopTask = Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                try
                {
                    await Task.Delay(350, ct).ConfigureAwait(false);
                    var needRestart = false;
                    string reason = "";
                    lock (_lock)
                    {
                        var displays = GetDisplays();
                        var cursor = GetCursorPosition();
                        var desired = DisplaySelector.Select(_mode, _displayUuid, cursor, displays);
                        if (desired is null) continue;
                        if (!_wgc.IsRunning) needRestart = true;
                        else if (!SameDisplay(_wgc.CurrentDisplay, desired)) { _wgc.Stop(); needRestart = true; }
                        if (needRestart)
                        {
                            if (!_wgc.TryStart(desired, _includeCursor, out reason))
                            {
                                // WGC 运行中失败：回退 GDI 连续缓存
                                SetBackendStatus("GDI BitBlt 回退" + (string.IsNullOrWhiteSpace(reason) ? "" : "：" + reason));
                                StartGdiLoop();
                                return;
                            }
                            SetBackendStatus("WGC 连续采集");
                        }
                    }
                }
                catch (OperationCanceledException) { break; }
                catch (Exception ex)
                {
                    CaptureError?.Invoke("WGC 监控：" + ex.Message);
                }
            }
            _wgc.Stop();
        }, ct);
    }

    private void StartGdiLoop()
    {
        var ct = _loopCts?.Token ?? CancellationToken.None;
        if (_loopTask is { IsCompleted: false }) return;
        _loopTask = Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                try
                {
                    DisplaySelectionMode mode;
                    string uuid;
                    bool cursor;
                    int edge;
                    double quality;
                    lock (_lock) { mode = _mode; uuid = _displayUuid; cursor = _includeCursor; edge = _maxEdge; quality = _quality; }
                    var frame = Capture(mode, uuid, cursor, edge, quality);
                    lock (_lock)
                    {
                        _latestFrame = frame;
                        _latestAt = DateTimeOffset.UtcNow;
                    }
                }
                catch (Exception ex)
                {
                    CaptureError?.Invoke(ex.Message);
                }
                var delay = 1000 / Math.Max(1, _captureFps);
                try { await Task.Delay(delay, ct).ConfigureAwait(false); }
                catch (OperationCanceledException) { break; }
            }
        }, ct);
    }

    public void StopContinuous()
    {
        lock (_lock) StopContinuousLocked();
        _wgc.Stop();
    }

    private void StopContinuousLocked()
    {
        try { _loopCts?.Cancel(); } catch { }
        _loopCts?.Dispose();
        _loopCts = null;
        _loopTask = null;
        _latestFrame = null;
    }

    public bool TryGetLatestFrame(TimeSpan maxAge, out CaptureFrame? frame)
    {
        if (_wgc.TryGetLatest(maxAge, out var wgcFrame) && wgcFrame is not null)
        {
            try
            {
                DisplaySelectionMode mode;
                string uuid;
                bool includeCursor;
                int edge;
                double quality;
                lock (_lock)
                {
                    mode = _mode; uuid = _displayUuid; includeCursor = _includeCursor; edge = _maxEdge; quality = _quality;
                }
                var displays = GetDisplays();
                var cursor = GetCursorPosition();
                var display = DisplaySelector.Select(mode, uuid, cursor, displays);
                if (display is not null && SameDisplay(_wgc.CurrentDisplay, display))
                {
                    frame = BuildFrameFromBgra(wgcFrame, display, displays, cursor, includeCursor, edge, quality);
                    return true;
                }
            }
            catch { }
        }
        lock (_lock)
        {
            if (_latestFrame is not null && DateTimeOffset.UtcNow - _latestAt <= maxAge)
            {
                frame = _latestFrame;
                return true;
            }
            frame = null;
            return false;
        }
    }

    public void Dispose()
    {
        StopContinuous();
        _wgc.Dispose();
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CURSORINFO
    {
        public int cbSize;
        public int flags;
        public IntPtr hCursor;
        public POINT ptScreenPos;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ICONINFO
    {
        public bool fIcon;
        public int xHotspot;
        public int yHotspot;
        public IntPtr hbmMask;
        public IntPtr hbmColor;
    }

    [DllImport("user32.dll")] private static extern bool GetCursorInfo(out CURSORINFO info);
    [DllImport("user32.dll")] private static extern bool GetIconInfo(IntPtr hIcon, out ICONINFO info);
    [DllImport("user32.dll")] private static extern bool DrawIconEx(IntPtr hdc, int x, int y, IntPtr hIcon, int cx, int cy, int step, IntPtr flickerFree, int flags);
}
