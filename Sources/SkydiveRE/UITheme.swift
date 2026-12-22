import Foundation
import AppKit
import QuartzCore
import SkydiveRECore

enum UITheme {
    /// Skydive RE 紧凑输入胶囊尺寸（顶部居中、圆角全胶囊）。
    static let composerSize = NSSize(width: 292, height: 56)

    /// 底栏语音标签：用户语言，不在 UI 上铺采样率/端口等技术细节（完整信息放 tooltip/设置/日志）。
    static func voiceBadgeText(ready: Bool, shortLabel: String) -> String {
        ready ? "语音就绪 · \(shortLabel)" : "麦克风：\(shortLabel)"
    }
    static let accentBlue = NSColor(calibratedRed: 0.10, green: 0.46, blue: 0.98, alpha: 1.0)
    static let accentCyan = NSColor(calibratedRed: 0.04, green: 0.78, blue: 0.91, alpha: 1.0)
    static let ink = NSColor(calibratedRed: 0.05, green: 0.12, blue: 0.24, alpha: 1.0)

    static var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static var panelTint: NSColor {
        isDark
            ? NSColor(calibratedWhite: 0.09, alpha: 0.72)
            : NSColor(calibratedWhite: 0.97, alpha: 0.78)
    }

    static var cardFill: NSColor {
        isDark ? NSColor(calibratedWhite: 1, alpha: 0.08) : NSColor(calibratedWhite: 0, alpha: 0.045)
    }

    static var cardStroke: NSColor {
        isDark ? NSColor(calibratedWhite: 1, alpha: 0.14) : NSColor(calibratedWhite: 0, alpha: 0.10)
    }

    static var accentGradient: NSGradient {
        NSGradient(starting: accentBlue, ending: accentCyan) ?? NSGradient(starting: accentBlue, ending: accentBlue)!
    }

    static func symbol(_ name: String, size: CGFloat = 13, weight: NSFont.Weight = .medium) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }
}

/// 自绘品牌标记：花瓣/环形渐变 + 深色播放三角（clean-room 自绘）。
final class BlossomMarkView: NSView {
    var petals: Int = 6
    var showsPlayTriangle: Bool = true

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let petalRadius = side * 0.26
        let orbit = side * 0.19

        ctx.saveGState()
        for index in 0..<petals {
            let angle = CGFloat(index) / CGFloat(petals) * .pi * 2 - .pi / 2
            let p = CGPoint(x: center.x + cos(angle) * orbit, y: center.y + sin(angle) * orbit)
            let rect = CGRect(x: p.x - petalRadius, y: p.y - petalRadius, width: petalRadius * 2, height: petalRadius * 2)
            let path = CGPath(ellipseIn: rect, transform: nil)
            ctx.addPath(path)
            ctx.clip()
            let colors = [
                NSColor(calibratedRed: 0.09, green: 0.44, blue: 0.98, alpha: 0.92).cgColor,
                NSColor(calibratedRed: 0.24, green: 0.82, blue: 0.97, alpha: 0.78).cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                let dx = (p.x - center.x) * 2
                let dy = (p.y - center.y) * 2
                ctx.drawLinearGradient(gradient, start: CGPoint(x: center.x, y: center.y), end: CGPoint(x: center.x + dx, y: center.y + dy), options: [])
            }
            ctx.resetClip()
        }
        ctx.restoreGState()

        // 中心柔光
        ctx.saveGState()
        let glow = CGRect(x: center.x - side * 0.15, y: center.y - side * 0.15, width: side * 0.30, height: side * 0.30)
        ctx.setFillColor(NSColor(calibratedWhite: 1, alpha: 0.78).cgColor)
        ctx.fillEllipse(in: glow)
        ctx.restoreGState()

