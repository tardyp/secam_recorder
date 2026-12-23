import Accelerate

/// Removes steady tape hiss from one channel, by spectral subtraction.
///
/// Speech and music come and go in each frequency band while hiss never stops, so the lowest level a
/// band reached over the last few seconds is its noise. Bands close to that level are turned down.
final class Denoiser {
    static let size = 1024                                 // samples; also the delay
    private static let hop = size / 4, bins = size / 2
    private static let floor: Float = 0.13                 // at most -18 dB, which leaves a natural background
    private static let sections = 8, sectionLength = 94    // minimum searched over 8 x 0.5 s
    private static let bias: Float = 5                     // from the minimum to safely above the average of noise
    /// Nothing louder than plausible hiss counts as noise, which protects sustained music.
    private static let loudestNoise: Float = 0.008

    private let fft = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private let window: [Float] = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(size)) }
    private var input = [Float](repeating: 0, count: size), output = [Float](repeating: 0, count: size)
    private var position = 0, count = 0
    private var frame = [Float](repeating: 0, count: size)
    private var real = [Float](repeating: 0, count: bins), imaginary = [Float](repeating: 0, count: bins)
    private var smooth = [Float](repeating: 0, count: bins), clean = [Float](repeating: 0, count: bins)
    private var minima = [[Float]](repeating: [Float](repeating: .greatestFiniteMagnitude, count: bins), count: sections)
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
            for k in 0..<Self.bins { minima[section][k] = .greatestFiniteMagnitude }
        }
        for k in 0..<Self.bins {
            let power = re[k] * re[k] + im[k] * im[k]
            smooth[k] += 0.15 * (power - smooth[k])
            if warmUp == 0 { minima[section][k] = min(minima[section][k], smooth[k]) }
            var lowest = Float.greatestFiniteMagnitude
            for s in 0..<Self.sections { lowest = min(lowest, minima[s][k]) }
            let noise = warmUp > 0 ? Self.loudestNoise : min(lowest * Self.bias, Self.loudestNoise) + 1e-12
            // Decision-directed Wiener filter: following the previous frame avoids "musical" chirps.
            let ratio = 0.96 * clean[k] / noise + 0.04 * max(power / noise - 1, 0)
            let gain = ratio / (1 + ratio)
            clean[k] = gain * gain * power
            let applied = max(gain, Self.floor)
            re[k] *= applied
            im[k] *= applied
        }
    }
}
