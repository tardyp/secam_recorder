import Foundation
import SecamCore

/// The result of one stage for one frame: a folder with `<array>.npy`, `meta.json`, and `preview.png` for review.
public struct Snapshot {
    public let stage: StageID
    public var arrays: [String: NpyArray]
    public var meta: [String: Any]

    // MARK: Results of the stages

    public static func input(_ frame: [UInt8], previousPhase: Int?, isBlank: Bool) -> Snapshot {
        Snapshot(stage: .input, arrays: ["frame": NpyArray(frame: frame)], meta: ["previousPhase": previousPhase as Any? ?? NSNull(), "blank": isBlank])
    }

    static func fieldLines(errors: [Float], phase: Int, luma: Plane, cb: Plane, cr: Plane) -> Snapshot {
        Snapshot(stage: .fieldLines, arrays: ["luma": NpyArray(luma), "cb": NpyArray(cb), "cr": NpyArray(cr)],
                 meta: ["phase": phase, "lines": luma.height, "errors": errors.map(Double.init)])
    }

    static func tracking(costs: Plane, levels: Plane, dbParity: Int, sign: [Int]) -> Snapshot {
        Snapshot(stage: .tracking, arrays: ["costs": NpyArray(costs), "levels": NpyArray(levels)], meta: ["dbParity": dbParity, "sign": sign])
    }

    static func carrier(re: Plane, im: Plane) -> Snapshot {
        Snapshot(stage: .carrier, arrays: ["re": NpyArray(re), "im": NpyArray(im)], meta: [:])
    }

