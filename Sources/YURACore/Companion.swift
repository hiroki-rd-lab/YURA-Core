import AppKit

enum PetState: String, Encodable {
    case idle, thinking, working, completed, attention, listening, planning, executing, awaitingApproval

    case exploring, researching, computing, experimenting, creating, discovery, paused

    var title: String {
        switch self {
        case .exploring: "探索中"
        case .researching: "研究中"
        case .computing: "計算中"
        case .experimenting: "実験中"
        case .creating: "制作中"
        case .discovery: "発見"
        case .paused: "研究を休止中"
        case .idle: "待機中"
        case .thinking: "考え中"
        case .working: "作業中"
        case .completed: "完了"
        case .attention: "エラー"
        case .listening: "音声入力中"
        case .planning: "タスク計画中"
        case .executing: "ツール実行中"
        case .awaitingApproval: "承認待ち"
        }
    }

    var accent: NSColor {
        switch self {
        case .exploring: NSColor(srgbRed: 0.82, green: 0.68, blue: 0.94, alpha: 1)
        case .researching: NSColor(srgbRed: 0.65, green: 0.79, blue: 0.96, alpha: 1)
        case .computing: NSColor(srgbRed: 0.57, green: 0.82, blue: 0.83, alpha: 1)
        case .experimenting: NSColor(srgbRed: 0.96, green: 0.75, blue: 0.43, alpha: 1)
        case .creating: NSColor(srgbRed: 0.99, green: 0.62, blue: 0.52, alpha: 1)
        case .discovery: NSColor(srgbRed: 0.78, green: 0.96, blue: 0.62, alpha: 1)
        case .paused: NSColor(srgbRed: 0.65, green: 0.66, blue: 0.67, alpha: 1)
        case .listening: NSColor(srgbRed: 0.55, green: 0.78, blue: 1, alpha: 1)
        case .planning: NSColor(srgbRed: 0.92, green: 0.65, blue: 0.89, alpha: 1)
        case .executing: NSColor(srgbRed: 1, green: 0.82, blue: 0.31, alpha: 1)
        case .awaitingApproval: NSColor(srgbRed: 1, green: 0.74, blue: 0.55, alpha: 1)
        case .idle: NSColor(srgbRed: 1.0, green: 0.67, blue: 0.39, alpha: 1)
        case .thinking: NSColor(srgbRed: 0.76, green: 0.64, blue: 0.96, alpha: 1)
        case .working: NSColor(srgbRed: 0.99, green: 0.77, blue: 0.43, alpha: 1)
        case .completed: NSColor(srgbRed: 0.53, green: 0.87, blue: 0.72, alpha: 1)
        case .attention: NSColor(srgbRed: 0.98, green: 0.58, blue: 0.47, alpha: 1)
        }
    }

    var rhythm: Double {
        switch self {
        case .exploring: 2.15
        case .researching: 1.95
        case .computing: 3.65
        case .experimenting: 3.25
        case .creating: 2.48
        case .discovery: 2.6
        case .paused: 0.8
        case .listening: 4.0
        case .planning: 2.6
        case .executing: 3.5
        case .awaitingApproval: 1.1
        case .idle: 1.4
        case .thinking: 2.1
        case .working: 3.2
        case .completed: 1.65
        case .attention: 1.8
        }
    }
}

