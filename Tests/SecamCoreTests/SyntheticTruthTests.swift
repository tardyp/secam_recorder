import SecamCore
import SecamSnapshot
import XCTest

/// Compares the recorded results with the ground truth written by scripts/testdata/synthetic.py.
final class SyntheticTruthTests: XCTestCase {
    private struct Simulation: Decodable {
        struct Frame: Decodable { let vSign, isDb: [Int] }
        let frames: [Frame]
    }

    private func index(_ folder: URL) -> Int { Int(folder.lastPathComponent.dropFirst("frame-".count))! }

    /// Includes a slip of the chip's V switch at frame 3.
    func testLineTracking() throws {
        for (chunk, minimum) in [("synthetic-clean", 0.99), ("synthetic-cnr26", 0.95), ("synthetic-cnr20", 0.95)] {
            let url = TestData.root.appendingPathComponent("chunks/\(chunk)/sim.json")
            var signs = 0, components = 0, total = 0
            for (_, folder) in try TestData.frames(ofChunks: chunk) {
                let truth = try JSONDecoder().decode(Simulation.self, from: Data(contentsOf: url)).frames[index(folder)]
                let meta = try Snapshot.read(.tracking, in: folder).meta
                let dbParity = try XCTUnwrap(meta["dbParity"] as? Int), sign = try XCTUnwrap(meta["sign"] as? [Int])
                XCTAssertEqual(sign.count, truth.vSign.count, "\(chunk) \(folder.lastPathComponent): lines")
                for l in 0..<min(sign.count, truth.vSign.count) {
                    let isDb = l & 1 == dbParity
                    // `sign` applies to Db lines, Dr lines have the opposite one.
                    if (isDb ? sign[l] : -sign[l]) == truth.vSign[l] { signs += 1 }
                    if isDb == (truth.isDb[l] == 1) { components += 1 }
                    total += 1
                }
            }
            XCTAssertGreaterThanOrEqual(Double(signs) / Double(total), minimum, "\(chunk): V sign")
            XCTAssertEqual(components, total, "\(chunk): Db or Dr")
        }
    }

    /// Colour of the 75 % bars, near the right end of each: the first 4 us or so are SECAM's own transient,
    /// because the encoder limits the deviation of its pre-emphasised signal.
    func testColourBars() throws {
        let size = 2 * Decoder.width * Decoder.rows
        let truth = try? FileHandle(forReadingFrom: TestData.root.appendingPathComponent("chunks/synthetic-clean/truth.yuv"))
        for (_, folder) in try TestData.frames(ofChunks: "synthetic-clean") {
            let actual = try Snapshot.read(.output, in: folder).bytes("frame")
            let file = try XCTUnwrap(truth)
            file.seek(toFileOffset: UInt64(index(folder) * size))
            let expected = [UInt8](file.readData(ofLength: size))
            for bar in 0..<8 {
                func pair(_ position: Double) -> Int { Int((360 + 13.5 * (-26 + 6.5 * (Double(bar) + position))) / 2) }
                for (name, offset, limit) in [("Y", 0, 4.0), ("Cb", 1, 8.0), ("Cr", 3, 8.0)] {
                    var sum = 0, count = 0
                    for row in 60...120 { for x in pair(0.7)..<pair(0.95) {
                        let i = row * 1440 + 4 * x + offset
                        sum += abs(Int(actual[i]) - Int(expected[i])); count += 1
                    } }
                    XCTAssertLessThanOrEqual(Double(sum) / Double(count), limit, "\(folder.lastPathComponent) bar \(bar): \(name)")
                }
            }
        }
    }
}