    static func repair(clean: Plane, colour: Plane) -> Snapshot {
        Snapshot(stage: .repair, arrays: ["clean": NpyArray(clean)], meta: ["replaced": zip(clean.data, colour.data).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }])
    }

    public static func output(_ frame: [UInt8], isBlank: Bool = false) -> Snapshot {
        Snapshot(stage: .output, arrays: ["frame": NpyArray(frame: frame)], meta: isBlank ? ["blank": true] : [:])
    }

    /// All the stages between input and output, as the decoder ran them.
    public static func all(_ s: FrameStages) -> [Snapshot] {
        [fieldLines(errors: s.errors, phase: s.phase, luma: s.fieldLuma, cb: s.cb, cr: s.cr),
         Snapshot(stage: .luma, arrays: ["luma": NpyArray(s.luma)], meta: [:]),
         Snapshot(stage: .bell, arrays: ["re": NpyArray(s.re), "im": NpyArray(s.im)], meta: [:]),
         Snapshot(stage: .discriminator, arrays: ["freq": NpyArray(s.freq)], meta: [:]),
         tracking(costs: s.costs, levels: s.levels, dbParity: s.dbParity, sign: s.sign),
         carrier(re: s.carrierRe, im: s.carrierIm),
         Snapshot(stage: .colour, arrays: ["colour": NpyArray(s.colour)], meta: [:]),
         repair(clean: s.clean, colour: s.colour)]
    }

    /// Runs one stage alone on the results of its predecessors.
    public static func run(_ stage: StageID, on inputs: [StageID: Snapshot]) throws -> Snapshot {
        func input(_ id: StageID) throws -> Snapshot {
            guard let s = inputs[id] else { throw SnapshotError("missing \(id.rawValue)") }
            return s
        }
        switch stage {
        case .input:
            throw SnapshotError("\(stage.rawValue) is not computed")
        case .fieldLines:
            let source = try input(.input), frame = try source.bytes("frame")
            let errors = Calibration.errors(frame, 2 * Decoder.width)
            let previous = source.meta["previousPhase"] as? Int
            guard previous.map(Geometry.all.indices.contains) ?? true else { throw SnapshotError("bad previousPhase \(previous!)") }
            let phase = Calibration.choose(errors, previous: previous)
            let lines = FieldLines.run(frame, 2 * Decoder.width, Geometry.all[phase])
            return fieldLines(errors: errors, phase: phase, luma: lines.luma, cb: lines.cb, cr: lines.cr)
        case .luma:
            return Snapshot(stage: stage, arrays: ["luma": NpyArray(LumaFilter.run(try input(.fieldLines).plane("luma")))], meta: [:])
        case .bell:
            let lines = try input(.fieldLines), cb = try lines.plane("cb"), bell = Bell.run(cb: cb, cr: try lines.plane("cr", rows: cb.height))
            return Snapshot(stage: stage, arrays: ["re": NpyArray(bell.re), "im": NpyArray(bell.im)], meta: [:])
        case .discriminator:
            let bell = try input(.bell), re = try bell.plane("re")
            return Snapshot(stage: stage, arrays: ["freq": NpyArray(Discriminator.run(re: re, im: try bell.plane("im", rows: re.height)))], meta: [:])
        case .tracking:
            let bell = try input(.bell), re = try bell.plane("re")
            let costs = LineTracker.costs(try input(.discriminator).plane("freq", rows: re.height))
            let levels = LineTracker.levels(re: re, im: try bell.plane("im", rows: re.height)), (dbParity, sign) = LineTracker.track(costs, levels)
            return tracking(costs: costs, levels: levels, dbParity: dbParity, sign: sign)
        case .carrier:
            let lines = try input(.fieldLines), bell = try input(.bell), tracking = try input(.tracking), sign: [Int] = try tracking.value("sign")
            let n = sign.count
            let (re, im) = Carrier.run(cb: try lines.plane("cb", rows: n), cr: try lines.plane("cr", rows: n), re: try bell.plane("re", rows: 2 * n),
                                       im: try bell.plane("im", rows: 2 * n), dbParity: try tracking.value("dbParity"), sign: sign)
            return carrier(re: re, im: im)
        case .colour:
            let (re, im) = try input(.carrier).carrier()
            let colour = ColourFinish.run(freq: Discriminator.run(re: re, im: im), dbParity: try input(.tracking).value("dbParity"))
            return Snapshot(stage: stage, arrays: ["colour": NpyArray(colour)], meta: [:])
        case .repair:
            let (re, im) = try input(.carrier).carrier(), colour = try input(.colour).plane("colour", rows: re.height)
            return repair(clean: ClickRepair.run(colour, re: re, im: im), colour: colour)
        case .output:
            let phase: Int = try input(.fieldLines).value("phase")
            guard Geometry.all.indices.contains(phase) else { throw SnapshotError("bad phase \(phase)") }
            let g = Geometry.all[phase]
            var frame = [UInt8](repeating: 0, count: 2 * Decoder.width * Decoder.rows)
            Compose.run(luma: try input(.luma).plane("luma", rows: g.lines), clean: try input(.repair).plane("clean", rows: g.lines), g: g,
                        dbParity: try input(.tracking).value("dbParity"), &frame, 2 * Decoder.width)
            return output(frame)
        }
    }

    /// Applies filters to `.luma` and `.repair` of a frame (and `.carrier`, for halos), which must follow the last one given to `restorer`.
    public static func restore(_ frameDir: URL, with restorer: PictureRestorer, _ filters: PictureFilters) throws -> [Snapshot] {
        let luma = try read(.luma, in: frameDir).plane("luma"), dbParity: Int = try read(.tracking, in: frameDir).value("dbParity")
        var clean = try read(.repair, in: frameDir).plane("clean", rows: luma.height)
        if filters.contains(.halos) {
            let (re, im) = try read(.carrier, in: frameDir).carrier(rows: luma.height)
            let freq = DeckBell.run(Discriminator.run(re: re, im: im), dbParity: dbParity)
            clean = ClickRepair.run(ColourFinish.run(freq: freq, dbParity: dbParity), re: re, im: im)
        }
        let picture = restorer.run(luma: luma, colour: clean, dbParity: dbParity,
                                   phase: try read(.fieldLines, in: frameDir).value("phase"), filters: filters)
        return [Snapshot(stage: .luma, arrays: ["luma": NpyArray(picture.luma)], meta: [:]), repair(clean: picture.colour, colour: clean)]
    }

    // MARK: Contents

    public func array(_ name: String) throws -> NpyArray {
        guard let array = arrays[name] else { throw SnapshotError("\(stage.rawValue): \(name).npy is missing") }
        return array
    }

    /// Files may come from other programs, and the stages do not check their inputs.
    func plane(_ name: String, rows: Int? = nil) throws -> Plane {
        guard let plane = Plane(try array(name)) else { throw SnapshotError("\(stage.rawValue): \(name).npy is not <f4") }
        let width = name == "costs" ? 4 : name == "levels" ? 2 : name == "luma" ? Decoder.width : Decoder.half
        guard plane.width == width, plane.height == rows ?? plane.height else {
            throw SnapshotError("\(stage.rawValue): \(name).npy is \(plane.height)x\(plane.width), expected \(rows.map(String.init) ?? "n")x\(width)")
        }
        return plane
    }

    private func carrier(rows: Int? = nil) throws -> (re: Plane, im: Plane) {
        let re = try plane("re", rows: rows)
        return (re, try plane("im", rows: re.height))
    }

    public func bytes(_ name: String) throws -> [UInt8] {
        let array = try self.array(name)
        guard array.kind == .byte, array.data.count == 2 * Decoder.width * Decoder.rows else { throw SnapshotError("\(stage.rawValue): \(name).npy is not a frame") }
        return [UInt8](array.data)
    }

    func value<T>(_ name: String) throws -> T {
        guard let value = meta[name] as? T else { throw SnapshotError("\(stage.rawValue): \(name) is missing from meta.json") }
        return value
    }

    /// A plain screen, which the decoder copies without running the stages.
    public var isBlank: Bool { meta["blank"] as? Bool ?? false }

    // MARK: Files

    public static func exists(_ stage: StageID, in frameDir: URL) -> Bool {
        FileManager.default.fileExists(atPath: frameDir.appendingPathComponent(stage.rawValue).appendingPathComponent("meta.json").path)
    }

    public static func read(_ stage: StageID, in frameDir: URL) throws -> Snapshot {
        let folder = frameDir.appendingPathComponent(stage.rawValue)
        guard let meta = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("meta.json"))) as? [String: Any]
        else { throw SnapshotError("\(folder.path)/meta.json is not an object") }
        var arrays: [String: NpyArray] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where url.pathExtension == "npy" {
            arrays[url.deletingPathExtension().lastPathComponent] = try NpyArray(contentsOf: url)
        }
        return Snapshot(stage: stage, arrays: arrays, meta: meta)
    }

    /// `colour` is the result of the stage before `.repair`, to show what the repair changed.
    public func write(in frameDir: URL, frame: Int, colour: Snapshot? = nil) throws {
        let folder = frameDir.appendingPathComponent(stage.rawValue)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, array) in arrays { try array.write(to: folder.appendingPathComponent(name + ".npy")) }
        var meta = self.meta
        meta["stage"] = stage.rawValue
        meta["frame"] = frame
        try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys, .prettyPrinted]).write(to: folder.appendingPathComponent("meta.json"))
        try writePreview(in: frameDir, colour: colour)
    }

    public func writePreview(in frameDir: URL, colour: Snapshot? = nil) throws {
        try picture(colour: colour).write(to: frameDir.appendingPathComponent(stage.rawValue).appendingPathComponent("preview.png"))
    }

    private func picture(colour: Snapshot?) throws -> Picture {
        /// Maps the samples of a plane, `offset` rows down.
        func panel(_ p: Plane, offset: Int = 0, _ map: @escaping (Float) -> Float) -> (width: Int, value: (Int, Int) -> Float) {
            (p.width, { map(p.data[($0 + offset) * p.width + $1]) })
        }
        switch stage {
        case .input:
            let f = try bytes("frame"), chroma = { (v: UInt8) in 128 + 4 * (Float(v) - 128) }
            return Picture(height: Decoder.rows, panels: [(720, { Float(f[$0 * 1440 + 2 * $1]) }), (360, { chroma(f[$0 * 1440 + 4 * $1 + 1]) }),
                                                          (360, { chroma(f[$0 * 1440 + 4 * $1 + 3]) })])
        case .fieldLines:
            let luma = try plane("luma")
            return Picture(height: luma.height, panels: [panel(luma) { $0 }, panel(try plane("cb")) { 128 + 4 * $0 }, panel(try plane("cr")) { 128 + 4 * $0 }])
        case .luma:
            let luma = try plane("luma")
            return Picture(height: luma.height, panels: [panel(luma) { $0 }])
        case .bell:
            let re = try plane("re"), im = try plane("im"), n = re.height / 2, h = re.width
            func size(_ offset: Int) -> (width: Int, value: (Int, Int) -> Float) {
                (h, { let i = ($0 + offset) * h + $1; return 4 * hypotf(re.data[i], im.data[i]) })
            }
            return Picture(height: n, panels: [size(0), size(n)])
        case .discriminator:
            let freq = try plane("freq"), n = freq.height / 2, map = { (f: Float) in (f + 0.6) / 1.05 * 255 }
            return Picture(height: n, panels: [panel(freq, map), panel(freq, offset: n, map)])
        case .tracking:
            let costs = try plane("costs"), dbParity: Int = try value("dbParity"), sign: [Int] = try value("sign")
            guard sign.count == costs.height else { throw SnapshotError("\(stage.rawValue): \(sign.count) signs for \(costs.height) lines") }
            return Picture(height: costs.height, panels: [(80, { 64 * costs.data[$0 * 4 + $1 / 20] }), (10, { l, _ in l & 1 == dbParity ? 255 : 0 }),
                                                          (10, { l, _ in sign[l] > 0 ? 255 : 0 })])
        case .carrier:
            let (re, im) = try carrier(), h = re.width
            return Picture(height: re.height, panels: [(h, { 4 * hypotf(re.data[$0 * h + $1], im.data[$0 * h + $1]) })])
        case .colour:
            let colour = try plane("colour")
            return Picture(height: colour.height, panels: [panel(colour) { 128 + 64 * $0 }])
        case .repair:
            let clean = try plane("clean")
            let before = try colour?.plane("colour") ?? clean
            return Picture(height: clean.height, panels: [panel(clean) { 128 + 64 * $0 },
                                                          (clean.width, { let i = $0 * clean.width + $1; return 255 * abs(clean.data[i] - before.data[i]) })])
        case .output:
            return Picture(yuv: try bytes("frame"))
        }
    }
}

extension NpyArray {
    init(_ plane: Plane) {
        self.init(.float, height: plane.height, width: plane.width, data: plane.data.withUnsafeBytes { Data($0) })
    }

    init(frame: [UInt8]) {
        self.init(.byte, height: Decoder.rows, width: 2 * Decoder.width, data: Data(frame))
    }

    public var floats: [Float]? {
        guard kind == .float else { return nil }
        return [Float](unsafeUninitializedCapacity: height * width) { buffer, count in
            count = data.copyBytes(to: buffer) / 4
        }
    }
}

extension Plane {
    init?(_ array: NpyArray) {
        guard let data = array.floats else { return nil }
        self.init(width: array.width, height: array.height, data: data)
    }
}