        if showsPlayTriangle {
            ctx.saveGState()
            let r = side * 0.105
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: -0.16)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -r * 0.62, y: r * 0.92))
            path.addLine(to: CGPoint(x: -r * 0.62, y: -r * 0.92))
            path.addLine(to: CGPoint(x: r * 0.95, y: 0))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(UITheme.ink.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    static func menuBarImage(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        if let ctx = NSGraphicsContext.current?.cgContext {
            let center = CGPoint(x: size / 2, y: size / 2)
            ctx.setFillColor(NSColor.black.cgColor)
            for index in 0..<6 {
                let angle = CGFloat(index) / 6 * .pi * 2 - .pi / 2
                let p = CGPoint(x: center.x + cos(angle) * size * 0.18, y: center.y + sin(angle) * size * 0.18)
                let r = size * 0.24
                ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: center.x - size * 0.13, y: center.y - size * 0.13, width: size * 0.26, height: size * 0.26))
            ctx.setFillColor(NSColor.black.cgColor)
            let r = size * 0.12
            let path = CGMutablePath()
            path.move(to: CGPoint(x: center.x - r * 0.55, y: center.y + r * 0.9))
            path.addLine(to: CGPoint(x: center.x - r * 0.55, y: center.y - r * 0.9))
            path.addLine(to: CGPoint(x: center.x + r * 0.95, y: center.y))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.fillPath()
        }
        image.unlockFocus()
        image.isTemplate = true
        return image
    }

    /// 装饰花朵不拦截鼠标，点击落到父视图/输入框。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 官方胶囊材质种类（全部自绘，不复制官方素材）。
enum CapsuleStyle {
    case input
    case status
    case secondary
    case reply
    case card
}

/// 圆角磨砂胶囊/卡片背景：NSVisualEffectView 模糊 + 自适应浅/深色叠加 + 细高光描边 + 阴影；
/// 输入聚焦时蓝色描边 + 蓝色外发光。
final class CapsuleBackdropView: NSView {
    var style: CapsuleStyle {
        didSet { refreshAppearance() }
    }
    var focused: Bool = false {
        didSet {
            guard oldValue != focused else { return }
            refreshAppearance()
        }
    }
    /// 整个胶囊背景可作为点击热区（输入聚焦/右键更多），不依赖子视图或手势识别器。
    var onClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    private let explicitCornerRadius: CGFloat?
    private let effectView = NSVisualEffectView()
    private let tintView = NSView()

    init(style: CapsuleStyle, cornerRadius: CGFloat? = nil) {
        self.style = style
        self.explicitCornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.masksToBounds = true
        addSubview(effectView)

        tintView.wantsLayer = true
        tintView.layer?.masksToBounds = true
        addSubview(tintView)

        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 面板未激活/非 key 时第一次点击也要直接触发聚焦，不被 AppKit 当成激活点击吞掉。
    override func acceptsFirstMouse(for theEvent: NSEvent?) -> Bool { true }

    /// 背景磨砂/着色层不拦截点击：统一返回胶囊自身；展开卡内的按钮等真实控件保持原命中。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === self || hit === effectView || hit === tintView {
            return self
        }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
        super.rightMouseDown(with: event)
    }

    override func layout() {
        super.layout()
        let radius = explicitCornerRadius ?? bounds.height / 2
        effectView.frame = bounds
        tintView.frame = bounds
        effectView.layer?.cornerRadius = radius
        tintView.layer?.cornerRadius = radius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
        needsLayout = true
    }

    func refreshAppearance() {
        let dark = UITheme.isDark
        let bg: NSColor
        let border: NSColor
        var borderWidth: CGFloat = 1

        switch style {
        case .input, .status:
            bg = dark
                ? NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.25, alpha: 0.76)
                : NSColor.white.withAlphaComponent(0.72)
            border = dark
                ? NSColor.white.withAlphaComponent(0.20)
                : NSColor.white.withAlphaComponent(0.78)
            effectView.isHidden = false
        case .secondary:
            bg = dark
                ? NSColor(calibratedWhite: 1, alpha: 0.15)
                : NSColor.white.withAlphaComponent(0.56)
            border = dark
                ? NSColor.white.withAlphaComponent(0.22)
                : NSColor.white.withAlphaComponent(0.62)
            effectView.isHidden = false
        case .reply:
            bg = NSColor(calibratedWhite: 0.03, alpha: 0.93)
            border = NSColor.white.withAlphaComponent(0.10)
            borderWidth = 0
            effectView.isHidden = true
        case .card:
            bg = UITheme.panelTint
            border = UITheme.cardStroke
            effectView.isHidden = false
        }

        if focused && (style == .input || style == .status) {
            tintView.layer?.borderColor = UITheme.accentBlue.withAlphaComponent(0.96).cgColor
            tintView.layer?.borderWidth = 2.2
            layer?.shadowColor = UITheme.accentBlue.cgColor
            layer?.shadowOpacity = 0.55
            layer?.shadowRadius = 12
            layer?.shadowOffset = .zero
        } else {
            tintView.layer?.borderColor = border.cgColor
            tintView.layer?.borderWidth = borderWidth
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = style == .reply ? 0.28 : 0.20
            layer?.shadowRadius = style == .card ? 16 : 9
            layer?.shadowOffset = CGSize(width: 0, height: style == .card ? -4 : -2)
        }
        tintView.layer?.backgroundColor = bg.cgColor
        tintView.layer?.cornerCurve = .continuous
        effectView.layer?.cornerCurve = .continuous
    }
}

