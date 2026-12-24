import Foundation

/// Recovers SECAM colour from frames an MS2107-family chip decoded as PAL.
///
/// The chip demodulates the SECAM FM carrier against its 4.4336 MHz PAL oscillator, so U + jV is
/// the carrier at baseband. It also inverts V on alternate lines (the PAL switch, whose phase
/// slips now and then) and stretches one ~275-line field to 576 rows by linear interpolation.
/// Decoding undoes the stretch, works out each line's component and V sign, then demodulates.
public final class Decoder {
    public static let width = 720, half = 360, rows = 576
    private static let step = 0.47675          // field lines per output row
    private static let carrier = 4.43361875    // MHz
    private static let rate = 6.75             // chroma MHz
    private static let vGain: Float = 1.4456   // equalises the chip's Cb and Cr gains
    private static let dbRest = Float(4.25 - carrier), drRest = Float(4.40625 - carrier)
    private static let tapsBefore = 6, taps = 49

    /// Row geometry for one interpolation phase.
    private struct Geometry {
        var position: [Float] = []             // field line of each output row
        var lines = 0
        var first: [Int] = []                  // first contributing row per line
        var weights: [[Float]] = []            // rows -> line (regularised inverse)

        init(phase: Double) {
            let n = Decoder.rows
            let p = (0..<n).map { Double($0) * Decoder.step + phase }
            position = p.map(Float.init)
            lines = Int(p[n - 1]) + 2
            // Normal equations of linear interpolation are tridiagonal.
            var diag = [Double](repeating: 0.01, count: lines), off = [Double](repeating: 0, count: lines)
            for x in p {
                let i = Int(x), f = x - Double(i)
                diag[i] += (1 - f) * (1 - f); diag[i + 1] += f * f; off[i] += f * (1 - f)
            }
            var dense = [[Double]](repeating: [Double](repeating: 0, count: n), count: lines)
            for r in 0..<n {
                let i = Int(p[r]), f = p[r] - Double(i)
                var rhs = [Double](repeating: 0, count: lines), c = rhs
                rhs[i] = 1 - f; rhs[i + 1] = f
                c[0] = off[0] / diag[0]; rhs[0] /= diag[0]
                for k in 1..<lines {
                    let m = diag[k] - off[k - 1] * c[k - 1]
                    c[k] = off[k] / m
                    rhs[k] = (rhs[k] - off[k - 1] * rhs[k - 1]) / m
                }
                for k in stride(from: lines - 2, through: 0, by: -1) { rhs[k] -= c[k] * rhs[k + 1] }
                for k in 0..<lines { dense[k][r] = rhs[k] }
            }
            for row in dense {
                let lo = row.firstIndex { abs($0) > 2e-3 } ?? 0, hi = row.lastIndex { abs($0) > 2e-3 } ?? 0
                first.append(lo); weights.append(row[lo...hi].map(Float.init))
            }
        }
    }

    private let geometries = (0..<20).map { Geometry(phase: Double($0) / 20) }
    private var chosen: Int?
    private let filterRe: [Float], filterIm: [Float], lumaTaps: [Float], colourTaps: [Float]
    private let b0: Float, b1: Float, a1: Float

    private static func lowpass(_ n: Int, _ cutoff: Double, _ rate: Double) -> [Double] {
        let h = (0..<n).map { i -> Double in
            let x = Double(i) - Double(n - 1) / 2, w = 0.54 - 0.46 * cos(2 * .pi * Double(i) / Double(n - 1))
            return w * (x == 0 ? 2 * cutoff / rate : sin(2 * .pi * cutoff / rate * x) / (.pi * x))
        }
        let sum = h.reduce(0, +)
        return h.map { $0 / sum }
    }

