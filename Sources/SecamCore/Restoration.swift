import Foundation

/// Optional treatments of the decoded picture. None is applied unless asked for.
public struct PictureFilters: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Averages each colour with similar places of the same picture and of the two previous ones.
    public static let colourNoise = PictureFilters(rawValue: 1)
    /// Narrows the slow colour edges that recorders leave.
    public static let sharpColour = PictureFilters(rawValue: 2)
    /// Averages luma with the two previous pictures.
    public static let lumaNoise = PictureFilters(rawValue: 4)
    /// Makes `lumaNoise` use the next lines too, at the expense of fine detail. Nothing by itself.
    public static let nextLines = PictureFilters(rawValue: 8)
    /// Removes the coloured halos of some players: see `DeckBell`, which `Decoder` runs before the others.
    public static let halos = PictureFilters(rawValue: 16)
}

/// Applies `PictureFilters` but `halos` to successive pictures. Averages only what differs by no more than noise, so that motion leaves no trail.
/// scripts/research/IDEAS.md tells how the filters were chosen.
public final class PictureRestorer {
    private var past: [Look] = []       // latest first
    private var dbNoise = NoiseLevel(floor: 0.001), drNoise = NoiseLevel(floor: 0.001)
    private var narrowNoise = NoiseLevel(floor: 0.3), lumaNoise = NoiseLevel(floor: 0.3)

    public init() {}

    /// `phase` is the index in `Geometry.all`.
    public func run(luma: Plane, colour: Plane, dbParity: Int, phase: Int, filters: PictureFilters) -> (luma: Plane, colour: Plane) {
        var result = (luma: luma, colour: colour)
        if filters.isDisjoint(with: [.colourNoise, .lumaNoise]) { past = [] } else {
            let now = Look(luma: luma, colour: colour, dbParity: dbParity, phase: phase)
            // The adapter changed field: the lines are no longer at the same height.
            if let last = past.first, abs(last.phase - phase) > 1 || last.luma.height != luma.height { past = [] }
            measureNoise(now)
            if filters.contains(.colourNoise) {
                result.colour = ColourPatches.run(now, past, dbNoise: dbNoise.value, drNoise: drNoise.value, lumaNoise: narrowNoise.value)
            }
            if filters.contains(.lumaNoise) {
                result.luma = LumaPatches.run(now, past, noise: lumaNoise.value, nextLines: filters.contains(.nextLines))
            }
            past = [now] + past.prefix(1)
        }
        if filters.contains(.sharpColour) { result.colour = ColourSharpener.run(result.colour) }
        return result
    }

    private func measureNoise(_ now: Look) {
        let previous = past.first
        lumaNoise.update(Self.spread(now.luma, previous?.luma, from: 0, by: 1, margin: 40))
        narrowNoise.update(Self.spread(now.narrow, previous?.narrow, from: 0, by: 1, margin: 20))
        // The same component is back on the same lines after two pictures, unless the tracker failed.
        let same = past.count == 2 && past[1].dbParity == now.dbParity ? past[1].colour : nil
        dbNoise.update(Self.spread(now.colour, same, from: now.dbParity, by: 2, margin: 20))
        drNoise.update(Self.spread(now.colour, same, from: 1 - now.dbParity, by: 2, margin: 20))
    }

    /// Standard deviation of the noise, from the differences with an earlier picture or between lines `by` apart, whichever are smaller:
    /// motion inflates the former, and detail the latter.
    private static func spread(_ now: Plane, _ earlier: Plane?, from first: Int, by step: Int, margin: Int) -> Float {
        let w = now.width, lines = Array(stride(from: first, to: now.height - step, by: 2 * step)), samples = (w - 2 * margin) / 9
        func median(_ difference: (Int) -> Float) -> Float {
            var values = [Float]()
            values.reserveCapacity(lines.count * samples)
            for l in lines { for s in 0..<samples { values.append(abs(difference(l * w + margin + 9 * s))) } }
            values.sort()
            return values[values.count / 2]
        }
        var smallest = now.read { p in median { p[$0 + step * w] - p[$0] } }
        if let earlier = earlier { smallest = min(smallest, now.read { p in earlier.read { q in median { p[$0] - q[$0] } } }) }
        return smallest / (0.6745 * Float(2).squareRoot())
    }
}

