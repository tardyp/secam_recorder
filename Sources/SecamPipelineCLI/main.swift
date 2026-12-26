import Foundation
import SecamCore
import SecamSnapshot

let frameStride = 2 * Decoder.width, frameSize = frameStride * Decoder.rows

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let filterNames: [(String, PictureFilters)] = [("colour-noise", .colourNoise), ("sharp-colour", .sharpColour), ("luma-noise", .lumaNoise), ("next-lines", .nextLines), ("halos", .halos)]

let usage = """
usage: secam-pipeline decode <in.yuv> <out.yuv> [--frames START:END] [--filters a,b,...] [--saturation 1.4] [--bench]
       secam-pipeline snapshot <in.yuv> --out <dir> [--frames START:END] [--stages a,b,...]
       secam-pipeline stage <name> --frame-dir <dir> [--out <dir>]
       secam-pipeline rerun --from <name> --frame-dir <dir> --out <dir>
       secam-pipeline restore <dir of successive frame-*> --out <dir> --filters a,b,...
       secam-pipeline preview <frame-dir>
stages: \(StageID.allCases.map { $0.name }.joined(separator: " "))
filters: \(filterNames.map { $0.0 }.joined(separator: " "))
"""

/// Positional arguments and `--name value` options; names in `flags` take no value.
struct Arguments {
    private(set) var positional: [String] = []
    private var options: [String: String] = [:]

    init(_ arguments: ArraySlice<String>, options known: Set<String>, flags: Set<String> = []) {
        var rest = arguments
        while let a = rest.popFirst() {
            guard a.hasPrefix("--") else { positional.append(a); continue }
            let name = String(a.dropFirst(2))
            if flags.contains(name) { options[name] = "" } else if known.contains(name), let value = rest.popFirst() {
                options[name] = value
            } else { fail("bad option \(a)\n\(usage)") }
        }
    }

    subscript(_ name: String) -> String? { options[name] }
}

/// 720x576 4:2:2 frames, one after the other.
final class FrameReader {
    let count: Int
    private let file: UnsafeMutablePointer<FILE>
    private let path: String

    init(_ path: String) {
        self.path = path
        guard let file = fopen(path, "rb") else { fail("cannot open \(path)") }
        self.file = file
        fseeko(file, 0, SEEK_END)
        let size = Int(ftello(file))
        fseeko(file, 0, SEEK_SET)
        guard size > 0, size % frameSize == 0 else { fail("\(path): size \(size) is not a multiple of \(frameSize)") }
        count = size / frameSize
    }

    deinit { fclose(file) }

    func next(_ buffer: inout [UInt8]) {
        guard fread(&buffer, 1, frameSize, file) == frameSize else { fail("\(path): read error") }
    }

    func range(_ text: String?) -> Range<Int> {
        guard let text = text else { return 0..<count }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 2, let start = parts[0], let end = parts[1], start >= 0, start < end, end <= count
        else { fail("bad range \(text) for \(count) frames") }
        return start..<end
    }
}

func filters(_ text: String?) -> PictureFilters {
    PictureFilters((text ?? "").split(separator: ",").map { name in
        guard let filter = filterNames.first(where: { $0.0 == name }) else { fail("unknown filter \(name)\n\(usage)") }
        return filter.1
    })
}

/// Decodes from frame 0 whatever the range, so that the phase state is the app's.
func decode(_ arguments: Arguments) {
    guard arguments.positional.count == 2 else { fail(usage) }
    let reader = FrameReader(arguments.positional[0]), range = reader.range(arguments["frames"])
    var from = stat(), to = stat()
    if stat(arguments.positional[0], &from) == 0, stat(arguments.positional[1], &to) == 0, from.st_dev == to.st_dev, from.st_ino == to.st_ino {
        fail("the output would overwrite the input")
    }
    guard let out = fopen(arguments.positional[1], "wb") else { fail("cannot write \(arguments.positional[1])") }
    let decoder = Decoder()
    decoder.filters = filters(arguments["filters"])
    if let text = arguments["saturation"] {
        guard let saturation = Float(text), saturation >= 1 else { fail("bad saturation \(text): at least 1") }
        decoder.saturation = saturation
    }
    var src = [UInt8](repeating: 0, count: frameSize), dst = src
    var elapsed: UInt64 = 0, timed = 0
    for frame in 0..<range.upperBound {
        reader.next(&src)
        if Decoder.isBlank(src, frameStride) { dst = src } else {
            let start = DispatchTime.now().uptimeNanoseconds
            decoder.decode(src, frameStride, &dst, frameStride)
            if frame >= 5 { elapsed += DispatchTime.now().uptimeNanoseconds - start; timed += 1 }
        }
        if frame >= range.lowerBound, fwrite(dst, 1, frameSize, out) != frameSize { fail("write error") }
    }
    guard fclose(out) == 0 else { fail("write error") }
    if arguments["bench"] != nil {
        let mean = timed > 0 ? Double(elapsed) / Double(timed) / 1e6 : 0
        FileHandle.standardError.write(Data(String(format: "bench ms/frame=%.3f frames=%d\n", mean, timed).utf8))
    }
}

func stageID(_ name: String) -> StageID {
    guard let stage = StageID(name: name) else { fail("unknown stage \(name)\n\(usage)") }
    return stage
}