    public init() {
        // Receiver bell filter (centre 4.286 MHz) combined with a mild low-pass.
        let lp = Self.lowpass(7, 1.0, Self.rate), n = 1024
        var re = [Float](), im = [Float]()
        var spectrum = [(Double, Double)]()
        for k in 0..<n {
            let f = Double(k < n / 2 ? k : k - n) * Self.rate / Double(n)
            let q = (Self.carrier + f) / 4.286, x = q - 1 / q, d = 1 + 256 * x * x
            let g = lp.enumerated().reduce(0) { $0 + $1.element * cos(2 * .pi * f / Self.rate * Double($1.offset - 3)) }
            spectrum.append((g * (1 + 1.26 * 16 * x * x) / d, g * (1.26 - 16) * x / d))
        }
        for t in 0..<Self.taps {
            var r = 0.0, i = 0.0
            for k in 0..<n {
                let a = 2 * .pi * Double(k) * Double(t - Self.tapsBefore) / Double(n)
                r += spectrum[k].0 * cos(a) - spectrum[k].1 * sin(a)
                i += spectrum[k].0 * sin(a) + spectrum[k].1 * cos(a)
            }
            re.append(Float(r / Double(n))); im.append(Float(i / Double(n)))
        }
        filterRe = re; filterIm = im
        lumaTaps = Self.lowpass(31, 3.4, 13.5).map(Float.init)
        colourTaps = Self.lowpass(9, 1.3, Self.rate).map(Float.init)
        // Video de-emphasis (1 + jf/255k) / (1 + jf/85k).
        let t1 = 2 * Self.rate / (2 * .pi * 0.255), t2 = 2 * Self.rate / (2 * .pi * 0.085)
        b0 = Float((1 + t1) / (1 + t2)); b1 = Float((1 - t1) / (1 + t2)); a1 = Float((1 - t2) / (1 + t2))
    }

    public static func isBlank(_ src: UnsafePointer<UInt8>, _ stride: Int) -> Bool {
        var lo = UInt8.max, hi = UInt8.min
        for y in Swift.stride(from: 8, to: rows, by: 16) {
            for x in Swift.stride(from: 0, to: 1440, by: 34) { let v = src[y * stride + x]; lo = min(lo, v); hi = max(hi, v) }
        }
        return hi - lo < 6
    }

