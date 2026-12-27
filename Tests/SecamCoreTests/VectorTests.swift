import SecamCore
import XCTest

/// Decodes the published clips on this machine and compares with the pictures recorded by scripts/testdata/pack_vectors.sh.
final class VectorTests: XCTestCase {
    /// Processors and versions of macOS do not round alike: a few bytes may fall on the other side of a half.
    private let differentBytesPerMillion = 20.0

    func testDecodedPictures() throws {
        let everything: PictureFilters = [.colourNoise, .sharpColour, .lumaNoise, .nextLines, .halos]
        for folder in try TestData.vectors() {
            let frames = try TestData.pictures(folder.appendingPathComponent("video.yuv"))
            for (name, filters, saturation) in [("plain", [], 1), ("filtered", everything, 1.4)] as [(String, PictureFilters, Float)] {
                let decoder = Decoder()
                decoder.filters = filters
                decoder.saturation = saturation
                let decoded = frames.map { frame -> [UInt8] in
                    var picture = frame
                    decoder.decode(frame, 2 * Decoder.width, &picture, 2 * Decoder.width)
                    return picture
                }
                // Only the last pictures are recorded; those before them feed the filters.
                let expected = try TestData.pictures(folder.appendingPathComponent(name + ".yuv"))
                var different = 0, worst = 0
                for (a, e) in zip(decoded.suffix(expected.count), expected) where a != e {
                    for (x, y) in zip(a, e) where x != y { different += 1; worst = max(worst, abs(Int(x) - Int(y))) }
                }
                let rate = Double(different) / Double(expected.count * expected[0].count) * 1e6
                print("\(folder.lastPathComponent) \(name): \(different) different bytes (\(String(format: "%.1f", rate)) per million), by \(worst) at most")
                XCTAssertLessThanOrEqual(worst, 1, "\(folder.lastPathComponent) \(name)")
                XCTAssertLessThanOrEqual(rate, differentBytesPerMillion, "\(folder.lastPathComponent) \(name)")
            }
        }
    }
}
