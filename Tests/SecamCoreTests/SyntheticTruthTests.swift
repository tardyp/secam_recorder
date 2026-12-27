import SecamCore
import XCTest

/// Compares the decoder with the ground truth written by scripts/testdata/synthetic.py.
final class SyntheticTruthTests: XCTestCase {
    private struct Simulation: Decodable {
        struct Frame: Decodable { let vSign, isDb: [Int] }
        let frames: [Frame]
    }

    /// Includes a slip of the chip's V switch at frame 3.
    func testLineTracking() throws {
        for (name, minimum) in [("synthetic-clean", 0.99), ("synthetic-cnr26", 0.95), ("synthetic-cnr20", 0.95)] {
            let folder = try XCTUnwrap(TestData.vectors(name).first)
            let simulation = try JSONDecoder().decode(Simulation.self, from: Data(contentsOf: folder.appendingPathComponent("sim.json")))
            let decoder = Decoder()
            decoder.keepsStages = true
            var signs = 0, components = 0, total = 0
            for (index, frame) in try TestData.pictures(folder.appendingPathComponent("video.yuv")).enumerated() {
                var picture = frame
                decoder.decode(frame, 2 * Decoder.width, &picture, 2 * Decoder.width)
                let truth = simulation.frames[index], stages = try XCTUnwrap(decoder.last), sign = stages.sign
                XCTAssertEqual(sign.count, truth.vSign.count, "\(name) frame \(index): lines")
                for l in 0..<min(sign.count, truth.vSign.count) {
                    let isDb = l & 1 == stages.dbParity
                    // `sign` applies to Db lines, Dr lines have the opposite one.
                    if (isDb ? sign[l] : -sign[l]) == truth.vSign[l] { signs += 1 }
                    if isDb == (truth.isDb[l] == 1) { components += 1 }
                    total += 1
                }
            }
            XCTAssertGreaterThanOrEqual(Double(signs) / Double(total), minimum, "\(name): V sign")
            XCTAssertEqual(components, total, "\(name): Db or Dr")
        }
    }

    /// Colour of the 75 % bars, near the right end of each: the first 4 us or so are SECAM's own transient,
    /// because the encoder limits the deviation of its pre-emphasised signal.
    func testColourBars() throws {
        let folder = try XCTUnwrap(TestData.vectors("synthetic-clean").first), decoder = Decoder()
        let frames = try TestData.pictures(folder.appendingPathComponent("video.yuv")), truth = try TestData.pictures(folder.appendingPathComponent("truth.yuv"))
        XCTAssertEqual(frames.count, truth.count)
        for (index, (frame, expected)) in zip(frames, truth).enumerated() {
            var actual = frame
            decoder.decode(frame, 2 * Decoder.width, &actual, 2 * Decoder.width)
            for bar in 0..<8 {
                func pair(_ position: Double) -> Int { Int((360 + 13.5 * (-26 + 6.5 * (Double(bar) + position))) / 2) }
                for (name, offset, limit) in [("Y", 0, 4.0), ("Cb", 1, 8.0), ("Cr", 3, 8.0)] {
                    var sum = 0, count = 0
                    for row in 60...120 { for x in pair(0.7)..<pair(0.95) {
                        let i = row * 1440 + 4 * x + offset
                        sum += abs(Int(actual[i]) - Int(expected[i])); count += 1
                    } }
                    XCTAssertLessThanOrEqual(Double(sum) / Double(count), limit, "frame \(index) bar \(bar): \(name)")
                }
            }
        }
    }
}
