import Foundation

/// Constants of the signal and filters of the decoder.
public struct Coefficients {
    public static let shared = Coefficients()

    public static let step = 0.47675          // field lines per output row
    public static let carrier = 4.43361875    // MHz
    public static let rate = 6.75             // chroma MHz
    public static let vGain: Float = 1.4456   // equalises the chip's Cb and Cr gains
    public static let dbRest = Float(4.25 - carrier), drRest = Float(4.40625 - carrier)
    public static let tapsBefore = 6, taps = 49

    public let bellRe, bellIm, luma, colour: [Float]
    /// What the bell filter gives at the start of a line for the carrier at rest before it, with a size of 1 and phase 0 on the first sample.
    let dbOnset, drOnset: [(re: Float, im: Float)]
    /// Video de-emphasis.
    public let b0, b1, a1: Float

    private init() {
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
        var taps = [(Double, Double)]()
        for t in 0..<Self.taps {
            var r = 0.0, i = 0.0
            for k in 0..<n {
                let a = 2 * .pi * Double(k) * Double(t - Self.tapsBefore) / Double(n)
                r += spectrum[k].0 * cos(a) - spectrum[k].1 * sin(a)
                i += spectrum[k].0 * sin(a) + spectrum[k].1 * cos(a)
            }
            taps.append((r / Double(n), i / Double(n)))
            re.append(Float(r / Double(n))); im.append(Float(i / Double(n)))
        }
        bellRe = re; bellIm = im
        func onset(_ rest: Float) -> [(re: Float, im: Float)] {
            (0..<Self.taps - Self.tapsBefore - 1).map { x in
                var r = 0.0, i = 0.0
                for t in x + Self.tapsBefore + 1..<Self.taps {
                    let a = 2 * .pi * Double(rest) / Self.rate * Double(x + Self.tapsBefore - t)
                    r += taps[t].0 * cos(a) - taps[t].1 * sin(a)
                    i += taps[t].0 * sin(a) + taps[t].1 * cos(a)
                }
                return (Float(r), Float(i))
            }
        }
        dbOnset = onset(Self.dbRest); drOnset = onset(Self.drRest)
        luma = Self.lowpass(31, 3.4, 13.5).map(Float.init)
        colour = Self.lowpass(9, 1.3, Self.rate).map(Float.init)
        // Video de-emphasis (1 + jf/255k) / (1 + jf/85k).
        let t1 = 2 * Self.rate / (2 * .pi * 0.255), t2 = 2 * Self.rate / (2 * .pi * 0.085)
        b0 = Float((1 + t1) / (1 + t2)); b1 = Float((1 - t1) / (1 + t2)); a1 = Float((1 - t2) / (1 + t2))
    }

    static func lowpass(_ n: Int, _ cutoff: Double, _ rate: Double) -> [Double] {
        let h = (0..<n).map { i -> Double in
            let x = Double(i) - Double(n - 1) / 2, w = 0.54 - 0.46 * cos(2 * .pi * Double(i) / Double(n - 1))
            return w * (x == 0 ? 2 * cutoff / rate : sin(2 * .pi * cutoff / rate * x) / (.pi * x))
        }
        let sum = h.reduce(0, +)
        return h.map { $0 / sum }
    }
}
