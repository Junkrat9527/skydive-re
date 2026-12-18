using System.Runtime.InteropServices;
using SkydiveRE.Core;
using Vortice.Direct3D;
using Vortice.Direct3D11;
using Vortice.DXGI;
using Windows.Graphics;
using Windows.Graphics.Capture;
using Windows.Graphics.DirectX;
using Windows.Graphics.DirectX.Direct3D11;
using static SkydiveRE.Windows.Native.Win32;

namespace SkydiveRE.Windows.Native;

public sealed class WgcFrame
{
    public byte[] Bgra { get; init; } = Array.Empty<byte>();
    public int Width { get; init; }
    public int Height { get; init; }
    public long Sequence { get; init; }
    public DateTimeOffset CapturedAt { get; init; }
    public bool Changed { get; init; }
    public double Difference { get; init; }
    public FrameFingerprint? Fingerprint { get; init; }
}

/// <summary>
/// Windows.Graphics.Capture (WGC) 连续采集：按显示器创建捕获会话，D3D11 读回最新帧（BGRA），
/// 支持包含光标、变化检测指纹、跟随鼠标切换显示器、受保护内容/初始化失败时由上层回退 GDI。
/// 需要 Windows 10 1803+（GraphicsCaptureSession.IsSupported）。
/// </summary>
public sealed class WgcCaptureService : IDisposable
{
    private static readonly Guid IID_IGraphicsCaptureItemInterop = new("3628e81b-3cac-4c60-b7f4-23ce0e0c3356");
    private static readonly Guid IID_IGraphicsCaptureItem = new("79c3f95b-31f7-4ec2-a464-632ef5d30760");
    private static readonly Guid IID_ID3D11Texture2D = new("6f15aaf2-d208-4e89-9ab4-489535d34f9c");

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int CreateForMonitorDelegate(IntPtr thisPtr, IntPtr monitor, ref Guid iid, out IntPtr item);

    [DllImport("d3d11.dll")]
    private static extern int CreateDirect3D11DeviceFromDXGIDevice(IntPtr dxgiDevice, out IntPtr graphicsDevice);

    [DllImport("combase.dll", CharSet = CharSet.Unicode)]
    private static extern int WindowsCreateString(string source, int length, out IntPtr hstring);

    [DllImport("combase.dll")]
    private static extern int WindowsDeleteString(IntPtr hstring);

    private readonly object _lock = new();
    private readonly FrameChangeDetector _changeDetector = new(6.0);
    private ID3D11Device? _device;
    private ID3D11DeviceContext? _context;
    private IDirect3DDevice? _winrtDevice;
    private ID3D11Texture2D? _staging;
    private int _stagingWidth;
    private int _stagingHeight;
    private Direct3D11CaptureFramePool? _pool;
    private GraphicsCaptureSession? _session;
    private DisplayInfo? _display;
    private bool _includeCursor;
    private long _sequence;
    private WgcFrame? _latest;
    private bool _running;
    private string _lastError = "";

    public bool IsRunning { get { lock (_lock) return _running; } }
    public DisplayInfo? CurrentDisplay { get { lock (_lock) return _display; } }
    public string LastError { get { lock (_lock) return _lastError; } }
    public event Action<string>? Error;

    public static bool IsSupported()
    {
        try
        {
            if (Environment.OSVersion.Platform != PlatformID.Win32NT) return false;
            return GraphicsCaptureSession.IsSupported();
        }
        catch { return false; }
    }

    public bool TryStart(DisplayInfo display, bool includeCursor, out string error)
    {
        error = "";
        Stop();
        try
        {
            if (!IsSupported())
            {
                error = "当前 Windows 版本不支持 Windows.Graphics.Capture";
                return false;
            }
            var monitor = FindMonitor(display);
            if (monitor == IntPtr.Zero)
            {
                error = "未找到目标显示器的 HMONITOR";
                return false;
            }
            EnsureDevice();
            var item = CreateItemForMonitor(monitor);
            if (item is null)
            {
                error = "GraphicsCaptureItem 创建失败（可能受保护内容或权限限制）";
                return false;
            }
            lock (_lock)
            {
                _display = display;
                _includeCursor = includeCursor;
                _changeDetector.Reset();
                _sequence = 0;
                _latest = null;
            }
            CreateSession(item);
            lock (_lock) _running = true;
            return true;
        }
        catch (Exception ex)
        {
            error = "WGC 启动失败：" + ex.Message;
            lock (_lock) _lastError = error;
            Stop();
            return false;
        }
    }

    public void Stop()
    {
        Direct3D11CaptureFramePool? pool;
        GraphicsCaptureSession? session;
        lock (_lock)
        {
            _running = false;
            pool = _pool; _pool = null;
            session = _session; _session = null;
            _staging?.Dispose(); _staging = null;
            _stagingWidth = 0; _stagingHeight = 0;
        }
        try { if (pool is not null) pool.FrameArrived -= OnFrameArrived; } catch { }
        try { session?.Dispose(); } catch { }
        try { pool?.Dispose(); } catch { }
    }

