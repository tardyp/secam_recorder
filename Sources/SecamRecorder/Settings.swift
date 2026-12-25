import AppKit
import SecamCore

/// The controls that treat the picture and the sound. Choices are kept from one launch to the next.
final class Settings: NSObject {
    /// Called at each change, and once by `restore`.
    var onChange: (Settings) -> Void = { _ in }

    private let sound = Key("Écoute", "sur le Mac, ne change pas la vidéo enregistrée", at: NSRect(x: 1070, y: 360, width: 48, height: 158))
    private let boost = Key("Son amplifié", "renforce le son et réduit le souffle", at: NSRect(x: 1120, y: 360, width: 48, height: 158))
    private let colourNoise = Key("Anti-bruit couleurs", "efface les traînées colorées", at: NSRect(x: 904, y: 534, width: 48, height: 158))
    private let halos = Key("Anti-halos", "seulement si des bords colorés entourent les objets, sinon les couleurs bavent", at: NSRect(x: 954, y: 534, width: 48, height: 158))
    private let sharpColour = Key("Couleurs nettes", "resserre les contours des couleurs, mais renforce le bruit", at: NSRect(x: 1004, y: 534, width: 48, height: 158))
    private let grain = Knob()
    private let keys: [(key: Key, name: String)]

    var controls: [Explained] { keys.map(\.key) + [grain] }

    var filters: PictureFilters {
        var filters: PictureFilters = [[], .lumaNoise, [.lumaNoise, .nextLines]][grain.position]
        for (key, filter) in [(colourNoise, PictureFilters.colourNoise), (halos, .halos), (sharpColour, .sharpColour)]
        where key.state == .on { filters.insert(filter) }
        return filters
    }
    var isSoundOn: Bool { sound.state == .on }
    var isBoostOn: Bool { boost.state == .on }

    override init() {
        keys = [(sound, "sound"), (boost, "boost"), (colourNoise, "colourNoise"), (halos, "halos"), (sharpColour, "sharpColour")]
        super.init()
        for (key, _) in keys { key.target = self; key.action = #selector(changed) }
        grain.target = self
        grain.action = #selector(changed)
    }

    /// Applies the choices of the last launch. At the first one, the picture and the sound are left as they are.
    func restore() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["sound": true])
        for (key, name) in keys { key.state = defaults.bool(forKey: name) ? .on : .off }
        grain.position = !defaults.bool(forKey: "lumaNoise") ? 0 : defaults.bool(forKey: "nextLines") ? 2 : 1
        onChange(self)
    }

    @objc private func changed() {
        let defaults = UserDefaults.standard
        for (key, name) in keys { defaults.set(key.state == .on, forKey: name) }
        defaults.set(grain.position > 0, forKey: "lumaNoise")
        defaults.set(grain.position > 1, forKey: "nextLines")
        onChange(self)
    }
}
