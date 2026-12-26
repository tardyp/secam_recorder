@testable import SecamCore
import XCTest

final class SaturationTests: XCTestCase {
    /// Cb and Cr, from 128, of a plain picture.
    private func compose(db: Float, dr: Float, _ saturation: Float) -> (cb: Float, cr: Float) {
        let g = Geometry.all[0], half = Decoder.half
        let colour = Plane(width: half, height: g.lines, data: (0..<g.lines * half).map { $0 / half & 1 == 0 ? db : dr })
        let luma = Plane(width: Decoder.width, height: g.lines, data: [Float](repeating: 120, count: g.lines * Decoder.width))
        var frame = [UInt8](repeating: 0, count: 2 * Decoder.width * Decoder.rows)
        Compose.run(luma: luma, clean: colour, g: g, dbParity: 0, saturation: saturation, &frame, 2 * Decoder.width)
        let i = 300 * 2 * Decoder.width + 4 * 100
        XCTAssertEqual(frame[i], 120)
        return (Float(frame[i + 1]) - 128, Float(frame[i + 3]) - 128)
    }

    func testPaleColoursAreMultiplied() {
        let before = compose(db: 0.3, dr: -0.2, 1), after = compose(db: 0.3, dr: -0.2, 1.8)
        XCTAssertEqual(after.cb, 1.8 * before.cb, accuracy: 1.5)
        XCTAssertEqual(after.cr, 1.8 * before.cr, accuracy: 1.5)
    }

    func testGreyStaysGrey() {
        let grey = compose(db: 0, dr: 0, 1.8)
        XCTAssertEqual(grey.cb, 0)
        XCTAssertEqual(grey.cr, 0)
    }

    /// One component reaches the limit first: the other must stop with it.
    func testVividColoursKeepTheirHue() {
        let before = compose(db: -0.45, dr: -1.1, 1), after = compose(db: -0.45, dr: -1.1, 1.8)
        XCTAssertEqual(after.cr, 112, accuracy: 1)
        XCTAssertEqual(after.cb / after.cr, before.cb / before.cr, accuracy: 0.015)
    }

    /// Beyond the limit already, as noise may be: never made paler.
    func testExcessiveColourIsLeftAlone() {
        let before = compose(db: 0.2, dr: 1.45, 1), after = compose(db: 0.2, dr: 1.45, 1.8)
        XCTAssertLessThan(before.cr, -112)
        XCTAssertEqual(after.cr, before.cr)
        XCTAssertEqual(after.cb, before.cb)
    }
}
