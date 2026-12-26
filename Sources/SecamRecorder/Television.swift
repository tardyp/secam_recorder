import AppKit

/// A part of Resources/Television.svg in one of its states, rendered by scripts/render_television.swift. Areas are in its coordinates, downwards.
struct Drawing {
    static let size = NSSize(width: 1212, height: 732)
    /// Its real size: 720 × 576 pixels, 16/15 as wide as high.
    static let picture = NSRect(x: 60, y: 90, width: 768, height: 576)
    private static let screen = NSRect(x: 48, y: 76, width: 792, height: 604)

    static let cabinet = Drawing("cabinet", NSRect(x: 0, y: 22, width: size.width, height: size.height))    // keys raised, lamps off, screen black
    static let on = Drawing("on", NSRect(x: 886, y: 278, width: 302, height: 428))  // keys pressed, lamps lit
    static let disabled = Drawing("disabled", NSRect(x: 904, y: 360, width: 80, height: 158))
    static let dark = Drawing("dark", screen), unplugged = Drawing("unplugged", screen), stopped = Drawing("stopped", screen)

    let image: CGImage, area: NSRect

    private init(_ name: String, _ area: NSRect) {
        let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Television")!
        image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
        self.area = area
    }

    func part(_ part: NSRect) -> CGImage {
        let scale = CGFloat(image.width) / area.width
        return image.cropping(to: NSRect(x: (part.minX - area.minX) * scale, y: (part.minY - area.minY) * scale, width: part.width * scale, height: part.height * scale))!
    }
}

/// Over the picture. Three clicks call `onTripleClick`; the window can still be dragged by it, as by the cabinet.
private final class Screen: NSView {
    var onTripleClick: () -> Void = {}
    private var pressed: NSEvent?

    override var mouseDownCanMoveWindow: Bool { false }         // or the clicks would not come
    override func mouseDown(with event: NSEvent) {
        pressed = event
        if event.clickCount == 3 { onTripleClick() }
    }
    override func mouseDragged(with event: NSEvent) {
        if let start = pressed { window?.performDrag(with: start) }
        pressed = nil
    }
}

/// The set that fills the window: the picture on its tube, the controls, and the display that explains them.
final class TelevisionView: NSView {
    let monitor = MonitorView(frame: .zero)
    let display = LedDisplay()
    let recordKey = Key("Enregistrer", at: Drawing.disabled.area, disabled: .disabled)
    let videosKey = Key("Mes vidéos", at: NSRect(x: 986, y: 360, width: 48, height: 158))
    let settings = Settings()
    /// Three clicks on the picture.
    var onTripleClick: () -> Void {
        get { screen.onTripleClick }
        set { screen.onTripleClick = newValue }
    }

    private let cabinet = NSView(), glass = NSView(), screen = Screen()
    private var places: [(view: NSView, area: NSRect)] = []
    private var pointed: Explained?
    private var focus: NSKeyValueObservation?, departure: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for view in [cabinet, glass] {
            view.layer = CALayer()
            view.wantsLayer = true
            view.layer!.minificationFilter = .trilinear
        }
        cabinet.layer!.contents = Drawing.cabinet.image
        monitor.layer!.mask = CAShapeLayer()
        places = [(cabinet, Drawing.cabinet.area), (monitor, Drawing.picture), (glass, Drawing.dark.area), (screen, Drawing.dark.area), (display, LedDisplay.area)]
        let controls: [Explained] = [recordKey, videosKey] + settings.controls
        places += controls.map { ($0, $0.area) }
        for (view, _) in places { addSubview(view) }
        nextKeyView = recordKey
        for (control, next) in zip(controls, controls.dropFirst() + [recordKey]) {
            control.nextKeyView = next
            control.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["control": control]))
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Holds the focus until the keyboard moves it to a control.
    override var acceptsFirstResponder: Bool { true }

    /// Covers the picture, or uncovers it with nil.
    func cover(_ drawing: Drawing?) {
        glass.isHidden = drawing == nil
        glass.layer!.contents = drawing?.image
    }

    /// Tells again about the control under the pointer.
    func explain() { display.hint = pointed?.explanation }

    override func mouseEntered(with event: NSEvent) { point(event.trackingArea?.userInfo?["control"] as? Explained) }
    override func mouseExited(with event: NSEvent) { if event.trackingArea?.userInfo?["control"] as? NSView === pointed { point(nil) } }

    override func viewDidMoveToWindow() {
        focus = window?.observe(\.firstResponder) { [weak self] window, _ in
            guard let control = window.firstResponder as? Explained else { self?.point(nil); return }
            if NSApp.currentEvent?.type == .keyDown { self?.point(control) }       // a click may give the focus too
        }
        departure = window.map {
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: $0, queue: nil) { [weak self] _ in self?.point(nil) }
        }
    }

    private func point(_ control: Explained?) { pointed = control; explain() }

    override func layout() {
        super.layout()
        let scale = bounds.width / Drawing.size.width               // the window keeps the proportions
        for (view, area) in places {
            view.frame = NSRect(x: area.minX * scale, y: (Drawing.cabinet.area.maxY - area.maxY) * scale, width: area.width * scale, height: area.height * scale)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        (monitor.layer!.mask as! CAShapeLayer).path = Self.tube(scale)
        CATransaction.commit()
    }

    /// The opening of the drawing, in the coordinates of the picture. It hides only the corners.
    private static func tube(_ scale: CGFloat) -> CGPath {
        let path = CGMutablePath(), w = Drawing.picture.width, h = Drawing.picture.height
        path.move(to: CGPoint(x: 46, y: -2))
        for (control, end) in [((w / 2, -16), (w - 46, -2)), ((w, 0), (w + 2, 46)), ((w + 14, h / 2), (w + 2, h - 46)), ((w, h), (w - 46, h + 2)),
                               ((w / 2, h + 16), (46, h + 2)), ((0, h), (-2, h - 46)), ((-14, h / 2), (-2, 46)), ((0, 0), (46, -2))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            path.addQuadCurve(to: CGPoint(x: end.0, y: end.1), control: CGPoint(x: control.0, y: control.1))
        }
        var size = CGAffineTransform(scaleX: scale, y: scale)
        return path.copy(using: &size)!
    }
}
