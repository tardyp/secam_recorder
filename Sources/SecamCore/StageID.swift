/// The stages of the decoder, in order. The raw value names the folder of a snapshot; the gaps leave room for experiments.
public enum StageID: String, CaseIterable {
    case input = "00-input", fieldLines = "10-field-lines", luma = "20-luma", bell = "30-bell", discriminator = "40-discriminator"
    case tracking = "50-tracking", carrier = "55-carrier", colour = "60-colour", repair = "70-repair", output = "80-output"

    public var name: String { String(rawValue.dropFirst(3)) }

    public init?(name: String) {
        guard let stage = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = stage
    }

    /// The stages whose results this one reads.
    public var predecessors: [StageID] {
        switch self {
        case .input: return []
        case .fieldLines: return [.input]
        case .luma, .bell: return [.fieldLines]
        case .discriminator: return [.bell]
        case .tracking: return [.bell, .discriminator]
        case .carrier: return [.fieldLines, .bell, .tracking]
        case .colour: return [.tracking, .carrier]
        case .repair: return [.carrier, .colour]
        case .output: return [.fieldLines, .luma, .tracking, .repair]
        }
    }
}