/// 文案胶囊：用于次级步骤胶囊（secondary）与独立黑色回复气泡（reply）。
/// 支持多行自动换行并按文本动态增高；单行时保持原有 40pt 最小高度，不再使用尾部省略号截断。
final class PillLabelView: NSView {
    let backdrop: CapsuleBackdropView
    let label = NSTextField(labelWithString: "")
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let minimumHeight: CGFloat
    let minimumWidth: CGFloat

    var textColor: NSColor {
        didSet { label.textColor = textColor }
    }

    init(
        style: CapsuleStyle,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        horizontalPadding: CGFloat,
        textColor: NSColor,
        verticalPadding: CGFloat = 10,
        minimumHeight: CGFloat = 40,
        minimumWidth: CGFloat = 160
    ) {
        self.backdrop = CapsuleBackdropView(style: style)
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.minimumHeight = minimumHeight
        self.minimumWidth = minimumWidth
        self.textColor = textColor
        super.init(frame: .zero)
        wantsLayer = true

        addSubview(backdrop)
        label.font = .systemFont(ofSize: fontSize, weight: weight)
        label.textColor = textColor
        label.alignment = .center
        label.lineBreakMode = .byWordWrapping
        label.usesSingleLineMode = false
        label.maximumNumberOfLines = 0
        label.cell?.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.cell?.truncatesLastVisibleLine = false
        label.cell?.usesSingleLineMode = false
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        let font = label.font ?? .systemFont(ofSize: 13)
        // label 的 frame 包含 cell 自身水平内边距，cell 实际折行宽度还要再扣掉该内边距；
        // 高度必须按同一个可用宽度测量，避免出现「按一行算高、cell 实际折成两行」导致第二行被裁。
        let labelWidth = max(1, bounds.width - horizontalPadding * 2)
        let textWidth = max(1, labelWidth - ComposerMetrics.pillCellHorizontalInset)
        let measuredHeight = ComposerMetrics.textHeight(forText: label.stringValue, width: textWidth, font: font)
        let availableHeight = max(ComposerMetrics.lineHeight(font: font), bounds.height - verticalPadding * 2)
        let labelHeight = min(measuredHeight, availableHeight)
        label.frame = NSRect(
            x: horizontalPadding,
            y: max(verticalPadding, (bounds.height - labelHeight) / 2),
            width: labelWidth,
            height: labelHeight
        )
    }

    func update(text: String, tooltip: String? = nil) {
        label.stringValue = text
        let tip = tooltip ?? text
        toolTip = tip
        label.toolTip = tip
        needsLayout = true
    }

