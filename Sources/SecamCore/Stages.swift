import Accelerate
import SecamKernels

// Each stage reads only the results of earlier ones, so that it can run alone on a snapshot.
// "Sign +" and "sign -" are the two possible states of the chip's V switch on a line: both are
// demodulated, as rows 0..<n and n..<2n, and `LineTracker` chooses.

private let width = Decoder.width, half = Decoder.half

/// Finds the interpolation phase that best explains the chroma rows. The adapter can switch
/// to the other field (half a line away) at any time, so this runs on every frame.
public enum Calibration {
    /// Unexplained energy for each of `Geometry.all`.
    public static func errors(_ src: UnsafePointer<UInt8>, _ stride: Int) -> [Float] {
        let geometries = Geometry.all, columns = 16, size = Decoder.rows * columns
        var errors = [Float](repeating: 0, count: geometries.count)
        withUnsafeTemporary(size) { samples in
            for r in 0..<Decoder.rows {
                for c in 0..<columns - 1 { samples[r * columns + c] = Float(src[r * stride + 41 + 96 * c]) - 128 }
                samples[r * columns + columns - 1] = 0
            }
            errors.withUnsafeMutableBufferPointer { out in
                let out = out.baseAddress!
                DispatchQueue.concurrentPerform(iterations: geometries.count) { gi in
                    let g = geometries[gi]
                    withUnsafeTemporary(g.lines * columns + size) { lines in
                        for l in 0..<g.lines {
                            secam_combine(samples + g.first[l] * columns, columns, g.weights[l], Int32(g.weights[l].count), lines + l * columns, Int32(columns))
                        }
                        out[gi] = secam_stretch_error(samples, lines, g.position, Int32(Decoder.rows), lines + g.lines * columns)
                    }
                }
            }
        }
        return errors
    }

    /// Index in `Geometry.all`. The phase of the previous frame is kept unless another is clearly better.
    public static func choose(_ errors: [Float], previous: Int?) -> Int {
        let best = errors.indices.min { errors[$0] < errors[$1] }!
        if let current = previous, errors[best] > 0.8 * errors[current] { return current }
        return best
    }
}

/// Undoes the vertical stretch: luma, and the chroma carrier at baseband (with equal gains), for each field line.
public enum FieldLines {
    public static func run(_ src: UnsafePointer<UInt8>, _ stride: Int, _ g: Geometry) -> (luma: Plane, cb: Plane, cr: Plane) {
        let w = width
        return Plane.together(widths: w, half, half, height: g.lines) { l, luma, cb, cr in
            withUnsafeTemporary(2 * w) { sum in
                secam_combine_bytes(src + g.first[l] * stride, stride, g.weights[l], Int32(g.weights[l].count), sum, Int32(2 * w))
                for x in 0..<w { luma[x] = sum[2 * x] }
                let gain = g.weights[l].reduce(0, +) * 128
                for s in 0..<half {
                    cb[s] = sum[4 * s + 1] - gain
                    cr[s] = (sum[4 * s + 3] - gain) * Coefficients.vGain
                }
            }
        }
    }
}

/// Luma, minus the leftover carrier above 3.4 MHz.
public enum LumaFilter {
    public static func run(_ luma: Plane) -> Plane {
        let w = luma.width, n = luma.height, taps = Coefficients.shared.luma
        return luma.read { luma in
            Plane(width: w, height: n) { l, out in
                let sum = luma + l * w
                withUnsafeTemporary(w + 30) { y in
                    for x in 0..<w + 30 { y[x] = sum[max(0, min(w - 1, x - 15))] }
                    secam_fir(y, taps, Int32(taps.count), out, Int32(w))
                }
            }
        }
    }
}

/// Receiver bell filter, for both V signs.
public enum Bell {
    public static func run(cb: Plane, cr: Plane) -> (re: Plane, im: Plane) {
        let n = cb.height, h = half, pad = Coefficients.taps, before = Coefficients.tapsBefore
        let filterRe = Coefficients.shared.bellRe, filterIm = Coefficients.shared.bellIm
        return cb.read { cb in cr.read { cr in
            Plane.pair(width: h, height: 2 * n, parts: n) { l, re, im in
                let cb = cb + l * h, cr = cr + l * h
                let re0 = re + l * h, im0 = im + l * h, re1 = re0 + n * h, im1 = im0 + n * h
                withUnsafeTemporary(2 * (h + 2 * pad)) { i in
                    let q = i + h + 2 * pad
                    for x in 0..<h + 2 * pad {
                        let s = x - pad, inside = s >= 0 && s < h
                        i[x] = inside ? cb[s] : 0
                        q[x] = inside ? cr[s] : 0
                    }
                    secam_bell(i + pad + before, q + pad + before, filterRe, filterIm, Int32(pad), re0, im0, re1, im1, Int32(h))
                }
            }
        } }
    }
}

