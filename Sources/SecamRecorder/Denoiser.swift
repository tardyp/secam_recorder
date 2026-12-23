import Accelerate

/// Reduces steady tape hiss on one channel, like a set of automatic tone controls.
///
/// Speech and music come and go in each frequency band while hiss never stops, so the lowest level a
/// band reached over the last few seconds is its noise. Bands close to that level are turned down.
/// Bands are as wide as those of the ear: acting on finer ones hollows out voices ("metal tunnel").
final class Denoiser {
    static let size = 1024                                 // samples; also the delay
    private static let hop = size / 4, bins = size / 2
    /// Band limits in bins of 47 Hz: about a third of an octave, at least 4 bins.
    private static let edges: [Int] = {
        var edges = [0, 4]
        while edges.last! < bins { edges.append(min(bins, max(edges.last! + 4, Int(Float(edges.last!) * 1.26)))) }
        return edges
    }()
    private static let bands = edges.count - 1
    private static func centre(_ b: Int) -> Float { Float(edges[b] + edges[b + 1] - 1) / 2 }
    /// Lowest gain per band: -8 dB where voices are, down to -20 dB above 10 kHz where a VHS has only hiss.
    private static let floors: [Float] = (0..<bands).map {
        let kilohertz = centre($0) * 48 / Float(size)
        return pow(10, (-8 - 12 * min(max((kilohertz - 5) / 5, 0), 1)) / 20)
    }
    /// For each bin, the band below it and how far it is towards the next one.
    private static let blend: [(Int, Float)] = (0..<bins).map { k in
        let b = (0..<bands).last { centre($0) <= Float(k) } ?? 0
        guard b + 1 < bands else { return (b, 0) }
        return (b, min(max((Float(k) - centre(b)) / (centre(b + 1) - centre(b)), 0), 1))
    }
    private static let sections = 8, sectionLength = 94    // minimum searched over 8 x 0.5 s
    private static let bias: Float = 2                     // from the minimum to safely above the average of noise
    /// Nothing louder than plausible hiss counts as noise, which protects sustained music.
    private static let loudestNoise: Float = 0.008

    private let fft = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private let window: [Float] = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(size)) }
    private var input = [Float](repeating: 0, count: size), output = [Float](repeating: 0, count: size)
    private var position = 0, count = 0
    private var frame = [Float](repeating: 0, count: size)
    private var real = [Float](repeating: 0, count: bins), imaginary = [Float](repeating: 0, count: bins)
    private var smooth = [Float](repeating: 0, count: bands), level = [Float](repeating: 1, count: bands)
    private var minima = [[Float]](repeating: [Float](repeating: .greatestFiniteMagnitude, count: bands), count: sections)
    private var section = 0, frames = 0, warmUp = 20       // frames before the levels mean anything

    deinit { vDSP_destroy_fftsetup(fft) }

    /// Takes one sample, returns the cleaned sample from `size` samples earlier.
    func process(_ sample: Float) -> Float {
        let result = output[position]
        output[position] = 0
        input[position] = sample
        position = (position + 1) & (Self.size - 1)
        count += 1
        if count == Self.hop { count = 0; transform() }
        return result
    }

    private func transform() {
        let n = Self.size
        for i in 0..<n { frame[i] = input[(position + i) & (n - 1)] * window[i] }
        real.withUnsafeMutableBufferPointer { re in imaginary.withUnsafeMutableBufferPointer { im in
            var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
            frame.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(Self.bins)) }
            vDSP_fft_zrip(fft, &split, 1, 10, FFTDirection(FFT_FORWARD))
            applyGains(re, im)
            vDSP_fft_zrip(fft, &split, 1, 10, FFTDirection(FFT_INVERSE))
            frame.withUnsafeMutableBytes { vDSP_ztoc(&split, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(Self.bins)) }
        } }
        // 2n from the FFT pair, 1.5 from overlapping four squared Hann windows.
        let scale = 1 / (3 * Float(n))
        for i in 0..<n { output[(position + i) & (n - 1)] += frame[i] * window[i] * scale }
    }

    private func applyGains(_ re: UnsafeMutableBufferPointer<Float>, _ im: UnsafeMutableBufferPointer<Float>) {
        if warmUp > 0 { warmUp -= 1 } else { frames += 1 }
        if frames == Self.sectionLength {
            frames = 0
            section = (section + 1) % Self.sections
            for b in 0..<Self.bands { minima[section][b] = .greatestFiniteMagnitude }
        }
        for b in 0..<Self.bands {
            var power: Float = 0
            for k in Self.edges[b]..<Self.edges[b + 1] { power += re[k] * re[k] + im[k] * im[k] }
            power /= Float(Self.edges[b + 1] - Self.edges[b])
            smooth[b] += 0.15 * (power - smooth[b])
            if warmUp == 0 { minima[section][b] = min(minima[section][b], smooth[b]) }
            var lowest = Float.greatestFiniteMagnitude
            for s in 0..<Self.sections { lowest = min(lowest, minima[s][b]) }
            let noise = warmUp > 0 ? Self.loudestNoise : min(lowest * Self.bias, Self.loudestNoise) + 1e-12
            let wanted = max(Self.floors[b], 1 - noise / max(power, noise))
            // Opens at once for the start of a word, closes slowly behind it.
            level[b] += (wanted > level[b] ? 0.7 : 0.08) * (wanted - level[b])
        }
        for k in 0..<Self.bins {
            let (b, share) = Self.blend[k]
            let gain = level[b] + (level[min(b + 1, Self.bands - 1)] - level[b]) * share
            re[k] *= gain
            im[k] *= gain
        }
    }
}
