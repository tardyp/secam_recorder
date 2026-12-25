import AppKit

/// A control drawn by `Drawing`. The set carries no text: `LedDisplay` shows the explanation.
protocol Explained: NSView {
    var area: NSRect { get }
    var explanation: String { get }
}

/// A key with its icon above and its lamp below. `Drawing.cabinet` already shows it raised.
final class Key: NSButton, Explained {
    let area: NSRect
    private(set) var explanation: String
    /// Keeps the key pressed.
    var isHeld = false { didSet { needsDisplay = true } }

    private let latches: Bool                       // the state of the others changes at each click too, without meaning
    private let pressed: CGImage, disabled: CGImage?

    /// With an `effect`, each click presses or releases the key.
    init(_ name: String, _ effect: String? = nil, at area: NSRect, disabled: Drawing? = nil) {
        self.area = area
        explanation = effect.map { "\(name) : \($0)" } ?? name
        latches = effect != nil
        pressed = Drawing.on.part(area)
        self.disabled = disabled?.image
        super.init(frame: .zero)
        setButtonType(latches ? .pushOnPushOff : .momentaryChange)
        title = ""
        isBordered = false
        setAccessibilityLabel(name)
        setAccessibilityHelp(effect)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func rename(_ name: String) {
        explanation = name
        setAccessibilityLabel(name)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = isHighlighted || isHeld || (latches && state == .on) ? pressed : isEnabled ? nil : disabled else { return }
        NSGraphicsContext.current!.imageInterpolation = .high
        NSImage(cgImage: image, size: area.size).draw(in: bounds)
    }

    override var focusRingMaskBounds: NSRect {
        let scale = bounds.height / area.height
        return NSRect(x: 0, y: 42 * scale, width: bounds.width, height: 84 * scale)      // without the icon and the lamp; buttons are flipped
    }
    override func drawFocusRingMask() { focusRingMaskBounds.fill() }
}

/// The three-position knob that reduces the grain. Click for the next position, click a mark, drag, or use the arrow keys.
final class Knob: NSControl, Explained {
    let area = NSRect(x: 1060, y: 536, width: 116, height: 122)
    var explanation: String {
        "Anti-grain \(position) : " + ["image laissée telle quelle", "réduit le grain, surtout là où rien ne bouge",
                                       "plus fort, efface aussi les détails les plus fins, comme les cheveux"][position]
    }
    var position = 0 { didSet { turn() } }

    private static let centre = CGPoint(x: 58, y: 46), step: CGFloat = 50 * .pi / 180           // from the bottom left of the area
    private static let marks = [-1, 0, 1].map { CGPoint(x: centre.x + 62 * sin($0 * step), y: centre.y + 62 * cos($0 * step)) }
    private let cap = CALayer(), lit = marks.map { _ in CALayer() }
    private var pressedAt: NSPoint?                                                             // until the pointer moves away

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        cap.masksToBounds = true
        for (layer, centre, radius) in discs {
            layer.contents = Drawing.on.part(NSRect(x: area.minX + centre.x - radius, y: area.maxY - centre.y - radius, width: 2 * radius, height: 2 * radius))
            layer.minificationFilter = .trilinear
            self.layer!.addSublayer(layer)
        }
        turn()
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Anti-grain")
        setAccessibilityMinValue(0)
        setAccessibilityMaxValue(2)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var discs: [(CALayer, CGPoint, CGFloat)] { [(cap, Self.centre, 30.5)] + zip(lit, Self.marks).map { ($0, $1, 10) } }
    private var scale: CGFloat { bounds.width / area.width }

    private func turn() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.13)
        cap.setValue(CGFloat(1 - position) * Self.step, forKeyPath: "transform.rotation.z")
        for (i, layer) in lit.enumerated() { layer.isHidden = i != position }
        CATransaction.commit()
        setAccessibilityValue(position)
        setAccessibilityHelp(explanation)
    }

    /// As the user does, telling the target.
    private func turn(to new: Int) {
        let new = max(0, min(2, new))
        guard new != position else { return }
        position = new
        sendAction(action, to: target)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, centre, radius) in discs {
            layer.bounds = CGRect(x: 0, y: 0, width: 2 * radius * scale, height: 2 * radius * scale)
            layer.position = CGPoint(x: centre.x * scale, y: centre.y * scale)
        }
        cap.cornerRadius = cap.bounds.width / 2
        CATransaction.commit()
    }

    // MARK: Pointer and keyboard

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }       // as buttons do
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }

    /// In the units of the drawing, from the centre.
    private func place(_ event: NSEvent) -> NSPoint {
        let point = convert(event.locationInWindow, from: nil)
        return NSPoint(x: point.x / scale - Self.centre.x, y: point.y / scale - Self.centre.y)
    }

    override func mouseDown(with event: NSEvent) { pressedAt = place(event) }

    override func mouseDragged(with event: NSEvent) {
        let point = place(event)
        if let start = pressedAt, hypot(point.x - start.x, point.y - start.y) < 4 { return }
        pressedAt = nil
        turn(to: 1 + Int((atan2(point.x, point.y) / Self.step).rounded()))
    }

    override func mouseUp(with event: NSEvent) {
        guard let point = pressedAt else { return }
        let mark = Self.marks.firstIndex { hypot($0.x - Self.centre.x - point.x, $0.y - Self.centre.y - point.y) < 13 }
        turn(to: mark ?? (position + 1) % 3)
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .rightArrow?, .upArrow?: turn(to: position + 1)
        case .leftArrow?, .downArrow?: turn(to: position - 1)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool { turn(to: position + 1); return true }
    override func accessibilityPerformDecrement() -> Bool { turn(to: position - 1); return true }

    override var focusRingMaskBounds: NSRect { NSRect(x: (Self.centre.x - 42) * scale, y: (Self.centre.y - 42) * scale, width: 84 * scale, height: 84 * scale) }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: focusRingMaskBounds).fill() }
}