    func fittedSize(maxWidth: CGFloat, maxHeight: CGFloat? = nil) -> NSSize {
        let font = label.font ?? .systemFont(ofSize: 13)
        let desired = ComposerMetrics.pillSize(
            forText: label.stringValue,
            maxWidth: maxWidth,
            font: font,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            minimumHeight: minimumHeight,
            minimumWidth: minimumWidth
        )
        guard let maxHeight else { return desired }
        return NSSize(width: desired.width, height: max(minimumHeight, min(desired.height, maxHeight)))
    }

    func fittedWidth(maxWidth: CGFloat) -> CGFloat {
        fittedSize(maxWidth: maxWidth).width
    }
}

/// 官方黑色圆形停止按钮：黑圆底 + 白色圆角方块，热区 32×32（视觉圆 28）。
final class StopCircleButton: NSButton {
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        image = nil
        imagePosition = .noImage
        focusRingType = .none
        refusesFirstResponder = true
        setButtonType(.momentaryChange)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for theEvent: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let visualDiameter: CGFloat = 28
        let inset = max(0, (min(bounds.width, bounds.height) - visualDiameter) / 2)
        let circleRect = bounds.insetBy(dx: inset, dy: inset)
        ctx.saveGState()
        if !isEnabled { ctx.setAlpha(0.55) }
        let fill = hovering
            ? NSColor(calibratedWhite: 0.14, alpha: 1.0)
            : NSColor(calibratedWhite: 0.03, alpha: 0.96)
        ctx.setFillColor(fill.cgColor)
        ctx.fillEllipse(in: circleRect)

        let side: CGFloat = 10.5
        let square = CGRect(
            x: bounds.midX - side / 2,
            y: bounds.midY - side / 2,
            width: side,
            height: side
        )
        let path = CGPath(roundedRect: square, cornerWidth: 2.6, cornerHeight: 2.6, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }
}

/// 胶囊内无底图标按钮：默认透明，仅悬停时轻微高亮，不抢输入焦点。
final class CapsuleIconButton: NSButton {
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        focusRingType = .none
        refusesFirstResponder = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerRadius = 14
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for theEvent: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        layer?.backgroundColor = (UITheme.isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.08)).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}

/// 玻璃/圆角背景：NSVisualEffectView + 蓝青光晕 + 细描边（macOS 14/15 公开 API）。
final class GlassBackdropView: NSView {
    var cornerRadius: CGFloat = 26 {
        didSet {
            effectView.layer?.cornerRadius = cornerRadius
            layer?.cornerRadius = cornerRadius
            glowView.cornerRadius = cornerRadius
        }
    }
    private let effectView = NSVisualEffectView()
    private let glowView = GradientGlowView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.24
        layer?.shadowRadius = 20
        layer?.shadowOffset = CGSize(width: 0, height: -5)

        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = cornerRadius
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effectView)

        glowView.wantsLayer = true
        glowView.cornerRadius = cornerRadius
        glowView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glowView)

        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            glowView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glowView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glowView.topAnchor.constraint(equalTo: topAnchor),
            glowView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class GradientGlowView: NSView {
    var cornerRadius: CGFloat = 26
    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        // 左上蓝色、右上青色柔光
        let colors = [
            NSColor(calibratedRed: 0.10, green: 0.44, blue: 0.98, alpha: 0.18).cgColor,
            NSColor(calibratedRed: 0.04, green: 0.80, blue: 0.92, alpha: 0.10).cgColor,
            NSColor.clear.cgColor
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45, 1]) {
            ctx.drawRadialGradient(
                gradient,
                startCenter: CGPoint(x: bounds.minX + bounds.width * 0.18, y: bounds.maxY - bounds.height * 0.1),
                startRadius: 0,
                endCenter: CGPoint(x: bounds.minX + bounds.width * 0.18, y: bounds.maxY - bounds.height * 0.1),
                endRadius: max(bounds.width, bounds.height) * 0.75,
                options: []
            )
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor((UITheme.isDark ? NSColor(calibratedWhite: 1, alpha: 0.18) : NSColor(calibratedWhite: 1, alpha: 0.62)).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// 胶囊状态点 + 文本。
final class StatusPillView: NSView {
    private let dot = NSView()
    private let label = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var labelLeadingToDot: NSLayoutConstraint!
    private var labelLeadingToSpinner: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.12).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = UITheme.cardStroke.cgColor

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.layer?.backgroundColor = UITheme.accentCyan.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        addSubview(dot)
        addSubview(spinner)
        addSubview(label)

        labelLeadingToDot = label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6)
        labelLeadingToSpinner = label.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 5)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            spinner.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 5),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 10),
            spinner.heightAnchor.constraint(equalToConstant: 10),
            labelLeadingToDot,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(text: String, color: NSColor, spinning: Bool = false) {
        label.stringValue = text
        dot.layer?.backgroundColor = color.cgColor
        dot.isHidden = spinning
        if spinning {
            labelLeadingToDot.isActive = false
            labelLeadingToSpinner.isActive = true
            spinner.startAnimation(nil)
        } else {
            labelLeadingToSpinner.isActive = false
            labelLeadingToDot.isActive = true
            spinner.stopAnimation(nil)
        }
        layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
        layer?.borderColor = color.withAlphaComponent(0.22).cgColor
    }
}

