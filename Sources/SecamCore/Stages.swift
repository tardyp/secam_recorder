import Foundation

// Each stage reads only the results of earlier ones, so that it can run alone on a snapshot.
// "Sign +" and "sign -" are the two possible states of the chip's V switch on a line: both are
// demodulated, as rows 0..<n and n..<2n, and `LineTracker` chooses.

private let width = Decoder.width, half = Decoder.half

/// Finds the interpolation phase that best explains the chroma rows. The adapter can switch
/// to the other field (half a line away) at any time, so this runs on every frame.
public enum Calibration {
    /// Unexplained energy for each of `Geometry.all`.
    public static func errors(_ src: UnsafePointer<UInt8>, _ stride: Int) -> [Float] {
        let geometries = Geometry.all
        var errors = [Float](repeating: 0, count: geometries.count)
        errors.withUnsafeMutableBufferPointer { out in
            let out = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: geometries.count) { gi in
                let g = geometries[gi]
                var error: Float = 0
                var line = [Float](repeating: 0, count: g.lines)
                for x in Swift.stride(from: 41, to: 1400, by: 96) {
                    for l in 0..<g.lines {
                        var s: Float = 0
                        for (k, w) in g.weights[l].enumerated() { s += w * (Float(src[(g.first[l] + k) * stride + x]) - 128) }
                        line[l] = s
                    }
                    for r in 0..<Decoder.rows {
                        let i = Int(g.position[r]), f = g.position[r] - Float(i)
                        let e = Float(src[r * stride + x]) - 128 - (line[i] * (1 - f) + line[i + 1] * f)
                        error += e * e
                    }
                }
                out[gi] = error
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
                for x in 0..<2 * w { sum[x] = 0 }
                for (k, weight) in g.weights[l].enumerated() {
                    let row = src + (g.first[l] + k) * stride
                    for x in 0..<2 * w { sum[x] += weight * Float(row[x]) }
                }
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
                    for x in 0..<w { out[x] = 0 }
                    for (k, c) in taps.enumerated() { for x in 0..<w { out[x] += c * y[x + k] } }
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
                    for x in 0..<h { re0[x] = 0; im0[x] = 0; re1[x] = 0; im1[x] = 0 }
                    for k in 0..<pad {
                        let a = filterRe[k], b = filterIm[k], pi = i + pad + before - k, pq = q + pad + before - k
                        // Inverting V only changes the sign of its two products.
                        for x in 0..<h {
                            let ai = a * pi[x], bi = b * pi[x], aq = a * pq[x], bq = b * pq[x]
                            re0[x] += ai - bq; im0[x] += bi + aq
                            re1[x] += ai + bq; im1[x] += bi - aq
                        }
                    }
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
                for x in 1..<h {
                    out[x] = atan2f(fi[x] * fr[x - 1] - fr[x] * fi[x - 1], fr[x] * fr[x - 1] + fi[x] * fi[x - 1]) * rate
                }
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
                withUnsafeTemporary(24) { v in
                    var sorted = UnsafeMutableBufferPointer(start: v, count: 24)
                    for s in 0..<2 {
                        let out = freq + (s * n + l) * h
                        var db: Float = 0, dr: Float = 0
                        for block in 0..<13 {
                            for x in 0..<24 { v[x] = out[12 + 24 * block + x] }
                            sorted.sort()
                            let m = (v[11] + v[12]) / 2, eb = abs(m - Coefficients.dbRest) / 0.23, er = abs(m - Coefficients.drRest) / 0.28
                            db += max(eb - 0.75, 0) + 0.15 * eb; dr += max(er - 0.75, 0) + 0.15 * er
                        }
                        cost[2 * s] = db / 13; cost[2 * s + 1] = dr / 13
                    }
                }
            }
        }
    }

    /// Viterbi search. Returns the Db line parity and, per line, the V sign that applies to Db.
    public static func track(_ costs: Plane) -> (dbParity: Int, sign: [Int]) {
        let n = costs.height, cost = costs.data
        var best: (Float, Int, [Int])?
        for parity in 0..<2 {
            var d: [Float] = [0, 0], back = [[Int]](repeating: [0, 1], count: n)
            for l in 0..<n {
                let e = l & 1 == parity ? [cost[4 * l], cost[4 * l + 2]] : [cost[4 * l + 3], cost[4 * l + 1]]
                if l > 0 { for j in 0..<2 where d[1 - j] + 3 < d[j] { back[l][j] = 1 - j } }
                d = (0..<2).map { d[back[l][$0]] + (back[l][$0] == $0 ? 0 : 3) + e[$0] }
            }
            var j = d[0] <= d[1] ? 0 : 1
            let total = d[j]
            var sign = [Int](repeating: 1, count: n)
            for l in stride(from: n - 1, through: 0, by: -1) { sign[l] = j == 0 ? 1 : -1; j = back[l][j] }
            if best == nil || total < best!.0 { best = (total, parity, sign) }
        }
        return (best!.1, best!.2)
    }

    /// Row where line `l` of `lines` was demodulated with the chosen V sign.
    static func row(_ l: Int, of lines: Int, dbParity: Int, sign: [Int]) -> Int {
        (l & 1 == dbParity) == (sign[l] > 0) ? l : lines + l
    }
}

