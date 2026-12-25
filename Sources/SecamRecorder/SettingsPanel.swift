import AppKit
import SecamCore

/// The drawer on the right of the window: treatments of the picture and of the sound. Choices are kept from one launch to the next.
final class SettingsPanel: NSView {
    static let width: CGFloat = 270

    /// Called at each change, and once by `restore`.
    var onChange: (SettingsPanel) -> Void = { _ in }

    private let boxes: [(box: NSButton, key: String)]
    private let colourNoise = SettingsPanel.box("Réduire le bruit des couleurs"), halos = SettingsPanel.box("Supprimer les halos")
    private let sharpColour = SettingsPanel.box("Couleurs plus nettes")
    private let lumaNoise = SettingsPanel.box("Réduire le grain de l'image"), nextLines = SettingsPanel.box("Plus fort")
    private let sound = SettingsPanel.box("Écouter sur le Mac"), boost = SettingsPanel.box("Son amplifié")

    var filters: PictureFilters {
        var filters: PictureFilters = []
        for (box, filter) in [(colourNoise, PictureFilters.colourNoise), (halos, .halos), (sharpColour, .sharpColour),
                              (lumaNoise, .lumaNoise), (nextLines, .nextLines)]
        where box.state == .on { filters.insert(filter) }
        return filters
    }
    var isSoundOn: Bool { sound.state == .on }
    var isBoostOn: Bool { boost.state == .on }

    init() {
        boxes = [(colourNoise, "colourNoise"), (halos, "halos"), (sharpColour, "sharpColour"),
                 (lumaNoise, "lumaNoise"), (nextLines, "nextLines"), (sound, "sound"), (boost, "boost")]
        super.init(frame: .zero)
        for (box, _) in boxes { box.target = self; box.action = #selector(changed) }

        let stack = column([
            title("Image"),
            option(colourNoise, "Efface les traînées colorées."),
            option(halos, "Seulement si des bords colorés entourent les objets : sinon, les couleurs bavent."),
            option(sharpColour, "Resserre les contours des couleurs, mais renforce le bruit."),
            option(lumaNoise, "Agit surtout là où rien ne bouge."),
            option(nextLines, "Efface aussi les détails les plus fins, comme les cheveux.", indent: 20),
            title("Son"),
            option(sound, "Ne change pas la vidéo enregistrée."),
            option(boost, "Renforce le son et réduit le souffle."),
            note("Sauf l'écoute, ces réglages s'appliquent aussi à la vidéo enregistrée. On peut les changer pendant l'enregistrement.")], spacing: 12)
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        for last in [5, 8] { stack.setCustomSpacing(24, after: stack.arrangedSubviews[last]) }
        // The stack keeps its width while the drawer opens and closes.
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.width)
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Applies the choices of the last launch. At the first one, the picture and the sound are left as they are.
    func restore() {
        UserDefaults.standard.register(defaults: ["sound": true])
        for (box, key) in boxes { box.state = UserDefaults.standard.bool(forKey: key) ? .on : .off }
        apply()
    }

    @objc private func changed() {
        for (box, key) in boxes { UserDefaults.standard.set(box.state == .on, forKey: key) }
        apply()
    }

    private func apply() {
        nextLines.isEnabled = lumaNoise.state == .on
        onChange(self)
    }

    private static func box(_ title: String) -> NSButton { NSButton(checkboxWithTitle: title, target: nil, action: nil) }

    private func title(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        return label
    }

    private func option(_ box: NSButton, _ text: String, indent: CGFloat = 0) -> NSView {
        let view = column([box, note(text, indent: indent)], spacing: 4)
        view.edgeInsets.left = indent
        return view
    }

    private func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func note(_ text: String, indent: CGFloat = 0) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.isSelectable = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 36 - indent).isActive = true
        return label
    }
}