/// Instantaneous frequency, in MHz from the PAL carrier.
public enum Discriminator {
    public static func run(re: Plane, im: Plane) -> Plane {
        let h = re.width, rows = re.height, rate = Float(Coefficients.rate) / (2 * .pi)
        return re.read { re in im.read { im in
            Plane(width: h, height: rows) { row, out in
                let fr = re + row * h, fi = im + row * h
                withUnsafeTemporary(2 * h) { y in
                    let x = y + h
                    for s in 1..<h {
                        y[s] = fi[s] * fr[s - 1] - fr[s] * fi[s - 1]
                        x[s] = fr[s] * fr[s - 1] + fi[s] * fi[s - 1]
                    }
                    var count = Int32(h - 1)
                    vvatan2f(out + 1, y + 1, x + 1, &count)
                }
                for x in 1..<h { out[x] *= rate }
                out[0] = out[1]
            }
        } }
    }
}

/// Finds which lines carry Db and where the chip's V switch slipped.
public enum LineTracker {
    /// How implausible each line is as Db and as Dr: columns Db+, Dr+, Db-, Dr-.
    public static func costs(_ freq: Plane) -> Plane {
        let n = freq.height / 2, h = freq.width
        return freq.read { freq in
            Plane(width: 4, height: n) { l, cost in
                let blocks = 13, groups = 16
                withUnsafeTemporary(25 * groups) { v in
                    let medians = v + 24 * groups
                    for s in 0..<2 {
                        let out = freq + (s * n + l) * h
                        for x in 0..<24 { for b in 0..<groups { v[groups * x + b] = b < blocks ? out[12 + 24 * b + x] : 0 } }
                        secam_medians24(v, medians)
                        var db: Float = 0, dr: Float = 0
                        for b in 0..<blocks {
                            let eb = abs(medians[b] - Coefficients.dbRest) / 0.23, er = abs(medians[b] - Coefficients.drRest) / 0.28
                            db += max(eb - 0.75, 0) + 0.15 * eb; dr += max(er - 0.75, 0) + 0.15 * er
                        }
                        cost[2 * s] = db / Float(blocks); cost[2 * s + 1] = dr / Float(blocks)
                    }
                }
            }
        }
    }

    /// Logarithm of the size of the carrier on each line, with V sign + and -.
    public static func levels(re: Plane, im: Plane) -> Plane {
        let n = re.height / 2, h = re.width, count = 39
        return re.read { re in im.read { im in
            Plane(width: 2, height: n) { l, level in
                withUnsafeTemporary(count) { v in
                    for s in 0..<2 {
                        let row = (s * n + l) * h + 12
                        for i in 0..<count { let a = re[row + 8 * i], b = im[row + 8 * i]; v[i] = (a * a + b * b).squareRoot() }
                        level[s] = logf(max(median(v, count), 1e-3))
                    }
                }
            }
        } }
    }

    /// Viterbi search. Returns the Db line parity and, per line, the V sign that applies to Db.
    ///
    /// In saturated blue, the frequency is about as plausible with the wrong sign. The bell then gives different sizes to Db and Dr lines,
    /// whereas they are the same with the right one. The sizes tell that there is a slip, but not exactly where: its own line has an odd one.
    public static func track(_ costs: Plane, _ levels: Plane) -> (dbParity: Int, sign: [Int]) {
        let n = costs.height, cost = costs.data, level = levels.data
        var best: (Float, Int, [Int])?
        for parity in 0..<2 {
            var d = SIMD2<Float>(), back = [SIMD2<Int>](repeating: SIMD2(0, 1), count: n), size = d
            for l in 0..<n {
                let isDb = l & 1 == parity
                let e = isDb ? SIMD2(cost[4 * l], cost[4 * l + 2]) : SIMD2(cost[4 * l + 3], cost[4 * l + 1])
                let now = isDb ? SIMD2(level[2 * l], level[2 * l + 1]) : SIMD2(level[2 * l + 1], level[2 * l])
                if l > 0 {
                    let before = d
                    for j in 0..<2 {
                        let stay = before[j] + max(0, min(1, abs(now[j] - size[j]) - 0.3)), slip = before[1 - j] + 3
                        if slip < stay { back[l][j] = 1 - j; d[j] = slip } else { d[j] = stay }
                    }
                }
                d += e
                size = now
            }
            var j = d[0] <= d[1] ? 0 : 1
            let total = d[j]
            var sign = [Int](repeating: 1, count: n)
            for l in stride(from: n - 1, through: 0, by: -1) { sign[l] = j == 0 ? 1 : -1; j = back[l][j] }
            if best == nil || total < best!.0 { best = (total, parity, sign) }
        }
        return (best!.1, placeSlips(best!.2, dbParity: best!.1, cost))
    }