@MainActor
final class CompanionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class CompanionView: NSView {
    var assistantName: String = CoreConfig.defaultAssistantName {
        didSet {
            setAccessibilityLabel("\(assistantName)、\(state.title)")
            toolTip = "\(assistantName) · \(state.title)"
        }
    }
    var state: PetState = .idle {
        didSet {
            guard oldValue != state else { return }
            setAccessibilityLabel("\(assistantName)、\(state.title)")
            toolTip = "\(assistantName) · \(state.title)"
            needsDisplay = true
        }
    }
    var openChat: (() -> Void)?
    var startVoice: (() -> Void)?
    var moved: ((NSPoint) -> Void)?
    private var animation: Timer?
    private var startPoint: NSPoint?
    private var startOrigin: NSPoint?
    private var dragged = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(assistantName)、待機中")
        setAccessibilityHelp("会話を開く。ドラッグで移動し、右クリックで音声入力を開始できます。")
        toolTip = "\(assistantName) · 待機中"
    }

    required init?(coder: NSCoder) { nil }

    func setAnimating(_ enabled: Bool) {
        animation?.invalidate()
        animation = nil
        if enabled {
            let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                    self.needsDisplay = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            animation = timer
            needsDisplay = true
        }
    }

    override func accessibilityPerformPress() -> Bool {
        openChat?()
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "音声入力", action: #selector(beginVoice), keyEquivalent: "")
        item.target = self
        return menu
    }

    @objc private func beginVoice() { startVoice?() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        startPoint = NSEvent.mouseLocation
        startOrigin = window?.frame.origin
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startPoint, let startOrigin, let window else { return }
        let current = NSEvent.mouseLocation
        let delta = NSPoint(x: current.x - startPoint.x, y: current.y - startPoint.y)
        guard dragged || hypot(delta.x, delta.y) >= 4 else { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: startOrigin.x + delta.x, y: startOrigin.y + delta.y))
    }

    override func mouseUp(with event: NSEvent) {
        if dragged, let window {
            let origin = Self.visibleOrigin(window.frame.origin, size: window.frame.size)
            window.setFrameOrigin(origin)
            moved?(origin)
        } else {
            openChat?()
        }
        startPoint = nil
        startOrigin = nil
    }

    static func visibleOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let center = NSPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return origin }
        return NSPoint(
            x: min(max(origin.x, frame.minX), frame.maxX - size.width),
            y: min(max(origin.y, frame.minY), frame.maxY - size.height)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let graphics = NSGraphicsContext.current?.cgContext else { return }
        let time = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? 0 : ProcessInfo.processInfo.systemUptime * state.rhythm
        let accent = state.accent
        let lift = 2.5 * sin(time)
        let width = 24 + 1.8 * sin(time + 0.8)
        let center = NSPoint(x: bounds.midX, y: 41 + lift)
        let top = center.y - 21 + 1.5 * cos(time + 0.9)
        NSGraphicsContext.saveGraphicsState()

        let halo = NSBezierPath(ovalIn: NSRect(x: center.x - 40, y: center.y - 36, width: 80, height: 75))
        NSGradient(colors: [accent.withAlphaComponent(0.22), accent.withAlphaComponent(0)])?.draw(
            in: halo, relativeCenterPosition: NSPoint(x: 0, y: -0.18))

        for index in 0..<5 {
            let offset = Double(index - 2) * 7.8
            let shift = sin(time * 1.1 + Double(index) * 0.83)
            let tip = NSPoint(x: center.x + offset * 1.45 + shift * 8.5, y: center.y + 28 + 5 * cos(time + Double(index)))
            let strand = NSBezierPath()
            strand.move(to: NSPoint(x: center.x + offset, y: center.y + 6))
            strand.curve(to: tip,
                         controlPoint1: NSPoint(x: center.x + offset - shift * 4, y: center.y + 21),
                         controlPoint2: NSPoint(x: tip.x + shift * 5, y: tip.y - 7))
            strand.lineCapStyle = .round
            strand.lineWidth = index == 2 ? 2.5 : 1.6
            accent.withAlphaComponent(index == 2 ? 0.83 : 0.57).setStroke()
            strand.stroke()
        }

        let bell = NSBezierPath()
        let left = NSPoint(x: center.x - width, y: center.y + 3)
        let right = NSPoint(x: center.x + width, y: center.y + 3)
        bell.move(to: left)
        bell.curve(to: NSPoint(x: center.x + 1.7 * sin(time), y: top),
                   controlPoint1: NSPoint(x: left.x - 0.8, y: center.y - 11),
                   controlPoint2: NSPoint(x: center.x - 14, y: top - 1))
        bell.curve(to: right,
                   controlPoint1: NSPoint(x: center.x + 15, y: top + 0.5),
                   controlPoint2: NSPoint(x: right.x + 1.5, y: center.y - 9))
        bell.curve(to: left,
                   controlPoint1: NSPoint(x: right.x - 3, y: center.y + 16 + 1.7 * sin(time + 0.6)),
                   controlPoint2: NSPoint(x: left.x - 3, y: center.y + 15 - 1.7 * sin(time + 0.6)))
        bell.close()
        graphics.saveGState()
        graphics.setShadow(offset: .zero, blur: 12, color: accent.withAlphaComponent(0.70).cgColor)
        accent.withAlphaComponent(0.55).setFill()
        bell.fill()
        graphics.restoreGState()
        let cream = NSColor(srgbRed: 1, green: 0.91, blue: 0.79, alpha: 1)
        NSGradient(colors: [cream, accent.withAlphaComponent(0.85), accent.withAlphaComponent(0.20)])?.draw(
            in: bell, angle: 83)
        accent.blended(withFraction: 0.55, of: cream)?.withAlphaComponent(0.76).setStroke()
        bell.lineWidth = 0.75
        bell.stroke()

        let core = NSBezierPath(ovalIn: NSRect(x: center.x - 12, y: center.y - 15, width: 24, height: 23))
        NSGradient(colors: [cream.withAlphaComponent(0.9), cream.withAlphaComponent(0)])?.draw(
            in: core, relativeCenterPosition: NSPoint(x: -0.08, y: -0.14))
        NSGraphicsContext.restoreGraphicsState()
    }
}
