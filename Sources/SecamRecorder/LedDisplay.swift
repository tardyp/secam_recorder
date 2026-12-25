import AppKit

/// Twelve red characters of 14 segments, as on recorders of the 80s. Longer texts scroll.
final class LedDisplay: NSView {
    static let area = NSRect(x: 898, y: 290, width: 278, height: 58)
    static let length = 12

    /// Shown when there is nothing else to say: the counter, or what the user should do.
    var message = "" { didSet { refresh() } }
    /// Passes once.
    var notice: String? { didSet { refresh() } }
    /// About the control under the pointer. Passes again and again, or once if `isBrief`.
    var hint: String? { didSet { refresh() } }
    var isBrief = false { didSet { if isBrief, !oldValue, hint != nil { shown = nil; refresh() } } }

    private var shown: String?
    private var line: [String] = []                 // lit segments of each character
    private var first = 0
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Text

    private func refresh() {
        let text = hint ?? notice ?? message
        guard text != shown else { return }
        shown = text
        line = Self.segments(text)
        first = 0
        needsDisplay = true
        setAccessibilityValue(text)
        timer?.invalidate()
        if line.count > Self.length {
            wait(0.9) { $0.scroll() }
        } else if hint == nil ? notice != nil : isBrief {
            wait(2) { $0.passed() }
        }
    }

    private func scroll() {
        first += 1
        needsDisplay = true
        if first < line.count { wait(0.15) { $0.scroll() } } else { passed() }
    }

    private func passed() {
        shown = nil
        if hint == nil { notice = nil } else if isBrief { hint = nil }
        refresh()
    }

    private func wait(_ seconds: TimeInterval, then next: @escaping (LedDisplay) -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in self.map(next) }
        RunLoop.main.add(timer, forMode: .common)   // also while a menu is open
        self.timer = timer
    }

    /// Without accents; what the display cannot show is left blank.
    private static func segments(_ text: String) -> [String] {
        var line: [String] = []
        for character in text.folding(options: .diacriticInsensitive, locale: nil).uppercased() {
            if character == "." || character == ",", let last = line.last, !last.contains(".") { line[line.count - 1] = last + "." } else { line.append(font[character] ?? "") }
        }
        return line
    }

    private static let font: [Character: String] = [
        "A": "abcefgG", "B": "abcdilG", "C": "adef", "D": "abcdil", "E": "adefgG", "F": "aefg", "G": "acdefG", "H": "bcefgG", "I": "adil", "J": "bcde",
        "K": "efgjm", "L": "def", "M": "bcefhj", "N": "bcefhm", "O": "abcdef", "P": "abefgG", "Q": "abcdefm", "R": "abefgGm", "S": "acdfgG", "T": "ail",
        "U": "bcdef", "V": "efkj", "W": "bcefkm", "X": "hjkm", "Y": "hjl", "Z": "adjk",
        "0": "abcdef", "1": "bc", "2": "abdegG", "3": "abcdG", "4": "bcfgG", "5": "acdfgG", "6": "acdefgG", "7": "abc", "8": "abcdefgG", "9": "abcdfgG",
        "-": "gG", "'": "j", "’": "j", ":": ":", "/": "jk", "(": "jm", ")": "hk", "+": "gGil", "?": "abGl", "_": "d", "×": "hjkm", ".": ".", ",": "."]

    // MARK: Drawing

    /// Ends of each segment, in a character 15 wide and 32 high.
    private static let shapes: [(name: Character, lines: [(CGFloat, CGFloat, CGFloat, CGFloat)])] = [
        ("a", [(1.5, 0, 13.5, 0)]), ("b", [(15, 1.5, 15, 14.5)]), ("c", [(15, 17.5, 15, 30.5)]), ("d", [(1.5, 32, 13.5, 32)]), ("e", [(0, 17.5, 0, 30.5)]), ("f", [(0, 1.5, 0, 14.5)]),
        ("g", [(1.5, 16, 6.3, 16)]), ("G", [(8.7, 16, 13.5, 16)]), ("h", [(2.5, 3, 5.8, 13)]), ("i", [(7.5, 2.5, 7.5, 14)]), ("j", [(12.5, 3, 9.2, 13)]),
        ("k", [(5.8, 19, 2.5, 29)]), ("l", [(7.5, 18, 7.5, 29.5)]), ("m", [(9.2, 19, 12.5, 29)]), (".", [(17.5, 32, 20, 32)]), (":", [(6.2, 10, 8.8, 10), (6.2, 22, 8.8, 22)])]

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let context = NSGraphicsContext.current!.cgContext, scale = bounds.width / Self.area.width, red = NSColor(srgbRed: 1, green: 0.23, blue: 0.13, alpha: 1)
        let unlit = CGMutablePath(), lit = CGMutablePath()
        for i in 0..<Self.length {
            let segments = first + i < line.count ? line[first + i] : ""
            let slant = CGAffineTransform(a: 1, b: 0, c: -0.105, d: 1, tx: 12 + 21.8 * CGFloat(i), ty: 13)
            for (name, lines) in Self.shapes {
                let path = segments.contains(name) ? lit : unlit
                for (x, y, toX, toY) in lines {
                    path.move(to: CGPoint(x: x, y: y), transform: slant)
                    path.addLine(to: CGPoint(x: toX, y: toY), transform: slant)
                }
            }
        }
        context.scaleBy(x: scale, y: scale)
        context.setLineWidth(2.6)
        context.setStrokeColor(red.withAlphaComponent(0.07).cgColor)
        context.addPath(unlit)
        context.strokePath()
        context.setShadow(offset: .zero, blur: 5 * scale, color: red.cgColor)
        context.setStrokeColor(red.cgColor)
        context.addPath(lit)
        context.strokePath()
    }
}
