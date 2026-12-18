namespace SkydiveRE.Core;

/// <summary>16x16 灰度缩略图指纹：用于判断界面是否真的变化。</summary>
public sealed class FrameFingerprint
{
    public int Width { get; }
    public int Height { get; }
    public IReadOnlyList<byte> Grid { get; }
    public int GridSize { get; }

    public FrameFingerprint(int width, int height, IReadOnlyList<byte> grid, int gridSize)
    {
        Width = width;
        Height = height;
        Grid = grid;
        GridSize = gridSize;
    }

    /// <summary>从 BGRA8888 像素计算指纹（与具体屏幕抓取实现解耦，便于单测）。</summary>
    public static FrameFingerprint FromBgra(byte[] bgra, int width, int height, int stride, int gridSize = 16)
    {
        var n = Math.Max(1, gridSize);
        var grid = new byte[n * n];
        if (width <= 0 || height <= 0 || stride < width * 4) return new FrameFingerprint(width, height, grid, n);
        for (var gy = 0; gy < n; gy++)
        for (var gx = 0; gx < n; gx++)
        {
            var x0 = gx * width / n;
            var x1 = Math.Max(x0 + 1, (gx + 1) * width / n);
            var y0 = gy * height / n;
            var y1 = Math.Max(y0 + 1, (gy + 1) * height / n);
            double sum = 0;
            var count = 0;
            for (var y = y0; y < Math.Min(y1, height); y += Math.Max(1, (y1 - y0) / 4))
            for (var x = x0; x < Math.Min(x1, width); x += Math.Max(1, (x1 - x0) / 4))
            {
                var i = y * stride + x * 4;
                if (i + 2 >= bgra.Length) continue;
                var b = bgra[i];
                var g = bgra[i + 1];
                var r = bgra[i + 2];
                sum += 0.299 * r + 0.587 * g + 0.114 * b;
                count++;
            }
            grid[gy * n + gx] = (byte)Math.Clamp((int)Math.Round(count > 0 ? sum / count : 0), 0, 255);
        }
        return new FrameFingerprint(width, height, grid, n);
    }

    public double MeanAbsoluteDifference(FrameFingerprint other)
    {
        if (Grid.Count == 0 || Grid.Count != other.Grid.Count) return 255;
        var total = 0;
        for (var i = 0; i < Grid.Count; i++) total += Math.Abs(Grid[i] - other.Grid[i]);
        return (double)total / Grid.Count;
    }

    public bool IsChanged(FrameFingerprint other, double threshold = 6.0)
    {
        if (Width <= 0 || Height <= 0 || other.Width <= 0 || other.Height <= 0) return true;
        var ra = (double)Width / Height;
        var rb = (double)other.Width / other.Height;
        if (Math.Abs(ra - rb) > 0.05) return true;
        return MeanAbsoluteDifference(other) > threshold;
    }
}