    /// Moves each change of sign by 3 lines at most, to where the frequencies are the most plausible.
    private static func placeSlips(_ sign: [Int], dbParity: Int, _ cost: [Float]) -> [Int] {
        let n = sign.count
        func costOf(_ l: Int, _ s: Int) -> Float { cost[4 * l + (l & 1 == dbParity ? (s > 0 ? 0 : 2) : (s > 0 ? 3 : 1))] }
        var result = sign, previous = 0, slip = 1
        while let l = (slip..<n).first(where: { sign[$0] != sign[$0 - 1] }) {
            slip = (l + 1..<n).first { sign[$0] != sign[$0 - 1] } ?? n
            let before = sign[l - 1], first = max(l - 3, previous + 1), last = min(l + 3, slip - 1)
            var total: Float = 0, least: Float = 0, place = first
            for t in first..<last {         // from a slip at t to one at t + 1
                total += costOf(t, before) - costOf(t, -before)
                if total < least { least = total; place = t + 1 }
            }
            for t in first..<last { result[t] = t < place ? before : -before }
            previous = place
        }
        return result
    }
}

/// The filtered carrier of each line with the V sign that the tracker chose, as if it had been at rest before the line.
///
/// `Bell` starts each line from nothing: its own frequency, between those of Db and Dr at rest, then tints the left of the picture.
public enum Carrier {
    public static func run(cb: Plane, cr: Plane, re: Plane, im: Plane, dbParity: Int, sign: [Int]) -> (re: Plane, im: Plane) {
        let n = cb.height, h = cb.width, filters = Coefficients.shared
        return cb.read { cb in cr.read { cr in re.read { re in im.read { im in
            Plane.pair(width: h, height: n, parts: n) { l, outRe, outIm in
                let isDb = l & 1 == dbParity, isPositive = isDb == (sign[l] > 0)
                let from = (isPositive ? l : n + l) * h, to = l * h, v: Float = isPositive ? 1 : -1
                for x in 0..<h { outRe[to + x] = re[from + x]; outIm[to + x] = im[from + x] }
                var size: Float = 0
                for x in 0..<8 { size += hypotf(cb[to + x], cr[to + x]) / 8 }
                let scale = size / max(hypotf(cb[to], cr[to]), 1e-6), c = cb[to] * scale, s = v * cr[to] * scale
                for (x, onset) in (isDb ? filters.dbOnset : filters.drOnset).enumerated() {
                    outRe[to + x] += c * onset.re - s * onset.im
                    outIm[to + x] += c * onset.im + s * onset.re
                }
            }
        } } } }
    }
}

