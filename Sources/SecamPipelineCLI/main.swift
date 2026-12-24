import Foundation
import SecamCore

let frameStride = 2 * Decoder.width, frameSize = frameStride * Decoder.rows

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let usage = """
usage: secam-pipeline decode <in.yuv> <out.yuv> [--frames START:END] [--bench]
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

/// Decodes from frame 0 whatever the range, so that the phase state is the app's.
func decode(_ arguments: Arguments) {
    guard arguments.positional.count == 2 else { fail(usage) }
    let reader = FrameReader(arguments.positional[0]), range = reader.range(arguments["frames"])
    guard let out = fopen(arguments.positional[1], "wb") else { fail("cannot write \(arguments.positional[1])") }
    let decoder = Decoder()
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

let command = CommandLine.arguments.dropFirst()
switch command.first {
case "decode": decode(Arguments(command.dropFirst(), options: ["frames"], flags: ["bench"]))
default: fail(usage)
}
