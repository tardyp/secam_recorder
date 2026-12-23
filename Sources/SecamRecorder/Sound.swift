import AVFoundation

/// Repairs the adapter's sound and brings it to a normal level.
///
/// The chip announces 96 kHz mono but sends 48 kHz stereo. Left to macOS, the two channels would be
/// averaged as if they were successive samples. It is also very quiet and has no volume control, so
/// it is amplified, which would make tape hiss obvious without noise reduction.
struct Loudness {
    /// Raw samples for a mislabelled device, plain 48 kHz stereo otherwise: either way the
    /// buffers contain interleaved left and right samples.
    static func settings(for device: AVCaptureDevice) -> [String: Any] {
        let format = CMAudioFormatDescriptionGetStreamBasicDescription(device.activeFormat.formatDescription)?.pointee
        let isMislabelled = format?.mSampleRate == 96000 && format?.mChannelsPerFrame == 1
        return [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: isMislabelled ? 96000 : 48000,
                AVNumberOfChannelsKey: isMislabelled ? 1 : 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
    }

    /// Noise reduction and amplification. When off, the sound is the original. Switching fades over a few hundredths of a
    /// second, so it does not click in a recording.
    var isOn = true

    private static let boost: Float = 6.31                       // +16 dB, with a limiter at -1 dBFS
    private static let fade: Float = 1 - exp(-1 / (0.02 * 48000))
    private static let release: Float = 1 - exp(-1 / (0.2 * 48000))
    private static let average: Float = 1 - exp(-1 / (1 * 48000))
    private let denoisers = (Denoiser(), Denoiser())
    private var delayed = [(Float, Float)](repeating: (0, 0), count: Denoiser.size)   // original sound, in step with the cleaned one
    private var position = 0
    private var cleaned: Float = 1                               // share of the cleaned sound
    private var gain = Loudness.boost, ceiling: Float = 0.89
    private var reduction: Float = 1
    private var power: (Float, Float) = (0, 0)                   // long-term, per channel
    private var spread: (Float, Float) = (0, 0)                  // share of the other channel in left, right

    private static let format: CMAudioFormatDescription = {
        var stream = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        return format!
    }()

    /// Returns the sound as 48 kHz stereo, for the recording and for the speaker.
    mutating func process(_ buffer: CMSampleBuffer) -> (CMSampleBuffer, UnsafeMutableBufferPointer<Float>)? {
        guard let source = CMSampleBufferGetDataBuffer(buffer) else { return nil }
        let frames = CMBlockBufferGetDataLength(source) / 4
        var input = [Int16](repeating: 0, count: 2 * frames)
        var made: CMBlockBuffer?, bytes: UnsafeMutablePointer<CChar>?, result: CMSampleBuffer?
        guard frames > 0, CMBlockBufferCopyDataBytes(source, atOffset: 0, dataLength: 4 * frames, destination: &input) == noErr,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 8 * frames, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: 8 * frames, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &made) == noErr,
              let block = made,
              CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &bytes) == noErr
        else { return nil }
        let output = UnsafeMutableRawPointer(bytes!).bindMemory(to: Float.self, capacity: 2 * frames)

        // A mono recorder feeds one plug only: more than 20 dB apart, the live channel goes to both sides.
        let copyToLeft: Float = power.1 > 100 * power.0 ? 1 : 0, copyToRight: Float = power.0 > 100 * power.1 ? 1 : 0
        let targetGain = isOn ? Self.boost : 1, targetCeiling: Float = isOn ? 0.89 : 1, targetCleaned: Float = isOn ? 1 : 0
        for i in 0..<frames {
            let l = Float(input[2 * i]) / 32768, r = Float(input[2 * i + 1]) / 32768
            power.0 += (l * l - power.0) * Self.average
            power.1 += (r * r - power.1) * Self.average
            spread.0 += (copyToLeft - spread.0) * Self.fade
            spread.1 += (copyToRight - spread.1) * Self.fade
            gain += (targetGain - gain) * Self.fade
            ceiling += (targetCeiling - ceiling) * Self.fade
            cleaned += (targetCleaned - cleaned) * Self.fade
            let (oldLeft, oldRight) = delayed[position]
            let newLeft = l + (r - l) * spread.0, newRight = r + (l - r) * spread.1
            delayed[position] = (newLeft, newRight)
            position = (position + 1) % Denoiser.size
            let left = (oldLeft + (denoisers.0.process(newLeft) - oldLeft) * cleaned) * gain
            let right = (oldRight + (denoisers.1.process(newRight) - oldRight) * cleaned) * gain
            reduction += (1 - reduction) * Self.release
            reduction = min(reduction, ceiling / max(abs(left), abs(right), ceiling))
            output[2 * i] = left * reduction
            output[2 * i + 1] = right * reduction
        }
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: Self.format, sampleCount: frames,
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(buffer) - CMTime(value: CMTimeValue(Denoiser.size), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &result) == noErr,
            let sample = result else { return nil }
        return (sample, UnsafeMutableBufferPointer(start: output, count: 2 * frames))
    }
}

/// Plays the processed sound live. Used only from the capture queue.
final class Speaker {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private let lock = NSLock()
    private var queued = 0   // frames waiting to be played

    var isOn = true { didSet { player.volume = isOn ? 1 : 0 } }

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func play(_ samples: UnsafeMutableBufferPointer<Float>) {
        if !engine.isRunning {   // first sound, or the output device changed
            guard (try? engine.start()) != nil else { return }
            player.play()
        }
        let frames = samples.count / 2
        lock.lock(); let late = queued > 48000 / 8; if !late { queued += frames }; lock.unlock()
        // The adapter and the Mac have separate clocks: skip a little rather than fall behind.
        if late { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            buffer.floatChannelData![0][i] = samples[2 * i]
            buffer.floatChannelData![1][i] = samples[2 * i + 1]
        }
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self = self else { return }
            self.lock.lock(); self.queued -= frames; self.lock.unlock()
        }
    }

    func stop() { player.stop(); engine.stop() }
}