/// 语音波形（12 根蓝青渐变竖条，随电平跳动）。
final class WaveformView: NSView {
    var active: Bool = false {
        didSet {
            if active { start() } else { stop() }
        }
    }
    private var level: CGFloat = 0
    private var bars: [CGFloat] = Array(repeating: 0.12, count: 12)
    private var timer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { timer?.invalidate() }

    func setLevel(_ value: Float) {
        level = max(0, min(1, CGFloat(value) * 4.5))
    }

    private func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        bars = Array(repeating: 0.12, count: 12)
        needsDisplay = true
    }

    private func tick() {
        guard active else { return }
        let energy = max(0.08, level)
        for i in 0..<bars.count {
            let phase = CGFloat(i) / CGFloat(bars.count) * .pi
            let wave = 0.35 + 0.65 * abs(sin(phase)) * (0.65 + CGFloat.random(in: -0.35...0.55))
            bars[i] = max(0.08, min(1.0, wave * (0.35 + energy)))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let count = bars.count
        let gap: CGFloat = 3
        let barWidth = max(2, (bounds.width - gap * CGFloat(count - 1)) / CGFloat(count))
        ctx.saveGState()
        for (index, value) in bars.enumerated() {
            let h = max(3, bounds.height * value)
            let rect = CGRect(x: CGFloat(index) * (barWidth + gap), y: (bounds.height - h) / 2, width: barWidth, height: h)
            let path = CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
            ctx.addPath(path)
            ctx.clip()
            let colors = [UITheme.accentBlue.cgColor, UITheme.accentCyan.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
            }
            ctx.resetClip()
        }
        ctx.restoreGState()
    }
}

/// 7 档速度 gauge。
final class SpeedGaugeView: NSView {
    var level: Int = 4 {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let total = 7
        let gap: CGFloat = 2
        let width = max(2, (bounds.width - gap * CGFloat(total - 1)) / CGFloat(total))
        for index in 0..<total {
            let fraction = CGFloat(index + 1) / CGFloat(total)
            let h = bounds.height * (0.28 + fraction * 0.72)
            let rect = CGRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: h)
            let path = CGPath(roundedRect: rect, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil)
            ctx.addPath(path)
            let active = index < level
            ctx.setFillColor(active ? UITheme.accentCyan.cgColor : NSColor.secondaryLabelColor.withAlphaComponent(0.30).cgColor)
            ctx.fillPath()
        }
    }
}

/// 卡片容器。
final class GlassCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = UITheme.cardFill.cgColor
        layer?.borderColor = UITheme.cardStroke.cgColor
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point)
    }
}

/// 统一底栏/辅助窗口胶囊按钮：固定 28pt 高、左右等内边距，图标与文字按基线居中。
final class PillButton: NSButton {
    var horizontalPadding: CGFloat = 12 {
        didSet { invalidateIntrinsicContentSize() }
    }
    private var hoverTracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        let height = max(28, base.height)
        return NSSize(width: base.width + horizontalPadding * 2, height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        alphaValue = 0.86
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        alphaValue = 1.0
    }
}

