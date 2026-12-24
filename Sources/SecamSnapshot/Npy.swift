import Foundation

public struct SnapshotError: Error, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}

/// A two-dimensional array in NumPy's .npy format (version 1.0, little-endian).
public struct NpyArray: Equatable {
    public enum Kind: String { case float = "<f4", byte = "|u1", int = "<i4" }

    public let kind: Kind
    public let height, width: Int
    public let data: Data
    private var itemSize: Int { kind == .byte ? 1 : 4 }

    public init(_ kind: Kind, height: Int, width: Int, data: Data) {
        self.kind = kind; self.height = height; self.width = width; self.data = data
        precondition(data.count == height * width * itemSize)
    }

    public init(contentsOf url: URL) throws {
        let file = [UInt8](try Data(contentsOf: url))
        func invalid(_ reason: String) -> SnapshotError { SnapshotError("\(url.path): \(reason)") }
        guard file.count > 10, file[0..<8] == [0x93, 0x4E, 0x55, 0x4D, 0x50, 0x59, 1, 0] else { throw invalid("not a version 1.0 .npy file") }
        let start = 10 + Int(file[8]) + Int(file[9]) << 8
        guard start <= file.count else { throw invalid("cut header") }
        let header = String(decoding: file[10..<start], as: UTF8.self)
        func match(_ pattern: String) -> [String]? {
            let regex = try! NSRegularExpression(pattern: pattern)
            guard let m = regex.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) else { return nil }
            return (1..<m.numberOfRanges).map { String(header[Range(m.range(at: $0), in: header)!]) }
        }
        guard let descr = match("'descr': *'([^']*)'"), let kind = Kind(rawValue: descr[0]) else { throw invalid("unsupported type in \(header)") }
        guard match("'fortran_order': *(False)") != nil else { throw invalid("column-major order") }
        guard let shape = match("'shape': *\\( *(\\d+), *(\\d+) *,? *\\)"), let h = Int(shape[0]), let w = Int(shape[1]) else { throw invalid("not two-dimensional") }
        guard file.count - start == h * w * (kind == .byte ? 1 : 4) else { throw invalid("wrong size") }
        self.init(kind, height: h, width: w, data: Data(file[start...]))
    }

    public func write(to url: URL) throws {
        var header = "{'descr': '\(kind.rawValue)', 'fortran_order': False, 'shape': (\(height), \(width)), }"
        header += String(repeating: " ", count: 63 - (10 + header.utf8.count) % 64) + "\n"
        var file = Data([0x93, 0x4E, 0x55, 0x4D, 0x50, 0x59, 1, 0, UInt8(header.utf8.count & 255), UInt8(header.utf8.count >> 8)])
        file.append(Data(header.utf8))
        file.append(data)
        try file.write(to: url)
    }
}