/// Removes the coloured halos of a tape whose player lacks the bell filter of SECAM recorders (LA7337 data sheet).
///
/// These record the carrier divided by 4, with raised sidebands: colour then overshoots at each edge unless the player undoes it before
/// multiplying by 4 again. Here only the phase is left, but that carrier had a constant amplitude, so it can be made again from it.
/// On a player that has the bell, this would smear colours by about 2 us.
public enum DeckBell {
    /// Only the rows of `freq` that the tracker chose are computed; the others are 0.
    public static func run(_ freq: Plane, dbParity: Int, sign: [Int]) -> Plane {
        let n = freq.height / 2, h = freq.width
        // Bell (1 + j1.26F) / (1 + j16F), which near its centre is a filter with one pole of the carrier at baseband.
        let centre = 4.286, t = 2 * Coefficients.rate * 2 / (2 * .pi * centre / 4), t1 = 16 * t, t2 = 1.26 * t
        let b0 = Float((1 + t2) / (1 + t1)), b1 = Float((1 - t2) / (1 + t1)), a1 = Float((1 - t1) / (1 + t1))
        let rest = Float(centre - Coefficients.carrier), turn = Float(2 * .pi / (4 * Coefficients.rate))    // radians per MHz
        let lowest = Float(3.85 - Coefficients.carrier), highest = Float(4.80 - Coefficients.carrier)
        return freq.read { freq in
            Plane(width: h, height: 2 * n) { row, out in
                for x in 0..<h { out[x] = 0 }
                guard row == LineTracker.row(row % n, of: n, dbParity: dbParity, sign: sign) else { return }
                let f = freq + row * h
                func step(_ x: Int) -> Float { (max(lowest, min(highest, f[x])) - rest) * turn }
                // Before the line, during blanking, the carrier was at rest.
                let w = ((row % n) & 1 == dbParity ? Coefficients.dbRest : Coefficients.drRest) * turn - rest * turn, c = cosf(w), s = sinf(w)
                var xr = c, xi = -s
                let ur = b0 + b1 * c, ui = -b1 * s, dr = 1 + a1 * c, di = -a1 * s, size = dr * dr + di * di
                let gr = (ur * dr + ui * di) / size, gi = (ui * dr - ur * di) / size
                var yr = gr * xr - gi * xi, yi = gr * xi + gi * xr, phase: Float = 0
                for x in 0..<h {
                    if x > 0 { phase += step(x) }
                    let nr = cosf(phase), ni = sinf(phase)
                    let zr = b0 * nr + b1 * xr - a1 * yr, zi = b0 * ni + b1 * xi - a1 * yi
                    out[x] = atan2f(zi * yr - zr * yi, zr * yr + zi * yi) / turn + rest
                    (xr, xi, yr, yi) = (nr, ni, zr, zi)
                }
            }
        }
    }
}