/// Removes the coloured halos of a tape whose player lacks the bell filter of SECAM recorders (LA7337 data sheet).
///
/// These record the carrier divided by 4, with raised sidebands: colour then overshoots at each edge unless the player undoes it before
/// multiplying by 4 again. Here only the phase is left, but that carrier had a constant amplitude, so it can be made again from it.
/// On a player that has the bell, this would smear colours by about 2 us.
public enum DeckBell {
    public static func run(_ freq: Plane, dbParity: Int) -> Plane {
        let h = freq.width, n = freq.height
        // Bell (1 + j1.26F) / (1 + j16F), which near its centre is a filter with one pole of the carrier at baseband.
        let centre = 4.286, t = 2 * Coefficients.rate * 2 / (2 * .pi * centre / 4), t1 = 16 * t, t2 = 1.26 * t
        let b0 = Float((1 + t2) / (1 + t1)), b1 = Float((1 - t2) / (1 + t1)), a1 = Float((1 - t1) / (1 + t1))
        let rest = Float(centre - Coefficients.carrier), turn = Float(2 * .pi / (4 * Coefficients.rate))    // radians per MHz
        let lowest = Float(3.85 - Coefficients.carrier), highest = Float(4.80 - Coefficients.carrier)
        return freq.read { freq in
            Plane(width: h, height: n) { l, out in
                let f = freq + l * h
                func step(_ x: Int) -> Float { (max(lowest, min(highest, f[x])) - rest) * turn }
                // Before the line, during blanking, the carrier was at rest.
                let w = (l & 1 == dbParity ? Coefficients.dbRest : Coefficients.drRest) * turn - rest * turn, c = cosf(w), s = sinf(w)
                var xr = c, xi = -s
                let ur = b0 + b1 * c, ui = -b1 * s, dr = 1 + a1 * c, di = -a1 * s, size = dr * dr + di * di
                let gr = (ur * dr + ui * di) / size, gi = (ui * dr - ur * di) / size
                var yr = gr * xr - gi * xi, yi = gr * xi + gi * xr
                withUnsafeTemporary(3 * h) { phase in
                    let cosine = phase + h, sine = cosine + h
                    phase[0] = 0
                    for x in 1..<h { phase[x] = phase[x - 1] + step(x) }
                    var count = Int32(h)
                    vvsincosf(sine, cosine, phase, &count)
                    // The rotation from each sample to the next takes the place of the carrier.
                    for x in 0..<h {
                        let nr = cosine[x], ni = sine[x]
                        let zr = b0 * nr + b1 * xr - a1 * yr, zi = b0 * ni + b1 * xi - a1 * yi
                        sine[x] = zi * yr - zr * yi; cosine[x] = zr * yr + zi * yi
                        (xr, xi, yr, yi) = (nr, ni, zr, zi)
                    }
                    vvatan2f(out, sine, cosine, &count)
                }
                for x in 0..<h { out[x] = out[x] / turn + rest }
            }
        }
    }
}

/// Frequency to normalised Db or Dr, band-limited and de-emphasised.
public enum ColourFinish {
    public static func run(freq: Plane, dbParity: Int) -> Plane {
        let h = freq.width, n = freq.height
        let filter = Coefficients.shared, taps = filter.colour, b0 = filter.b0, b1 = filter.b1, a1 = filter.a1
        return freq.read { freq in
            Plane(width: h, height: n) { l, out in
                let isDb = l & 1 == dbParity, f = freq + l * h
                let rest = isDb ? Coefficients.dbRest : Coefficients.drRest, scale: Float = isDb ? 1 / 0.23 : 1 / 0.28
                withUnsafeTemporary(h + 8) { t in
                    for x in 0..<h + 8 { t[x] = max(-1.6, min(1.6, (f[max(0, min(h - 1, x - 4))] - rest) * scale)) }
                    secam_fir(t, taps, Int32(taps.count), out, Int32(h))
                }
                var base: Float = 0
                for x in 0..<40 { base += out[x] / 40 }
                var x1: Float = 0, y1: Float = 0
                for x in 0..<h { let v = out[x] - base; y1 = b0 * v + b1 * x1 - a1 * y1; x1 = v; out[x] = y1 + base }
            }
        }
    }
}

/// Replaces FM clicks, then dropouts, using the neighbouring lines of the same component.
public enum ClickRepair {
    /// `re` and `im` are the results of `Carrier`.
    public static func run(_ colour: Plane, re: Plane, im: Plane) -> Plane {
        let n = colour.height, h = colour.width
        let steady = colour.read { colour in
            Plane(width: h, height: n) { l, o in
                let c = colour + l * h, a = colour + (l >= 2 ? l - 2 : l) * h, b = colour + (l + 2 < n ? l + 2 : l) * h
                for x in 0..<h {
                    let m = max(min(a[x], b[x]), min(max(a[x], b[x]), c[x]))
                    o[x] = abs(c[x] - m) > 0.2 ? m : c[x]
                }
            }
        }
        // A dropout often lasts several lines, so that the median is wrong too: what tells the good ones is the size of their carrier.
        // But that of a saturated colour may be weak as well: down to a quarter of the usual size, a line like its neighbour is kept.
        let strength = strength(re: re, im: im)
        return steady.read { steady in strength.read { strength in
            Plane(width: h, height: n) { l, o in
                let near = [(-4, Float(0.3)), (-2, 1), (2, 1), (4, 0.3)].filter { l + $0.0 >= 0 && l + $0.0 < n }
                let c = steady + l * h, own = strength + l * h, above = l >= 2 ? -2 * h : 2 * h, below = l + 2 < n ? 2 * h : -2 * h
                for x in 0..<h {
                    guard own[x] < 0.6 else { o[x] = c[x]; continue }
                    var sum: Float = 0, weights: Float = 0
                    for (down, share) in near {
                        let i = down * h + x, w = share * own[i] * own[i]
                        sum += w * c[i]; weights += w
                    }
                    let isOdd = max(0, min(1, (min(abs(c[x + above] - c[x]), abs(c[x + below] - c[x])) - 0.03) / 0.05))
                    let share = max(max(0, min(1, (0.25 - own[x]) / 0.1)), min(1, (0.6 - own[x]) / 0.3) * isOdd)
                    let part = share / (weights + own[x] * own[x] + 1e-4)
                    o[x] = c[x] + part * (sum - weights * c[x])
                }
            }
        } }
    }

