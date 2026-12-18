using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using SkydiveRE.Core;
using static SkydiveRE.Windows.Native.Win32;

namespace SkydiveRE.Windows.Native;

/// <summary>
/// 屏幕抓取实现：GDI BitBlt（兼容性好、无 WGC 会话授权初始化失败问题）+ Per-Monitor DPI 物理坐标。
/// 连续感知采用后台增量抓帧缓存；WGC/DXGI 连续流预留为后续优化（见 docs/WINDOWS_PORT.md）。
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

    public event Action<string>? CaptureError;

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
                list.Add(new DisplayInfo
                {
                    DisplayID = device.Length > 0 ? device : "display-" + hash,
                    UUID = device.Length > 0 ? device : "uuid-" + hash.ToString("x8"),
                    IsMain = isMain,
                    Bounds = new RectD(b.Left, b.Top, Math.Max(1, b.Right - b.Left), Math.Max(1, b.Bottom - b.Top)),
                    Scale = 1,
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
        var bounds = display.Bounds;
        var w = (int)Math.Max(1, Math.Round(bounds.Width));
        var h = (int)Math.Max(1, Math.Round(bounds.Height));
        var screenDc = GetDC(IntPtr.Zero);
        var memDc = CreateCompatibleDC(screenDc);
        var hbm = CreateCompatibleBitmap(screenDc, w, h);
        var old = SelectObject(memDc, hbm);
        try
        {
            if (!BitBlt(memDc, 0, 0, w, h, screenDc, (int)Math.Round(bounds.X), (int)Math.Round(bounds.Y), SRCCOPY | CAPTUREBLT))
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
                    biWidth = w,
                    biHeight = -h,
                    biPlanes = 1,
                    biBitCount = 32,
                    biCompression = BI_RGB
                },
                bmiColors = new uint[3]
            };
            var pixels = new byte[w * h * 4];
            var lines = GetDIBits(memDc, hbm, 0, (uint)h, pixels, ref bmi, DIB_RGB_COLORS);
            if (lines == 0) throw new InvalidOperationException("GetDIBits 读取像素失败");
            var fingerprint = FrameFingerprint.FromBgra(pixels, w, h, w * 4);

            var targetEdge = Math.Clamp(maxLongEdge <= 0 ? 1280 : maxLongEdge, 320, 4096);
            var scale = Math.Min(1.0, (double)targetEdge / Math.Max(w, h));
            var outW = Math.Max(1, (int)Math.Round(w * scale));
            var outH = Math.Max(1, (int)Math.Round(h * scale));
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
        finally
        {
            SelectObject(memDc, old);
            DeleteObject(hbm);
            DeleteDC(memDc);
            ReleaseDC(IntPtr.Zero, screenDc);
        }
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
        DisplaySelectionMode mode, string displayUuid, bool includeCursor)
    {
        lock (_lock)
        {
            _captureFps = Math.Clamp(fps, 1, 10);
            _maxEdge = Math.Clamp(maxEdge, 320, 2560);
            _quality = Math.Clamp(quality, 0.1, 1.0);
            _mode = mode;
            _displayUuid = displayUuid;
            _includeCursor = includeCursor;
            if (!enabled) { StopContinuousLocked(); return; }
        }
        if (enabled) StartContinuous(default);
    }

    public void StartContinuous(bool includeCursor)
    {
        lock (_lock)
        {
            if (_loopTask is { IsCompleted: false }) return;
            _loopCts = new CancellationTokenSource();
            var ct = _loopCts.Token;
            _loopTask = Task.Run(async () =>
            {
                while (!ct.IsCancellationRequested)
                {
                    try
                    {
                        var frame = Capture(_mode, _displayUuid, _includeCursor, _maxEdge, _quality);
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
    }

    public void StopContinuous()
    {
        lock (_lock) StopContinuousLocked();
    }

    private void StopContinuousLocked()
    {
        try { _loopCts?.Cancel(); } catch { }
        _loopCts?.Dispose();
        _loopCts = null;
        _loopTask = null;
    }

    public bool TryGetLatestFrame(TimeSpan maxAge, out CaptureFrame? frame)
    {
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

    public void Dispose() => StopContinuous();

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