/// What is needed of a picture to improve the next ones. None of it has been filtered, so errors do not build up.
struct Look {
    let luma, colour: Plane
    let narrow: Plane                   // luma at the chroma samples, with about the same bandwidth
    let dbParity, phase: Int

    init(luma: Plane, colour: Plane, dbParity: Int, phase: Int) {
        self.luma = luma; self.colour = colour; self.dbParity = dbParity; self.phase = phase
        let w = luma.width
        narrow = luma.read { luma in
            Plane(width: w / 2, height: colour.height) { l, out in
                let y = luma + l * w
                for x in 0..<w / 2 {
                    let c = 2 * x
                    out[x] = (3 * y[c] + 2 * (y[max(c - 1, 0)] + y[c + 1]) + y[max(c - 2, 0)] + y[min(c + 2, w - 1)]) / 9
                }
            }
        }
    }
}

/// Noise measured on each picture and smoothed. Follows a decrease faster than an increase, which may only be motion,
/// but starts again from a very different level that lasts: a tape after a menu or snow.
struct NoiseLevel {
    let floor: Float
    private(set) var value: Float
    private var isKnown = false
    private var higher = 0              // successive pictures far above `value`

    init(floor: Float) { self.floor = floor; value = floor }

    mutating func update(_ measured: Float) {
        let new = max(measured, floor)
        higher = new > 2 * value ? higher + 1 : 0
        if isKnown && new > value / 2 && higher < 10 { value += (new < value ? 0.1 : 0.01) * (new - value) } else { value = new; higher = 0 }
        isKnown = true
    }
}

/// About exp(-u), for u >= 0.
@inline(__always) private func falloff(_ u: Float) -> Float {
    var w = max(0, 1 - u / 16)
    w *= w; w *= w; w *= w
    return w * w
}

/// Adds the squares of the differences between two rows.
@inline(__always) private func addSquares(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ weight: Float, to sum: UnsafeMutablePointer<Float>, _ count: Int) {
    for x in 0..<count { let d = a[x] - b[x]; sum[x] += weight * d * d }
}

/// Sums over 2r + 1 samples; the ends are repeated.
@inline(__always) private func slidingSum(_ a: UnsafePointer<Float>, _ r: Int, to out: UnsafeMutablePointer<Float>, _ count: Int) {
    var sum = Float(r) * a[0]
    for x in 0...r { sum += a[x] }
    for x in 0..<count {
        out[x] = sum
        sum += a[min(x + r + 1, count - 1)] - a[max(x - r, 0)]
    }
}

/// Mean of the samples of the same component whose surroundings are alike in luma and in colour, up to noise.
enum ColourPatches {
    static func run(_ now: Look, _ past: [Look], dbNoise: Float, drNoise: Float, lumaNoise: Float) -> Plane {
        let h = now.colour.width, n = now.colour.height
        var places: [(look: Look, down: Int)] = []
        for (age, look) in ([now] + past).enumerated() where (look.dbParity != now.dbParity) == (age % 2 == 1) {
            // Components alternate from line to line, and on a given line from picture to picture.
            for down in -4...4 where (age + down) % 2 == 0 && !(age == 0 && down == 0) { places.append((look, down)) }
        }
        let lumaScale = 1 / (15 * 2 * lumaNoise * lumaNoise)            // 3 lines x 5 samples
        return now.colour.read { colour in now.narrow.read { narrow in
            Plane(width: h, height: n) { l, out in
                let sigma = l & 1 == now.dbParity ? dbNoise : drNoise
                let colourScale = 1 / (4 * 15 * 2 * sigma * sigma)      // 3 lines, the middle one counting twice, x 15 samples
                withUnsafeTemporary(4 * h) { memory in
                    let squares = memory, lumaSum = memory + h, colourSum = memory + 2 * h, weights = memory + 3 * h
                    for x in 0..<h { out[x] = colour[l * h + x]; weights[x] = 1 }
                    for (look, down) in places where l + down >= 0 && l + down < n {
                        look.narrow.read { other in
                            for x in 0..<h { squares[x] = 0 }
                            for row in l - 1...l + 1 {
                                let r = max(0, min(n - 1, row)), s = max(0, min(n - 1, r + down))
                                addSquares(narrow + r * h, other + s * h, 1, to: squares, h)
                            }
                            slidingSum(squares, 2, to: lumaSum, h)
                        }
                        look.colour.read { other in
                            for x in 0..<h { squares[x] = 0 }
                            for (row, weight) in [(l - 2, Float(1)), (l, 2), (l + 2, 1)] {
                                let isInside = min(row, row + down) >= 0 && max(row, row + down) < n, r = isInside ? row : l
                                addSquares(colour + r * h, other + (r + down) * h, weight, to: squares, h)
                            }
                            slidingSum(squares, 7, to: colourSum, h)
                            let source = other + (l + down) * h
                            for x in 0..<h {
                                let w = falloff(0.03 * max(0, lumaSum[x] * lumaScale - 1.3) + 0.5 * max(0, colourSum[x] * colourScale - 1.2))
                                out[x] += w * source[x]
                                weights[x] += w
                            }
                        }
                    }
                    for x in 0..<h { out[x] /= weights[x] }
                }
            }
        } }
    }
}