func snapshot(_ arguments: Arguments) throws {
    guard arguments.positional.count == 1, let out = arguments["out"] else { fail(usage) }
    let reader = FrameReader(arguments.positional[0]), range = reader.range(arguments["frames"])
    let stages = arguments["stages"].map { Set($0.split(separator: ",").map { stageID(String($0)) }) } ?? Set(StageID.allCases)
    let decoder = Decoder()
    decoder.keepsStages = true
    var src = [UInt8](repeating: 0, count: frameSize), dst = src
    for frame in 0..<range.upperBound {
        reader.next(&src)
        let isBlank = Decoder.isBlank(src, frameStride), previousPhase = decoder.previousPhase
        if isBlank { dst = src } else { decoder.decode(src, frameStride, &dst, frameStride) }
        guard frame >= range.lowerBound else { continue }
        let results = [Snapshot.input(src, previousPhase: previousPhase, isBlank: isBlank)] + (isBlank ? [] : Snapshot.all(decoder.last!))
            + [Snapshot.output(dst, isBlank: isBlank)]
        let folder = URL(fileURLWithPath: out).appendingPathComponent(String(format: "frame-%06d", frame))
        let colour = results.first { $0.stage == .colour }
        for result in results where stages.contains(result.stage) { try result.write(in: folder, frame: frame, colour: colour) }
    }
}

/// Runs stages one by one from the results found in `out`, or else in `frameDir`.
func run(_ stages: [StageID], frameDir: URL, out: URL) throws {
    let folders = out == frameDir ? [frameDir] : [out, frameDir]
    func find(_ stage: StageID) throws -> Snapshot? {
        try folders.first { Snapshot.exists(stage, in: $0) }.map { try Snapshot.read(stage, in: $0) }
    }
    // Plain screens are copied: only the output exists.
    if let screen = try [StageID.input, .output].lazy.compactMap({ try find($0) }).first(where: { $0.isBlank }) {
        guard stages.contains(.output) else { fail("\(frameDir.path) is a plain screen, without \(stages[0].rawValue)") }
        return try Snapshot.output(screen.bytes("frame"), isBlank: true).write(in: out, frame: screen.meta["frame"] as? Int ?? 0)
    }
    for stage in stages {
        var inputs: [StageID: Snapshot] = [:]
        for id in stage.predecessors {
            guard let input = try find(id) else { fail("missing \(id.rawValue) in \(folders.map { $0.path }.joined(separator: ", "))") }
            inputs[id] = input
        }
        guard let first = stage.predecessors.first else { fail("\(stage.name) is not computed") }
        try Snapshot.run(stage, on: inputs).write(in: out, frame: inputs[first]!.meta["frame"] as? Int ?? 0, colour: inputs[.colour])
    }
}

/// Applies filters to the results of the stages, for scripts/research.
func restore(_ frames: URL, out: URL, _ filters: PictureFilters) throws {
    let restorer = PictureRestorer()
    let folders = try FileManager.default.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix("frame-") }.sorted { $0.path < $1.path }
    guard !folders.isEmpty else { fail("no frame-* in \(frames.path)") }
    for folder in folders where Snapshot.exists(.repair, in: folder) {
        for result in try Snapshot.restore(folder, with: restorer, filters) {
            try result.write(in: out.appendingPathComponent(folder.lastPathComponent), frame: Int(folder.lastPathComponent.dropFirst(6)) ?? 0)
        }
    }
}

func preview(_ frameDir: URL) throws {
    let stages = StageID.allCases.filter { Snapshot.exists($0, in: frameDir) }
    guard !stages.isEmpty else { fail("no stage in \(frameDir.path)") }
    let colour = stages.contains(.colour) ? try Snapshot.read(.colour, in: frameDir) : nil
    for stage in stages { try Snapshot.read(stage, in: frameDir).writePreview(in: frameDir, colour: colour) }
}

func folder(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL }

let command = CommandLine.arguments.dropFirst(), rest = command.dropFirst()
do {
    switch command.first {
    case "decode":
        decode(Arguments(rest, options: ["frames", "filters", "saturation"], flags: ["bench"]))
    case "snapshot":
        try snapshot(Arguments(rest, options: ["out", "frames", "stages"]))
    case "stage":
        let arguments = Arguments(rest, options: ["frame-dir", "out"])
        guard arguments.positional.count == 1, let frameDir = arguments["frame-dir"] else { fail(usage) }
        try run([stageID(arguments.positional[0])], frameDir: folder(frameDir), out: folder(arguments["out"] ?? frameDir))
    case "rerun":
        let arguments = Arguments(rest, options: ["from", "frame-dir", "out"])
        guard arguments.positional.isEmpty, let from = arguments["from"], let frameDir = arguments["frame-dir"], let out = arguments["out"] else { fail(usage) }
        try run(Array(StageID.allCases.drop { $0 != stageID(from) }), frameDir: folder(frameDir), out: folder(out))
    case "restore":
        let arguments = Arguments(rest, options: ["out", "filters"])
        guard arguments.positional.count == 1, let out = arguments["out"], let names = arguments["filters"] else { fail(usage) }
        try restore(folder(arguments.positional[0]), out: folder(out), filters(names))
    case "preview":
        let arguments = Arguments(rest, options: [])
        guard arguments.positional.count == 1 else { fail(usage) }
        try preview(folder(arguments.positional[0]))
    default:
        fail(usage)
    }
} catch { fail("\(error)") }
