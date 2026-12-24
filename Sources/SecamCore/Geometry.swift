/// How the chip stretched the field lines, for one interpolation phase.
public struct Geometry {
    /// The phases that `Calibration` chooses from.
    public static let all = (0..<20).map { Geometry(phase: Double($0) / 20) }

    public private(set) var position: [Float] = []             // field line of each output row
    public private(set) var lines = 0
    public private(set) var first: [Int] = []                  // first contributing row per line
    public private(set) var weights: [[Float]] = []            // rows -> line (regularised inverse)

    public init(phase: Double) {
        let n = Decoder.rows
        let p = (0..<n).map { Double($0) * Coefficients.step + phase }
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