    /// Picks the interpolation phase that best explains the chroma rows. The adapter can switch
    /// to the other field (half a line away) at any time, so this runs on every frame.
    private func calibrate(_ src: UnsafePointer<UInt8>, _ stride: Int) -> Int {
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
                    for r in 0..<Self.rows {
                        let i = Int(g.position[r]), f = g.position[r] - Float(i)
                        let e = Float(src[r * stride + x]) - 128 - (line[i] * (1 - f) + line[i + 1] * f)
                        error += e * e
                    }
                }
                out[gi] = error
            }
        }
        let best = errors.indices.min { errors[$0] < errors[$1] }!
        if let current = chosen, errors[best] > 0.8 * errors[current] { return current }
        return best
    }

    /// Input and output are 720x576 4:2:2, Y0 Cb Y1 Cr.
    public func decode(_ src: UnsafePointer<UInt8>, _ srcStride: Int, _ dst: UnsafeMutablePointer<UInt8>, _ dstStride: Int) {
        chosen = calibrate(src, srcStride)
        let g = geometries[chosen!], n = g.lines, w = Self.width, h = Self.half
        let luma = UnsafeMutablePointer<Float>.allocate(capacity: n * w)
        let freq = UnsafeMutablePointer<Float>.allocate(capacity: 2 * n * h)   // [sign][line][x], MHz from PAL carrier
        let colour = UnsafeMutablePointer<Float>.allocate(capacity: n * h)
        let clean = UnsafeMutablePointer<Float>.allocate(capacity: n * h)
        let costs = UnsafeMutablePointer<Float>.allocate(capacity: 4 * n)      // [sign][Db, Dr] per line
        defer { luma.deallocate(); freq.deallocate(); colour.deallocate(); clean.deallocate(); costs.deallocate() }

        DispatchQueue.concurrentPerform(iterations: n) { l in demodulate(l, g, src, srcStride, luma + l * w, freq, n, costs + 4 * l) }
        let (dbParity, sign) = trackLines(costs, n)
        DispatchQueue.concurrentPerform(iterations: n) { l in
            let isDb = l & 1 == dbParity, positive = isDb == (sign[l] > 0)
            finish(freq + ((positive ? 0 : n) + l) * h, isDb, colour + l * h)
        }
        // Replace FM clicks and dropouts using the neighbouring lines of the same component.
        DispatchQueue.concurrentPerform(iterations: n) { l in
            let c = colour + l * h, a = colour + (l >= 2 ? l - 2 : l) * h, b = colour + (l + 2 < n ? l + 2 : l) * h, o = clean + l * h
            for x in 0..<h {
                let m = max(min(a[x], b[x]), min(max(a[x], b[x]), c[x]))
                o[x] = abs(c[x] - m) > 0.2 ? m : c[x]
            }
        }
        DispatchQueue.concurrentPerform(iterations: Self.rows) { r in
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
    }

    /// Rebuilds one field line, then demodulates its chroma for both possible V signs.
    private func demodulate(_ l: Int, _ g: Geometry, _ src: UnsafePointer<UInt8>, _ stride: Int,
                            _ luma: UnsafeMutablePointer<Float>, _ freq: UnsafeMutablePointer<Float>, _ n: Int,
                            _ cost: UnsafeMutablePointer<Float>) {
        let w = Self.width, h = Self.half, pad = Self.taps, rate = Float(Self.rate) / (2 * .pi)
        withUnsafeTemporary(2 * w + 8 * (h + 2 * pad)) { t in
            let sum = t, y = t + 2 * w, i = y + w + 2 * pad, q = i + h + 2 * pad, fr = q + h + 2 * pad, fi = fr + h
            for x in 0..<2 * w { sum[x] = 0 }
            for (k, weight) in g.weights[l].enumerated() {
                let row = src + (g.first[l] + k) * stride
                for x in 0..<2 * w { sum[x] += weight * Float(row[x]) }
            }
            // Luma, minus the leftover carrier above 3.4 MHz.
            for x in 0..<w + 30 { y[x] = sum[2 * max(0, min(w - 1, x - 15))] }
            for x in 0..<w { luma[x] = 0 }
            for (k, c) in lumaTaps.enumerated() { for x in 0..<w { luma[x] += c * y[x + k] } }

            let gain = g.weights[l].reduce(0, +) * 128
            for x in 0..<h + 2 * pad {
                let s = x - pad, inside = s >= 0 && s < h
                i[x] = inside ? sum[4 * s + 1] - gain : 0
                q[x] = inside ? (sum[4 * s + 3] - gain) * Self.vGain : 0
            }
            for s in 0..<2 {
                let v: Float = s == 0 ? 1 : -1, out = freq + (s * n + l) * h
                for x in 0..<h { fr[x] = 0; fi[x] = 0 }
                for k in 0..<Self.taps {
                    let a = filterRe[k], b = filterIm[k], pi = i + pad + Self.tapsBefore - k, pq = q + pad + Self.tapsBefore - k
                    for x in 0..<h { fr[x] += a * pi[x] - b * v * pq[x]; fi[x] += b * pi[x] + a * v * pq[x] }
                }
                for x in 1..<h {
                    out[x] = atan2f(fi[x] * fr[x - 1] - fr[x] * fi[x - 1], fr[x] * fr[x - 1] + fi[x] * fi[x - 1]) * rate
                }
                out[0] = out[1]
                // How implausible this line is as Db and as Dr.
                var db: Float = 0, dr: Float = 0
                for block in 0..<13 {
                    var v = Array(UnsafeBufferPointer(start: out + 12 + 24 * block, count: 24)); v.sort()
                    let m = (v[11] + v[12]) / 2, eb = abs(m - Self.dbRest) / 0.23, er = abs(m - Self.drRest) / 0.28
                    db += max(eb - 0.75, 0) + 0.15 * eb; dr += max(er - 0.75, 0) + 0.15 * er
                }
                cost[2 * s] = db / 13; cost[2 * s + 1] = dr / 13
            }
        }
    }

    /// Viterbi search for which lines carry Db and where the chip's V switch slipped.
    /// Returns the Db line parity and, per line, the V sign that applies to Db.
    private func trackLines(_ cost: UnsafePointer<Float>, _ n: Int) -> (Int, [Int]) {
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

    /// Frequency to normalised Db or Dr, band-limited and de-emphasised.
    private func finish(_ f: UnsafePointer<Float>, _ isDb: Bool, _ out: UnsafeMutablePointer<Float>) {
        let h = Self.half, rest = isDb ? Self.dbRest : Self.drRest, scale: Float = isDb ? 1 / 0.23 : 1 / 0.28
        withUnsafeTemporary(h + 8) { t in
            for x in 0..<h + 8 { t[x] = max(-1.6, min(1.6, (f[max(0, min(h - 1, x - 4))] - rest) * scale)) }
            for x in 0..<h { var s: Float = 0; for k in 0..<9 { s += colourTaps[k] * t[x + k] }; out[x] = s }
        }
        var base: Float = 0
        for x in 0..<40 { base += out[x] / 40 }
        var x1: Float = 0, y1: Float = 0
        for x in 0..<h { let v = out[x] - base; y1 = b0 * v + b1 * x1 - a1 * y1; x1 = v; out[x] = y1 + base }
    }
}

private func withUnsafeTemporary(_ count: Int, _ body: (UnsafeMutablePointer<Float>) -> Void) {
    let p = UnsafeMutablePointer<Float>.allocate(capacity: count)
    defer { p.deallocate() }
    body(p)
}
