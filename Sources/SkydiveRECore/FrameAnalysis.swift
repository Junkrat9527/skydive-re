import Foundation
import CoreGraphics
import ImageIO

/// 16x16 灰度缩略图指纹，用于变化门控（跳过无变化帧）。
public struct FrameFingerprint: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let grid: [UInt8]
    public let gridSize: Int

    public init(width: Int, height: Int, grid: [UInt8], gridSize: Int) {
        self.width = width
        self.height = height
        self.grid = grid
        self.gridSize = gridSize
    }

    public static func compute(from cgImage: CGImage, gridSize: Int = 16) -> FrameFingerprint {
        let n = max(1, gridSize)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: n,
                height: n,
                bitsPerComponent: 8,
                bytesPerRow: n * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else {
            return FrameFingerprint(width: cgImage.width, height: cgImage.height, grid: [UInt8](repeating: 0, count: n * n), gridSize: n)
        }
        var grid = [UInt8](repeating: 0, count: n * n)
        for i in 0..<(n * n) {
            let r = Double(bytes[i * 4])
            let g = Double(bytes[i * 4 + 1])
            let b = Double(bytes[i * 4 + 2])
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            grid[i] = UInt8(max(0, min(255, Int(lum.rounded()))))
        }
        return FrameFingerprint(width: cgImage.width, height: cgImage.height, grid: grid, gridSize: n)
    }

    public func meanAbsoluteDifference(to other: FrameFingerprint) -> Double {
        guard !grid.isEmpty, grid.count == other.grid.count else { return 255 }
        var total = 0
        for i in 0..<grid.count {
            total += abs(Int(grid[i]) - Int(other.grid[i]))
        }
        return Double(total) / Double(grid.count)
    }

    public func isChanged(comparedTo other: FrameFingerprint, threshold: Double = 6.0) -> Bool {
        guard width > 0, height > 0, other.width > 0, other.height > 0 else { return true }
        let ratioA = Double(width) / Double(height)
        let ratioB = Double(other.width) / Double(other.height)
        if abs(ratioA - ratioB) > 0.05 { return true }
        return meanAbsoluteDifference(to: other) > threshold
    }
}

public struct ScreenChangeResult: Sendable {
    public let image: CapturedImage
    public let diff: Double
    public let changed: Bool
}

/// 基于现有 ScreenCaptureKit 单帧抓取的定时轮询 + 指纹门控。
/// （不常驻 SCStream，按 interval 抓帧，画面无变化时跳过，避免无谓的模型请求。）
public enum ScreenPerception {
    /// 等待相对 reference 的画面变化；超时返回 nil。
    public static func waitForChange(
        reference: FrameFingerprint,
        timeout: TimeInterval = 2.0,
        interval: TimeInterval = 0.25,
        maxLongEdge: Int = 1280,
        jpegQuality: Double = 0.7,
        threshold: Double = 6.0,
        request: DisplaySelectionRequest? = nil
    ) async -> ScreenChangeResult? {
        let deadline = Date().addingTimeInterval(max(0, timeout))
        repeat {
            if Task.isCancelled { return nil }
            if let image = try? await ScreenCaptureService.captureJPEG(
                maxLongEdge: maxLongEdge,
                jpegQuality: jpegQuality,
                requestPermissionIfNeeded: false,
                request: request
            ) {
                let diff = reference.meanAbsoluteDifference(to: image.fingerprint)
                if image.fingerprint.isChanged(comparedTo: reference, threshold: threshold) {
                    return ScreenChangeResult(image: image, diff: diff, changed: true)
                }
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            let sleepSeconds = min(max(0.05, interval), remaining)
            try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
        } while Date() < deadline
        return nil
    }
}
