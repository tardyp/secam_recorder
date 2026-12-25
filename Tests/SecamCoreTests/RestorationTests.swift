@testable import SecamCore
import XCTest

final class RestorationTests: XCTestCase {
    private let lines = 60, w = Decoder.width, h = Decoder.half
    private var generator = Generator()

    /// Repeatable random numbers.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64 = 1
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private func plane(_ width: Int, noise: Float = 0, _ value: (Int, Int) -> Float) -> Plane {
        var data = [Float]()
        for l in 0..<lines { for x in 0..<width { data.append(value(l, x) + noise * (Float.random(in: -1...1, using: &generator) + Float.random(in: -1...1, using: &generator))) } }
        return Plane(width: width, height: lines, data: data)
    }

    private func spread(_ p: Plane, _ q: Plane) -> Float {
        (zip(p.data, q.data).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Float(p.data.count)).squareRoot()
    }

    /// Gives `count` noisy looks at a still picture whose Db is 0.5 and Dr -0.5, and returns the last look and its result.
    private func show(_ restorer: PictureRestorer, _ filters: PictureFilters, count: Int, luma: Float = 120, phase: Int = 7)
        -> (given: (luma: Plane, colour: Plane), result: (luma: Plane, colour: Plane), truth: (luma: Plane, colour: Plane)) {
        var last: ((luma: Plane, colour: Plane), (luma: Plane, colour: Plane), (luma: Plane, colour: Plane))!
        for t in 0..<count {
            let parity = t % 2, truth = (luma: plane(w) { _, _ in luma }, colour: plane(h) { l, _ in l & 1 == parity ? 0.5 : -0.5 })
            let given = (luma: plane(w, noise: 4) { _, _ in luma }, colour: plane(h, noise: 0.03) { l, _ in l & 1 == parity ? 0.5 : -0.5 })
            last = (given, restorer.run(luma: given.luma, colour: given.colour, dbParity: parity, phase: phase, filters: filters), truth)
        }
        return last
    }

    func testNoFilterChangesNothing() {
        let (given, result, _) = show(PictureRestorer(), [], count: 3)
        XCTAssertEqual(result.luma.data, given.luma.data)
        XCTAssertEqual(result.colour.data, given.colour.data)
    }

    func testEachFilterReducesItsNoiseOnly() {
        let colour = show(PictureRestorer(), .colourNoise, count: 6)
        XCTAssertLessThan(spread(colour.result.colour, colour.truth.colour), 0.45 * spread(colour.given.colour, colour.truth.colour))
        XCTAssertEqual(colour.result.luma.data, colour.given.luma.data)
        let luma = show(PictureRestorer(), .lumaNoise, count: 6), strong = show(PictureRestorer(), [.lumaNoise, .nextLines], count: 6)
        XCTAssertLessThan(spread(luma.result.luma, luma.truth.luma), 0.7 * spread(luma.given.luma, luma.truth.luma))
        XCTAssertLessThan(spread(strong.result.luma, strong.truth.luma), 0.5 * spread(strong.given.luma, strong.truth.luma))
        XCTAssertEqual(luma.result.colour.data, luma.given.colour.data)
    }

    /// A menu, then snow, before the tape: the noise of the tape must be known at once, or nearly so.
    func testNoiseFollowsAChangeOfSignal() {
        let restorer = PictureRestorer(), luma = plane(w) { _, _ in 60 }, colour = plane(h) { _, _ in 0 }
        for t in 0..<100 { _ = restorer.run(luma: luma, colour: colour, dbParity: t % 2, phase: 7, filters: .lumaNoise) }
        let afterMenu = show(restorer, .lumaNoise, count: 14)
        XCTAssertLessThan(spread(afterMenu.result.luma, afterMenu.truth.luma), 0.7 * spread(afterMenu.given.luma, afterMenu.truth.luma))
        for t in 0..<100 {
            _ = restorer.run(luma: plane(w, noise: 100) { _, _ in 120 }, colour: colour, dbParity: t % 2, phase: 7, filters: .lumaNoise)
        }
        let afterSnow = show(restorer, .lumaNoise, count: 1)
        XCTAssertLessThan(spread(afterSnow.result.luma, afterSnow.truth.luma), 4)
    }

    /// The first picture after a cut must show nothing of the previous scene.
    func testCutLeavesNoGhost() {
        let restorer = PictureRestorer()
        _ = show(restorer, [.colourNoise, .lumaNoise, .nextLines], count: 6)
        let parity = 0, luma = plane(w, noise: 4) { _, _ in 60 }, colour = plane(h, noise: 0.03) { l, _ in l & 1 == parity ? -0.3 : 0.2 }
        let result = restorer.run(luma: luma, colour: colour, dbParity: parity, phase: 7, filters: [.colourNoise, .lumaNoise, .nextLines])
        XCTAssertLessThan(spread(result.luma, plane(w) { _, _ in 60 }), 4)
        XCTAssertLessThan(spread(result.colour, plane(h) { l, _ in l & 1 == parity ? -0.3 : 0.2 }), 0.03)
    }

    /// A tracker that takes Db for Dr on one picture must not spoil the next ones.
    func testWrongParityIsNotAveraged() {
        let restorer = PictureRestorer()
        _ = show(restorer, .colourNoise, count: 5)
        let wrong = plane(h, noise: 0.03) { l, _ in l & 1 == 0 ? 0.5 : -0.5 }, luma = plane(w, noise: 4) { _, _ in 120 }
        _ = restorer.run(luma: luma, colour: wrong, dbParity: 0, phase: 7, filters: .colourNoise)
        let next = plane(h, noise: 0.03) { l, _ in l & 1 == 0 ? 0.5 : -0.5 }
        let result = restorer.run(luma: luma, colour: next, dbParity: 0, phase: 7, filters: .colourNoise)
        XCTAssertLessThan(spread(result.colour, plane(h) { l, _ in l & 1 == 0 ? 0.5 : -0.5 }), 0.03)
    }

    /// After the adapter changes field, the first picture must be treated alone, like the first of a tape.
    func testFieldChangeForgetsThePast() {
        let restorer = PictureRestorer()
        _ = show(restorer, .lumaNoise, count: 4, phase: 7)
        let changed = show(restorer, .lumaNoise, count: 1, phase: 17)
        XCTAssertEqual(changed.result.luma.data, changed.given.luma.data)
    }

    /// Edges get steeper; even areas keep their colour.
    func testSharpening() {
        let slow = plane(h) { _, x in x < 100 ? 0 : 0.4 * (1 - exp(-Float(x - 100) / 10)) }
        let sharp = PictureRestorer().run(luma: plane(w) { _, _ in 120 }, colour: slow, dbParity: 0, phase: 0, filters: .sharpColour).colour
        XCTAssertGreaterThan(sharp.data[105], 1.2 * slow.data[105])
        XCTAssertLessThan(sharp.data[0..<h].max()!, 0.41)
        XCTAssertEqual(sharp.data[50], 0, accuracy: 1e-4)
        XCTAssertEqual(sharp.data[h - 1], 0.4, accuracy: 0.002)
    }
}