/// Frequency to normalised Db or Dr, band-limited and de-emphasised.
public enum ColourFinish {
    public static func run(freq: Plane, dbParity: Int, sign: [Int]) -> Plane {
        let n = freq.height / 2, h = freq.width
        let filter = Coefficients.shared, taps = filter.colour, b0 = filter.b0, b1 = filter.b1, a1 = filter.a1
        return freq.read { freq in
            Plane(width: h, height: n) { l, out in
                let isDb = l & 1 == dbParity, f = freq + LineTracker.row(l, of: n, dbParity: dbParity, sign: sign) * h
                let rest = isDb ? Coefficients.dbRest : Coefficients.drRest, scale: Float = isDb ? 1 / 0.23 : 1 / 0.28
                withUnsafeTemporary(h + 8) { t in
                    for x in 0..<h + 8 { t[x] = max(-1.6, min(1.6, (f[max(0, min(h - 1, x - 4))] - rest) * scale)) }
                    for x in 0..<h { var s: Float = 0; for k in 0..<9 { s += taps[k] * t[x + k] }; out[x] = s }
                }
                var base: Float = 0
                for x in 0..<40 { base += out[x] / 40 }
                var x1: Float = 0, y1: Float = 0
                for x in 0..<h { let v = out[x] - base; y1 = b0 * v + b1 * x1 - a1 * y1; x1 = v; out[x] = y1 + base }
            }
        }
    }
}

/// Replaces FM clicks and dropouts using the neighbouring lines of the same component.
public enum ClickRepair {
    public static func run(_ colour: Plane) -> Plane {
        let n = colour.height, h = colour.width
        return colour.read { colour in
            Plane(width: h, height: n) { l, o in
                let c = colour + l * h, a = colour + (l >= 2 ? l - 2 : l) * h, b = colour + (l + 2 < n ? l + 2 : l) * h
                for x in 0..<h {
                    let m = max(min(a[x], b[x]), min(max(a[x], b[x]), c[x]))
                    o[x] = abs(c[x] - m) > 0.2 ? m : c[x]
                }
            }
        }
    }
}

/// Stretches the field lines back to a 720x576 picture, Y0 Cb Y1 Cr.
public enum Compose {
    public static func run(luma: Plane, clean: Plane, g: Geometry, dbParity: Int, _ dst: UnsafeMutablePointer<UInt8>, _ dstStride: Int) {
        let n = g.lines, w = width, h = half
        luma.read { luma in clean.read { clean in
            inParallel(Decoder.rows) { r in
                let p = g.position[r], i = min(Int(p), n - 2), f = p - Float(i)
                let out = dst + r * dstStride, y0 = luma + i * w, y1 = y0 + w
                for x in 0..<w { out[2 * x] = UInt8(max(1, min(254, y0[x] + (y1[x] - y0[x]) * f + 0.5))) }
                for (parity, offset, scale) in [(dbParity, 1, Float(0.564 / 1.505 * 224)), (1 - dbParity, 3, Float(-0.713 / 1.902 * 224))] {
                    var lo = i & 1 == parity ? i : i - 1, k = (p - Float(lo)) / 2
                    if lo < 0 { lo += 2; k = 0 } else if lo + 2 >= n { k = 0 }
                    let c0 = clean + lo * h, c1 = k == 0 ? c0 : c0 + 2 * h
                    for x in 0..<h { out[4 * x + offset] = UInt8(max(1, min(254, 128.5 + scale * (c0[x] + (c1[x] - c0[x]) * k)))) }
                }
            }
        } }
    }
}