    private void EnsureDevice()
    {
        lock (_lock)
        {
            if (_device is not null && _winrtDevice is not null) return;
            var levels = new[]
            {
                FeatureLevel.Level_11_1, FeatureLevel.Level_11_0, FeatureLevel.Level_10_1, FeatureLevel.Level_10_0
            };
            var result = D3D11.D3D11CreateDevice(IntPtr.Zero, DriverType.Hardware, DeviceCreationFlags.BgraSupport,
                levels, out var device, out var context);
            if (result.Failure)
            {
                var fallbackLevels = new[] { FeatureLevel.Level_11_0, FeatureLevel.Level_10_1, FeatureLevel.Level_10_0 };
                result = D3D11.D3D11CreateDevice(IntPtr.Zero, DriverType.Hardware, DeviceCreationFlags.BgraSupport,
                    fallbackLevels, out device, out context);
            }
            if (result.Failure) throw new InvalidOperationException("D3D11CreateDevice 失败：" + result);
            var dxgiDevice = device.QueryInterface<IDXGIDevice>();
            try
            {
                var hr = CreateDirect3D11DeviceFromDXGIDevice(dxgiDevice.NativePointer, out var graphicsDevice);
                if (hr < 0) throw new InvalidOperationException($"CreateDirect3D11DeviceFromDXGIDevice 失败 0x{hr:X8}");
                var winrt = WinRT.MarshalInterface<IDirect3DDevice>.FromAbi(graphicsDevice);
                WinRT.MarshalInterface<IDirect3DDevice>.DisposeAbi(graphicsDevice);
                _device = device;
                _context = context;
                _winrtDevice = winrt;
            }
            finally
            {
                dxgiDevice.Dispose();
            }
        }
    }

    private static GraphicsCaptureItem? CreateItemForMonitor(IntPtr monitor)
    {
        IntPtr hstring = IntPtr.Zero;
        try
        {
            const string className = "Windows.Graphics.Capture.GraphicsCaptureItem";
            var hr = WindowsCreateString(className, className.Length, out hstring);
            if (hr < 0) return null;
            var factoryGuid = IID_IGraphicsCaptureItemInterop;
            hr = RoGetActivationFactory(hstring, ref factoryGuid, out var factory);
            if (hr < 0 || factory == IntPtr.Zero) return null;
            try
            {
                var vtable = Marshal.ReadIntPtr(factory);
                var fnPtr = Marshal.ReadIntPtr(vtable, 4 * IntPtr.Size); // IUnknown(3) + CreateForWindow(1) -> CreateForMonitor
                var createForMonitor = Marshal.GetDelegateForFunctionPointer<CreateForMonitorDelegate>(fnPtr);
                var itemGuid = IID_IGraphicsCaptureItem;
                hr = createForMonitor(factory, monitor, ref itemGuid, out var itemPtr);
                if (hr < 0 || itemPtr == IntPtr.Zero) return null;
                var item = WinRT.MarshalInterface<GraphicsCaptureItem>.FromAbi(itemPtr);
                WinRT.MarshalInterface<GraphicsCaptureItem>.DisposeAbi(itemPtr);
                return item;
            }
            finally
            {
                Marshal.Release(factory);
            }
        }
        finally
        {
            if (hstring != IntPtr.Zero) WindowsDeleteString(hstring);
        }
    }

    [DllImport("combase.dll")]
    private static extern int RoGetActivationFactory(IntPtr activatableClassId, ref Guid iid, out IntPtr factory);

    private void CreateSession(GraphicsCaptureItem item)
    {
        IDirect3DDevice winrtDevice;
        lock (_lock) winrtDevice = _winrtDevice ?? throw new InvalidOperationException("D3D11 设备未初始化");
        var size = item.Size;
        var pool = Direct3D11CaptureFramePool.CreateFreeThreaded(
            winrtDevice, DirectXPixelFormat.B8G8R8A8UIntNormalized, 2, size);
        pool.FrameArrived += OnFrameArrived;
        var session = pool.CreateCaptureSession(item);
        try { session.IsCursorCaptureEnabled = _includeCursor; } catch { }
        lock (_lock)
        {
            _pool = pool;
            _session = session;
        }
        session.StartCapture();
    }

    private void OnFrameArrived(Direct3D11CaptureFramePool sender, object args)
    {
        try
        {
            using var frame = sender.TryGetNextFrame();
            if (frame is null) return;
            var width = frame.ContentSize.Width;
            var height = frame.ContentSize.Height;
            if (width <= 0 || height <= 0) return;
            var bgra = CopyFrameToBgra(frame.Surface, width, height);
            if (bgra is null) return;
            var fingerprint = FrameFingerprint.FromBgra(bgra, width, height, width * 4);
            bool changed;
            double diff;
            lock (_lock)
            {
                var eval = _changeDetector.Evaluate(fingerprint);
                changed = eval.Changed;
                diff = eval.Difference;
                _sequence++;
                _latest = new WgcFrame
                {
                    Bgra = bgra,
                    Width = width,
                    Height = height,
                    Sequence = _sequence,
                    CapturedAt = DateTimeOffset.UtcNow,
                    Changed = changed,
                    Difference = diff,
                    Fingerprint = fingerprint
                };
            }
        }
        catch (Exception ex)
        {
            lock (_lock) _lastError = "WGC 帧回调失败：" + ex.Message;
            Error?.Invoke(_lastError);
        }
    }

