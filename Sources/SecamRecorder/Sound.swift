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
    var isOn = false

    private static let boost: Float = 6.31                       // +16 dB, with a limiter at -1 dBFS
    private static let fade: Float = 1 - exp(-1 / (0.02 * 48000))
    private static let release: Float = 1 - exp(-1 / (0.2 * 48000))
    private static let average: Float = 1 - exp(-1 / (1 * 48000))
    private let denoisers = (Denoiser(), Denoiser())
    private var delayed = [(Float, Float)](repeating: (0, 0), count: Denoiser.size)   // original sound, in step with the cleaned one
    private var position = 0
    private var cleaned: Float = 0                               // share of the cleaned sound
    private var gain: Float = 1, ceiling: Float = 1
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

/// Plays the processed sound live if the Mac can. Its output may fail, or take seconds to start: neither holds up the caller.
final class Speaker {
    private static let bytesPerSecond = 48000 * 8
    private let queue = DispatchQueue(label: "speaker", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting = 0                 // bytes not played yet
    private var progress = DispatchTime.now()   // when some were last played, or began to wait
    private var spare: [AudioQueueBufferRef] = []

    // Used only from the queue. AVAudioEngine would be shorter, but raises exceptions, which Swift cannot catch, when the output does not run.
    private var output: AudioQueueRef?
    private var isStarted = false
    private var nextTry = DispatchTime.now()
    private var volume: Float = 1

    var isOn = true {
        didSet {
            let volume: Float = isOn ? 1 : 0
            queue.async {
                self.volume = volume
                if let output = self.output { AudioQueueSetParameter(output, kAudioQueueParam_Volume, volume) }
            }
        }
    }

    func play(_ samples: UnsafeMutableBufferPointer<Float>) {
        let sound = Data(buffer: samples), now = DispatchTime.now()
        lock.lock()
        if waiting == 0 { progress = now }
        // The adapter and the Mac have separate clocks: skip a little rather than fall behind.
        let late = waiting > Self.bytesPerSecond / 8, isStuck = late && now >= progress + 3
        if !late { waiting += sound.count }
        if isStuck { progress = now }
        lock.unlock()
        if isStuck { queue.async { if DispatchTime.now() >= self.nextTry { self.halt() } } }     // the next sound starts it again
        if late { return }
        queue.async { if !self.enqueue(sound) { self.finished(sound.count) } }
    }

    func stop() { queue.async { self.halt() } }

    private func finished(_ bytes: Int, _ buffer: AudioQueueBufferRef? = nil) {
        lock.lock(); defer { lock.unlock() }
        waiting -= bytes
        progress = .now()
        if let buffer = buffer { spare.append(buffer) }
    }

    private func halt() {
        if let output = output { AudioQueueStop(output, true) }
        isStarted = false
        nextTry = .now()
    }

    private func enqueue(_ sound: Data) -> Bool {
        guard isStarted || start(), let output = output, let buffer = buffer(output, sound.count) else { return false }
        sound.copyBytes(to: buffer.pointee.mAudioData.assumingMemoryBound(to: UInt8.self), count: sound.count)
        buffer.pointee.mAudioDataByteSize = UInt32(sound.count)
        guard AudioQueueEnqueueBuffer(output, buffer, 0, nil) == noErr else { finished(0, buffer); return false }
        return true
    }

    /// They are used again, because they cannot be freed while the output runs.
    private func buffer(_ output: AudioQueueRef, _ bytes: Int) -> AudioQueueBufferRef? {
        lock.lock(); defer { lock.unlock() }
        if let i = spare.firstIndex(where: { $0.pointee.mAudioDataBytesCapacity >= bytes }) { return spare.remove(at: i) }
        var made: AudioQueueBufferRef?
        return AudioQueueAllocateBuffer(output, UInt32(bytes), &made) == noErr ? made : nil
    }

    /// Tries once a second at most.
    private func start() -> Bool {
        guard DispatchTime.now() >= nextTry else { return false }
        if output == nil {
            var format = AudioStreamBasicDescription(
                mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
                mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            AudioQueueNewOutputWithDispatchQueue(&output, &format, 0, .global(qos: .userInitiated)) { [weak self] _, buffer in
                self?.finished(Int(buffer.pointee.mAudioDataByteSize), buffer)
            }
            if let output = output { AudioQueueSetParameter(output, kAudioQueueParam_Volume, volume) }
        }
        isStarted = output.map { AudioQueueStart($0, nil) == noErr } ?? false
        nextTry = .now() + 1
        return isStarted
    }
}
