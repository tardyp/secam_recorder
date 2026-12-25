@testable import SecamCore
import XCTest

final class DeckBellTests: XCTestCase {
    private let h = Decoder.half, carrier = Coefficients.carrier, rate = Coefficients.rate

    /// Frequency, in MHz from the PAL carrier, that comes out of a player without the bell for a carrier divided by 4 recorded
    /// through the raised sidebands of the data sheet. `truth` is periodic; the filter is applied to its spectrum.
    private func played(_ truth: [Double]) -> [Double] {
        let n = truth.count, centre = 4.286 / 4
        // A whole number of turns, so that the period has no jump.
        let mean = truth.reduce(0, +) / Double(n), turns = ((mean + carrier - 4.286) / 4 * Double(n) / rate).rounded()
        let shift = turns * rate / Double(n) - (mean + carrier - 4.286) / 4
        var phase = 0.0
        let carriers = truth.map { f -> (Double, Double) in
            phase += 2 * .pi * ((f + carrier - 4.286) / 4 + shift) / rate
            return (cos(phase), sin(phase))
        }
        func transform(_ x: [(Double, Double)], _ direction: Double) -> [(Double, Double)] {
            (0..<n).map { k in
                var re = 0.0, im = 0.0
                for (i, v) in x.enumerated() {
                    let a = direction * 2 * .pi * Double(i * k % n) / Double(n), c = cos(a), s = sin(a)
                    re += v.0 * c - v.1 * s; im += v.0 * s + v.1 * c
                }
                return (re, im)
            }
        }
        let recorded = transform(carriers, -1).enumerated().map { k, v -> (Double, Double) in
            let f = centre + Double(k < n / 2 ? k : k - n) * rate / Double(n)
            guard f > 0.3 else { return (0, 0) }
            // (1 + j16F) / (1 + j1.26F)
            let x = f / centre - centre / f, size = 1 + 1.26 * 1.26 * x * x
            let re = (1 + 16 * 1.26 * x * x) / size, im = (16 - 1.26) * x / size
            return (v.0 * re - v.1 * im, v.0 * im + v.1 * re)
        }
        let tape = transform(recorded, 1)
        return (0..<n).map { i in
            let a = tape[i], b = tape[(i + n - 1) % n]
            return (4 * (atan2(a.1 * b.0 - a.0 * b.1, a.0 * b.0 + a.1 * b.1) * rate / (2 * .pi) - shift)) + 4.286 - carrier
        }
    }

    /// Edges of colour come back as they were recorded, on lines of both components and both V signs.
    func testHalosAreRemoved() {
        let truth = [(Coefficients.dbRest, 0.10), (Coefficients.drRest, -0.10)].map { rest, step in
            (0..<720).map { Double(rest) + ((300..<560).contains($0) ? step : 0) }
        }
        let tape = truth.map(played), start = 160, sign = [1, 1, -1, -1], n = sign.count
        var data = [Float](repeating: 9, count: 2 * n * h)         // the other V sign gives nonsense
        for l in 0..<n {
            let isDb = l & 1 == 0, row = isDb == (sign[l] > 0) ? l : n + l
            for x in 0..<h { data[row * h + x] = Float(tape[l & 1][start + x]) }
        }
        let result = DeckBell.run(Plane(width: h, height: 2 * n, data: data), dbParity: 0, sign: sign)
        for l in 0..<n {
            let isDb = l & 1 == 0, row = isDb == (sign[l] > 0) ? l : n + l, step = isDb ? 0.10 : -0.10
            /// Colour from 0 to 1 across the edges, at x = 140 and beyond the end of the line.
            func profile(_ value: (Int) -> Double) -> [Double] { (40..<h).map { (value($0) - truth[l & 1][start]) / step } }
            func error(_ p: [Double]) -> Double { (zip(p, 40...).reduce(0) { $0 + pow($1.0 - ($1.1 < 140 ? 0 : 1), 2) } / Double(p.count)).squareRoot() }
            let before = profile { tape[l & 1][start + $0] }, after = profile { Double(result.data[row * h + $0]) }
            XCTAssertGreaterThan(before.max()!, 1.5)
            // What is left comes from the amplitude, which the player lost.
            XCTAssertLessThan(after.max()!, 1.07)
            XCTAssertLessThan(error(after), error(before) / 5)
            XCTAssertEqual(Double(40 + after.firstIndex { $0 > 0.5 }!), 140, accuracy: 1)
        }
    }

    /// Grey stays exactly where it was, from the first sample of the line. An even colour settles after the blanking.
    func testEvenColoursAreKept() {
        for (parity, rest) in [(0, Coefficients.dbRest), (1, Coefficients.drRest)] {
            for f in [rest, rest - 0.23, rest + 0.23] {
                let result = DeckBell.run(Plane(width: h, height: 2, data: [Float](repeating: f, count: 2 * h)), dbParity: parity, sign: [parity == 0 ? 1 : -1])
                for x in (f == rest ? 0 : 250)..<h { XCTAssertEqual(result.data[x], f, accuracy: 1e-3) }
            }
        }
    }

    /// Without a signal, or with the wildest noise, the result stays finite.
    func testNoiseStaysFinite() {
        var generator = SystemRandomNumberGenerator()
        for level: Float in [0, 3.375] {
            let data = (0..<2 * h).map { _ in level == 0 ? 0 : Float.random(in: -level...level, using: &generator) }
            let result = DeckBell.run(Plane(width: h, height: 2, data: data), dbParity: 0, sign: [-1])
            XCTAssertTrue(result.data.allSatisfy { $0.isFinite && abs($0) < 14 })
        }
    }
}