/// 顶栏/标题栏图标按钮：悬停高亮 + 键盘焦点环 + 无障碍标签，固定 28×28 不挤压。
final class HoverIconButton: NSButton {
    private var hoverTracking: NSTrackingArea?
    private var normalTint: NSColor = .labelColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .exterior
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.24).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.12).cgColor
    }
}

enum UIHelpers {
    static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.cell?.truncatesLastVisibleLine = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    static func wrappingLabel(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    static func iconButton(symbol: String, tooltip: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = HoverIconButton()
        button.isBordered = false
        button.image = UITheme.symbol(symbol, size: 13, weight: .medium)
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .labelColor
        button.toolTip = tooltip
        button.target = target
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 14
        button.layer?.backgroundColor = NSColor(calibratedWhite: 0.5, alpha: 0.12).cgColor
        button.setAccessibilityLabel(tooltip.isEmpty ? symbol : tooltip)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 28),
            button.heightAnchor.constraint(equalToConstant: 28)
        ])
        return button
    }

    static func setPillButtonContent(_ button: NSButton, title: String, symbol: String?, color: NSColor = .labelColor, symbolSize: CGFloat = 11) {
        if let symbol {
            button.image = UITheme.symbol(symbol, size: symbolSize, weight: .semibold)
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.imageHugsTitle = true
            button.contentTintColor = color
        } else {
            button.image = nil
            button.contentTintColor = color
        }
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: color
        ])
        button.invalidateIntrinsicContentSize()
    }

    static func pillButton(title: String, symbol: String? = nil, target: AnyObject?, action: Selector, accent: Bool = false) -> NSButton {
        let button = PillButton()
        button.isBordered = false
        button.target = target
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 14
        button.layer?.backgroundColor = (accent ? UITheme.accentBlue : NSColor(calibratedWhite: 0.5, alpha: 0.14)).cgColor
        let color: NSColor = accent ? .white : .labelColor
        setPillButtonContent(button, title: title, symbol: symbol, color: color)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 28)
        ])
        return button
    }

    static func checkbox(_ title: String, target: AnyObject?, action: Selector, state: Bool) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: target, action: action)
        button.state = state ? .on : .off
        button.font = .systemFont(ofSize: 12)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    static func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}

/// 无边框圆角玻璃面板（可成为 key window 以接收输入）。
class GlassPanel: NSPanel {
    /// 面板级 Esc 回调（子类/控制器可注入；ConfirmPanel 也复用此属性）。
    var onEscape: (() -> Void)?
    /// 面板成为/失去 key window 回调（Composer 用于切换输入胶囊蓝色聚焦描边）。
    var onKeyStateChange: ((Bool) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func becomeKey() {
        super.becomeKey()
        onKeyStateChange?(true)
    }

    override func resignKey() {
        super.resignKey()
        onKeyStateChange?(false)
    }

    init(size: NSSize, level: NSWindow.Level = .floating) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
    }

    override func sendEvent(_ event: NSEvent) {
        // 后台启动或切换应用后，AppKit 可能只显示面板但面板不是 key window；
        // 用户点面板内任意区域时必须立刻激活应用并成为 key window，否则点击/键盘事件不会进入 Composer。
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            if !isKeyWindow {
                makeKeyAndOrderFront(nil)
                orderFrontRegardless()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isVisible else { return }
                    if !NSApp.isActive {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    if !self.isKeyWindow {
                        self.makeKey()
                    }
                }
            }
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape { onEscape() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let onEscape {
            onEscape()
            return
        }
        super.keyDown(with: event)
    }

    func installBackdrop(cornerRadius: CGFloat = 26) -> GlassBackdropView {
        let backdrop = GlassBackdropView(frame: contentRect(forFrameRect: frame))
        backdrop.cornerRadius = cornerRadius
        backdrop.translatesAutoresizingMaskIntoConstraints = true
        backdrop.autoresizingMask = [.width, .height]
        contentView = backdrop
        return backdrop
    }
}