/// Mean with the same place of the previous pictures, and if asked with the next lines, where the surroundings are alike up to noise.
enum LumaPatches {
    static func run(_ now: Look, _ past: [Look], noise: Float, nextLines: Bool) -> Plane {
        let w = now.luma.width, n = now.luma.height, reach = nextLines ? 1 : 0, strictness: Float = nextLines ? 1 : 0.5
        var places: [(luma: Plane, down: Int)] = []
        for (age, look) in ([now] + past).enumerated() {
            for down in -reach...reach where !(age == 0 && down == 0) { places.append((look.luma, down)) }
        }
        let scale = 1 / (27 * 2 * noise * noise)                        // 3 lines x 9 samples
        return now.luma.read { luma in
            Plane(width: w, height: n) { l, out in
                withUnsafeTemporary(3 * w) { memory in
                    let squares = memory, sums = memory + w, weights = memory + 2 * w
                    for x in 0..<w { out[x] = luma[l * w + x]; weights[x] = 1 }
                    for (other, down) in places where l + down >= 0 && l + down < n {
                        other.read { other in
                            for x in 0..<w { squares[x] = 0 }
                            for row in l - 1...l + 1 {
                                let r = max(0, min(n - 1, row)), s = max(0, min(n - 1, r + down))
                                addSquares(luma + r * w, other + s * w, 1, to: squares, w)
                            }
                            slidingSum(squares, 4, to: sums, w)
                            let source = other + (l + down) * w
                            for x in 0..<w {
                                let share = falloff(strictness * max(0, sums[x] * scale - 1.2))
                                out[x] += share * source[x]
                                weights[x] += share
                            }
                        }
                    }
                    for x in 0..<w { out[x] /= weights[x] }
                }
            }
        }
    }
}

/// Raises the colour above 200 kHz, up to twice. More would leave halos: see scripts/research/edges.py.
enum ColourSharpener {
    static func run(_ colour: Plane) -> Plane {
        let h = colour.width, n = colour.height
        let t1 = 2 * Coefficients.rate / (2 * .pi * 0.2), t2 = 2 * Coefficients.rate / (2 * .pi * 0.4)
        let b0 = Float((1 + t1) / (1 + t2)), b1 = Float((1 - t1) / (1 + t2)), a1 = Float((1 - t2) / (1 + t2))
        return colour.read { colour in
            Plane(width: h, height: n) { l, out in
                let c = colour + l * h
                // The line is supposed to have been even before its start.
                let base = UnsafeBufferPointer(start: c, count: 12).sorted()[6]
                var x1: Float = 0, y1: Float = 0
                for x in 0..<h { let v = c[x] - base; y1 = b0 * v + b1 * x1 - a1 * y1; x1 = v; out[x] = y1 + base }
            }
        }
    }
}
