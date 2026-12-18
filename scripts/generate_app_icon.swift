#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO

guard CommandLine.arguments.count >= 2 else {
    fputs("用法: swift scripts/generate_app_icon.swift <输出路径.icns>\n", stderr)
    exit(2)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let fm = FileManager.default
try? fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let colorSpace = CGColorSpaceCreateDeviceRGB()

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r, g, b, a])!
}

/// 自绘 clean-room 图标：蓝色渐变圆角方块 + 玻璃胶囊 + 蓝青花瓣 + 深色光标。
/// 所有坐标基于 1024×1024 画布，再按目标像素等比例缩放。
func renderIcon(pixelSize: Int) -> CGImage {
    let scale = CGFloat(pixelSize) / 1024.0
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: pixelSize * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    ctx.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    ctx.scaleBy(x: scale, y: scale)

    let outer = CGRect(x: 96, y: 96, width: 832, height: 832)
    let outerPath = CGPath(roundedRect: outer, cornerWidth: 196, cornerHeight: 196, transform: nil)

    // 底座阴影（shadow 参数位于设备像素空间，按比例缩放避免小尺寸糊掉）
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 30 * scale, color: rgba(0, 0, 0, 0.28))
    ctx.addPath(outerPath)
    ctx.setFillColor(rgba(0.08, 0.36, 0.92))
    ctx.fillPath()
    ctx.restoreGState()

    // 蓝色到青色渐变主体
    ctx.saveGState()
    ctx.addPath(outerPath)
    ctx.clip()
    let bodyGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(0.16, 0.42, 1.0), rgba(0.06, 0.66, 0.98), rgba(0.03, 0.78, 0.90)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        bodyGradient,
        start: CGPoint(x: 140, y: 928),
        end: CGPoint(x: 900, y: 96),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    let topGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(1, 1, 1, 0.26), rgba(1, 1, 1, 0.0)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawRadialGradient(
        topGlow,
        startCenter: CGPoint(x: 320, y: 840),
        startRadius: 0,
        endCenter: CGPoint(x: 320, y: 840),
        endRadius: 560,
        options: []
    )
    let bottomGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(0.20, 1.0, 0.95, 0.20), rgba(0.20, 1.0, 0.95, 0.0)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawRadialGradient(
        bottomGlow,
        startCenter: CGPoint(x: 820, y: 180),
        startRadius: 0,
        endCenter: CGPoint(x: 820, y: 180),
        endRadius: 430,
        options: []
    )
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(outerPath)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.20))
    ctx.setLineWidth(8)
    ctx.strokePath()
    ctx.restoreGState()

    // 玻璃胶囊
    let capsule = CGRect(x: 176, y: 392, width: 672, height: 272)
    let capsulePath = CGPath(roundedRect: capsule, cornerWidth: 136, cornerHeight: 136, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 24 * scale, color: rgba(0.02, 0.12, 0.35, 0.26))
    ctx.addPath(capsulePath)
    ctx.setFillColor(rgba(0.97, 0.99, 1.0, 0.96))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(capsulePath)
    ctx.clip()
    let capsuleGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [rgba(1, 1, 1, 0.99), rgba(0.86, 0.95, 1.0, 0.90)] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        capsuleGradient,
        start: CGPoint(x: 512, y: 664),
        end: CGPoint(x: 512, y: 392),
        options: []
    )
    let innerHighlight = CGPath(roundedRect: capsule.insetBy(dx: 14, dy: 12), cornerWidth: 122, cornerHeight: 122, transform: nil)
    ctx.addPath(innerHighlight)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.55))
    ctx.setLineWidth(8)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(capsulePath)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.78))
    ctx.setLineWidth(6)
    ctx.strokePath()
    ctx.restoreGState()

    // 蓝青六瓣花
    let flowerCenter = CGPoint(x: 374, y: 528)
    let orbit: CGFloat = 62
    let petalRadius: CGFloat = 57
    for index in 0..<6 {
        let angle = CGFloat(index) / 6 * .pi * 2 - .pi / 2
        let center = CGPoint(
            x: flowerCenter.x + cos(angle) * orbit,
            y: flowerCenter.y + sin(angle) * orbit
        )
        let rect = CGRect(
            x: center.x - petalRadius,
            y: center.y - petalRadius,
            width: petalRadius * 2,
            height: petalRadius * 2
        )
        ctx.saveGState()
        ctx.addPath(CGPath(ellipseIn: rect, transform: nil))
        ctx.clip()
        let petalGradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [rgba(0.12, 0.42, 1.0, 0.98), rgba(0.05, 0.78, 0.94, 0.92)] as CFArray,
            locations: [0, 1]
        )!
        ctx.drawLinearGradient(
            petalGradient,
            start: CGPoint(x: flowerCenter.x, y: flowerCenter.y),
            end: CGPoint(x: center.x + cos(angle) * petalRadius, y: center.y + sin(angle) * petalRadius),
            options: []
        )
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18 * scale, color: rgba(0.05, 0.45, 0.95, 0.25))
    ctx.setFillColor(rgba(1, 1, 1, 1))
    ctx.fillEllipse(in: CGRect(x: flowerCenter.x - 50, y: flowerCenter.y - 50, width: 100, height: 100))
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setFillColor(rgba(0.08, 0.40, 0.98, 0.95))
    ctx.fillEllipse(in: CGRect(x: flowerCenter.x - 18, y: flowerCenter.y - 18, width: 36, height: 36))
    ctx.restoreGState()

    // 深色光标箭头（位于胶囊右侧）
    let tip = CGPoint(x: 626, y: 648)
    let arrowScale: CGFloat = 208
    let arrowPoints: [(CGFloat, CGFloat)] = [
        (0, 0), (0, 0.74), (0.18, 0.56), (0.31, 0.90),
        (0.43, 0.84), (0.30, 0.52), (0.52, 0.50)
    ]
    let arrowPath = CGMutablePath()
    for (index, point) in arrowPoints.enumerated() {
        let p = CGPoint(x: tip.x + point.0 * arrowScale, y: tip.y - point.1 * arrowScale)
        if index == 0 { arrowPath.move(to: p) } else { arrowPath.addLine(to: p) }
    }
    arrowPath.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 10 * scale, color: rgba(0.02, 0.08, 0.22, 0.20))
    ctx.addPath(arrowPath)
    ctx.setFillColor(rgba(0.045, 0.12, 0.23))
    ctx.fillPath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("无法创建 PNG 输出: \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("PNG 写入失败: \(url.path)")
    }
}

let iconsetURL = fm.temporaryDirectory.appendingPathComponent("ScreenPilot-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconsetURL) }

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

var cache: [Int: CGImage] = [:]
for (name, size) in entries {
    let image: CGImage
    if let cached = cache[size] {
        image = cached
    } else {
        image = renderIcon(pixelSize: size)
        cache[size] = image
    }
    writePNG(image, to: iconsetURL.appendingPathComponent(name))
}

try? fm.removeItem(at: outputURL)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    fputs("iconutil 失败，退出码 \(iconutil.terminationStatus)\n", stderr)
    exit(iconutil.terminationStatus)
}
print("已生成 \(outputURL.path)")