    /// Size of the carrier, 1 being the usual one of the picture and the most, or the smallest in the last 2 us:
    /// the de-emphasis spreads what a dropout leaves.
    private static func strength(re: Plane, im: Plane) -> Plane {
        let n = re.height, h = re.width
        var sizes = stride(from: 0, to: re.data.count, by: 97).map { hypotf(re.data[$0], im.data[$0]) }
        let usual = sizes.withUnsafeMutableBufferPointer { median($0.baseAddress!, $0.count) }, scale = 1 / max(usual, 1e-3)
        return re.read { re in im.read { im in
            Plane(width: h, height: n) { l, out in
                let pad = 13
                withUnsafeTemporary(h + 4 + pad + h + 1) { memory in
                    let size = memory + 2, mean = memory + h + 4 + pad, re = re + l * h, im = im + l * h
                    for x in 0..<h { size[x] = scale * (re[x] * re[x] + im[x] * im[x]).squareRoot() }
                    for x in 1...2 { size[-x] = size[0]; size[h - 1 + x] = size[h - 1] }
                    for x in 0..<h { mean[x] = (size[x - 2] + size[x - 1] + size[x] + size[x + 1] + size[x + 2]) / 5 }
                    for x in 1...pad { mean[-x] = 1 }
                    mean[h] = 1
                    // Smallest of 2, 4, then 8 samples, and of the 15 from x - 13 to x + 1.
                    let least = mean - pad, count = h + pad + 1
                    for x in 0..<count - 1 { least[x] = min(least[x], least[x + 1]) }
                    for x in 0..<count - 3 { least[x] = min(least[x], least[x + 2]) }
                    for x in 0..<count - 7 { least[x] = min(least[x], least[x + 4]) }
                    for x in 0..<h { out[x] = min(1, min(least[x], least[x + 7])) }
                }
            }
        } }
    }
}

/// Stretches the field lines back to a 720x576 picture, Y0 Cb Y1 Cr.
///
/// Colours are multiplied by `saturation`, at least 1, but not beyond the legal range: both components stop together, which keeps the hue.
public enum Compose {
    public static func run(luma: Plane, clean: Plane, g: Geometry, dbParity: Int, saturation: Float = 1, _ dst: UnsafeMutablePointer<UInt8>, _ dstStride: Int) {
        let n = g.lines, w = width, h = half, cbScale = Float(0.564 / 1.505 * 224), crScale = Float(-0.713 / 1.902 * 224)
        luma.read { luma in clean.read { clean in
            inParallel(Decoder.rows) { r in
                let p = g.position[r], i = min(Int(p), n - 2), f = p - Float(i)
                let y = luma + i * w
                /// The two lines around the row that have a component, and how far it is from the first to the second.
                func lines(_ parity: Int) -> (UnsafePointer<Float>, UnsafePointer<Float>, Float) {
                    var lo = i & 1 == parity ? i : i - 1, k = (p - Float(lo)) / 2
                    if lo < 0 { lo += 2; k = 0 } else if lo + 2 >= n { k = 0 }
                    let c = clean + lo * h
                    return (c, k == 0 ? c : c + 2 * h, k)
                }
                let (cb0, cb1, cbPart) = lines(dbParity), (cr0, cr1, crPart) = lines(1 - dbParity)
                secam_compose(y, y + w, f, cb0, cb1, cbPart, cbScale, cr0, cr1, crPart, crScale, saturation, dst + r * dstStride, Int32(h))
            }
        } }
    }
}
