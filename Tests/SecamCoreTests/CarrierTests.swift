@testable import SecamCore
import XCTest

/// Defects first seen on real tapes, on carriers made here.
final class CarrierTests: XCTestCase {
    private let h = Decoder.half, n = 120

    /// The two chroma planes that the chip gives for even colours, Db being on even lines. `sign` is the V sign that applies to Db.
    private func chroma(sign: [Int], size: (Int, Int) -> Float = { _, _ in 40 }, colour: (Int) -> (db: Float, dr: Float)) -> (cb: Plane, cr: Plane) {
        var cb = [Float](), cr = [Float]()
        for l in 0..<sign.count {
            let isDb = l & 1 == 0, c = colour(l), v: Float = isDb == (sign[l] > 0) ? 1 : -1
            let f = isDb ? Coefficients.dbRest + 0.23 * c.db : Coefficients.drRest + 0.28 * c.dr
            // The encoder raises the carrier away from 4.286 MHz, as the bell expects.
            let q = (Float(Coefficients.carrier) + f) / 4.286, x = q - 1 / q
            let emphasis = ((1 + 256 * x * x) / (1 + 1.26 * 1.26 * x * x)).squareRoot()
            for s in 0..<h {
                let a = 2 * .pi * f * Float(s) / Float(Coefficients.rate) + Float(l * l), r = size(l, s) * emphasis
                cb.append(r * cosf(a)); cr.append(v * r * sinf(a))
            }
        }
        return (Plane(width: h, height: sign.count, data: cb), Plane(width: h, height: sign.count, data: cr))
    }

    private func decode(_ cb: Plane, _ cr: Plane, sign: [Int]) -> (carrier: (re: Plane, im: Plane), colour: Plane) {
        let bell = Bell.run(cb: cb, cr: cr), carrier = Carrier.run(cb: cb, cr: cr, re: bell.re, im: bell.im, dbParity: 0, sign: sign)
        return (carrier, ColourFinish.run(freq: Discriminator.run(re: carrier.re, im: carrier.im), dbParity: 0))
    }

    /// A blue sky above a green field: the frequencies of the sky are as plausible with either V sign.
    func testSlipBelowABlueSkyIsFound() {
        for first in [1, -1] {
            let sign = (0..<n).map { $0 < 50 ? first : -first }
            let (cb, cr) = chroma(sign: sign) { $0 < 50 ? (0.8, 0.3) : (-0.2, 0.1) }
            let bell = Bell.run(cb: cb, cr: cr), costs = LineTracker.costs(Discriminator.run(re: bell.re, im: bell.im))
            let found = LineTracker.track(costs, LineTracker.levels(re: bell.re, im: bell.im))
            XCTAssertEqual(found.dbParity, 0)
            XCTAssertLessThanOrEqual(zip(found.sign, sign).filter { $0 != $1 }.count, 3)      // where exactly cannot be told
        }
    }

    /// Where the colours tell the signs apart, the slip is placed on its very line.
    func testSlipInGreyIsFoundExactly() {
        for line in [1, 50, 51, n - 1] {
            let sign = (0..<n).map { $0 < line ? 1 : -1 }, (cb, cr) = chroma(sign: sign) { _ in (0.1, -0.2) }
            let bell = Bell.run(cb: cb, cr: cr), costs = LineTracker.costs(Discriminator.run(re: bell.re, im: bell.im))
            let found = LineTracker.track(costs, LineTracker.levels(re: bell.re, im: bell.im))
            // A single line at either end is not worth a slip.
            XCTAssertEqual(found.sign, line == 1 ? [Int](repeating: -1, count: n) : line == n - 1 ? [Int](repeating: 1, count: n) : sign)
        }
    }

    /// Grey is grey from the first sample of the line, with either V sign. The last ones miss what follows the line.
    func testLineStartIsNotTinted() {
        let sign = (0..<n).map { $0 < 60 ? 1 : -1 }, (cb, cr) = chroma(sign: sign) { _ in (0, 0) }
        let colour = decode(cb, cr, sign: sign).colour.data
        XCTAssertLessThan(colour.indices.filter { $0 % h < h - 8 }.map { abs(colour[$0]) }.max()!, 0.001)
    }

    /// A dropout on two lines of the same component, where the median of three lines is wrong too.
    func testDropoutIsRepaired() {
        let sign = [Int](repeating: 1, count: n), hole = 150..<200
        var (cb, cr) = chroma(sign: sign) { _ in (0.3, -0.2) }
        for l in [60, 62] {
            for s in hole {         // a weak carrier at another frequency
                cb.data[l * h + s] = 6 * cosf(1.2 * Float(s)); cr.data[l * h + s] = 6 * sinf(1.2 * Float(s))
            }
        }
        let (carrier, colour) = decode(cb, cr, sign: sign), clean = ClickRepair.run(colour, re: carrier.re, im: carrier.im)
        func worst(_ p: Plane) -> Float { [60, 62].flatMap { l in hole.map { abs(p.data[l * h + $0] - 0.3) } }.max()! }
        XCTAssertGreaterThan(worst(colour), 0.5)
        XCTAssertLessThan(worst(clean), 0.15)
    }

    /// A saturated area whose carrier is weak keeps its colour up to its last line, and so do details whose carrier is good.
    func testOnlyDropoutsAreRepaired() {
        let sign = [Int](repeating: 1, count: n)
        for (size, colours) in [(Float(17), (Float(0.4), Float(-0.1))), (40, (0.09, -0.09))] {
            let (cb, cr) = chroma(sign: sign, size: { l, _ in l < 40 ? size : 40 }) { l in (l < 40 || l / 2 % 8 < 4 ? colours.0 : colours.1, 0) }
            let (carrier, colour) = decode(cb, cr, sign: sign), clean = ClickRepair.run(colour, re: carrier.re, im: carrier.im)
            XCTAssertLessThan(zip(clean.data, colour.data).map { abs($0 - $1) }.max()!, 0.01)
        }
    }

    /// Without a signal, the result stays finite.
    func testNoSignalStaysFinite() {
        let sign = [Int](repeating: 1, count: n), nothing = Plane(width: h, height: n), (carrier, colour) = decode(nothing, nothing, sign: sign)
        XCTAssertTrue(ClickRepair.run(colour, re: carrier.re, im: carrier.im).data.allSatisfy { $0.isFinite && abs($0) < 2 })
    }
}