    private byte[]? CopyFrameToBgra(IDirect3DSurface surface, int width, int height)
    {
        ID3D11Device device;
        ID3D11DeviceContext context;
        lock (_lock)
        {
            device = _device ?? throw new InvalidOperationException("D3D11 设备未初始化");
            context = _context ?? throw new InvalidOperationException("D3D11 上下文未初始化");
            if (_staging is null || _stagingWidth != width || _stagingHeight != height)
            {
                _staging?.Dispose();
                var desc = new Texture2DDescription
                {
                    Width = (uint)width,
                    Height = (uint)height,
                    MipLevels = 1,
                    ArraySize = 1,
                    Format = Format.B8G8R8A8_UNorm,
                    SampleDescription = new SampleDescription(1, 0),
                    Usage = ResourceUsage.Staging,
                    BindFlags = BindFlags.None,
                    CPUAccessFlags = CpuAccessFlags.Read,
                    MiscFlags = ResourceOptionFlags.None
                };
                _staging = device.CreateTexture2D(desc);
                _stagingWidth = width;
                _stagingHeight = height;
            }
        }
        var abi = WinRT.MarshalInterface<IDirect3DSurface>.FromManaged(surface);
        if (abi == IntPtr.Zero) return null;
        try
        {
            var iid = IID_ID3D11Texture2D;
            var hr = Marshal.QueryInterface(abi, ref iid, out var texturePtr);
            if (hr < 0 || texturePtr == IntPtr.Zero) return null;
            using var sourceTexture = new ID3D11Texture2D(texturePtr);
            lock (_lock)
            {
                var staging = _staging;
                if (staging is null) return null;
                context.CopyResource(staging, sourceTexture);
                var mapped = context.Map(staging, 0, MapMode.Read, Vortice.Direct3D11.MapFlags.None);
                try
                {
                    var bgra = new byte[width * height * 4];
                    var rowBytes = width * 4;
                    var rowPitch = (int)mapped.RowPitch;
                    for (var y = 0; y < height; y++)
                    {
                        var src = IntPtr.Add(mapped.DataPointer, y * rowPitch);
                        Marshal.Copy(src, bgra, y * rowBytes, rowBytes);
                    }
                    return bgra;
                }
                finally
                {
                    context.Unmap(staging, 0);
                }
            }
        }
        finally
        {
            WinRT.MarshalInterface<IDirect3DSurface>.DisposeAbi(abi);
        }
    }

    public bool TryGetLatest(TimeSpan maxAge, out WgcFrame? frame)
    {
        lock (_lock)
        {
            if (_latest is not null && DateTimeOffset.UtcNow - _latest.CapturedAt <= maxAge)
            {
                frame = _latest;
                return true;
            }
            frame = null;
            return false;
        }
    }

    public bool WaitForFrame(TimeSpan timeout, out WgcFrame? frame)
    {
        var deadline = DateTimeOffset.UtcNow + timeout;
        while (DateTimeOffset.UtcNow < deadline)
        {
            if (TryGetLatest(TimeSpan.FromSeconds(5), out frame) && frame is not null) return true;
            Thread.Sleep(15);
        }
        frame = null;
        return false;
    }

    private static IntPtr FindMonitor(DisplayInfo display)
    {
        var match = IntPtr.Zero;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hMonitor, IntPtr hdc, ref RECT rect, IntPtr data) =>
        {
            var info = new MONITORINFOEX { cbSize = Marshal.SizeOf<MONITORINFOEX>() };
            if (GetMonitorInfo(hMonitor, ref info))
            {
                var device = (info.szDevice ?? "").TrimEnd('\0');
                var b = info.rcMonitor;
                var sameBounds = b.Left == (int)Math.Round(display.Bounds.X) && b.Top == (int)Math.Round(display.Bounds.Y) &&
                                 (b.Right - b.Left) == display.PixelWidth && (b.Bottom - b.Top) == display.PixelHeight;
                if (device.Equals(display.DisplayID, StringComparison.OrdinalIgnoreCase) || sameBounds)
                {
                    match = hMonitor;
                    return false;
                }
            }
            return true;
        }, IntPtr.Zero);
        if (match != IntPtr.Zero) return match;
        var rect = new RECT
        {
            Left = (int)Math.Round(display.Bounds.X),
            Top = (int)Math.Round(display.Bounds.Y),
            Right = (int)Math.Round(display.Bounds.X + display.Bounds.Width),
            Bottom = (int)Math.Round(display.Bounds.Y + display.Bounds.Height)
        };
        return MonitorFromRect(ref rect, 2);
    }

    public void Dispose() => Stop();
}
