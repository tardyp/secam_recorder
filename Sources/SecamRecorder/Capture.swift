import AVFoundation
import SecamCore

/// Runs the USB adapter, or plays raw data instead, decodes every frame, and feeds the preview and the current recording.
final class Capture: NSObject {
    enum State: Equatable { case noAdapter, noPicture, live, failed(String) }

    /// Called on the main queue.
    var onState: (State) -> Void = { _ in }
    var onRecordingFailed: (Recording, Error?) -> Void = { _, _ in }
    /// Which of the raw clips starts.
    var onClip: (Int) -> Void = { _ in }
    /// Called on the capture queue.
    var onFrame: (CVPixelBuffer, CMTime) -> Void = { _, _ in }

    private let queue = DispatchQueue(label: "capture", qos: .userInitiated)
    private let decoder = Decoder()
    private var session: AVCaptureSession?
    private var camera: AVCaptureDevice?
    private var player: RawPlayer?      // instead of the adapter
    private var hasAudio = false
    private let speaker = Speaker()
    private var loudness = Loudness()
    private var recentSound: [CMSampleBuffer] = []   // about a second, for the start of a recording
    private var recentRawSound: [RawSound] = []      // the same, before processing, when raw data is kept
    private var keepsRaw = false
    private var pool: CVPixelBufferPool?
    private var recording: Recording?
    private var state: State?
    private var lastPicture = Date()

    /// Applied to both the live and the recorded picture; safe to change while recording.
    var filters: PictureFilters = [] { didSet { let new = filters; queue.async { self.decoder.filters = new } } }
    /// Multiplies the colours of both, 1 leaving them as they are; safe to change while recording.
    var saturation: Float = 1 { didSet { let new = saturation; queue.async { self.decoder.saturation = new } } }
    /// Applies to both the live and the recorded sound; safe to change while recording.
    var isBoostOn = false { didSet { let on = isBoostOn; queue.async { self.loudness.isOn = on } } }
    var isSoundOn = true { didSet { let on = isSoundOn; queue.async { self.speaker.isOn = on } } }
    /// Whether the next recording also saves the adapter's untouched data. Not to be changed while recording.
    var isRawOn = false {
        didSet {
            let on = isRawOn
            queue.async { self.keepsRaw = on; self.recentRawSound = [] }
        }
    }

    override init() {
        super.init()
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_422YpCbCr8_yuvs,
            kCVPixelBufferWidthKey: Decoder.width, kCVPixelBufferHeightKey: Decoder.rows,
            kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pool)
        let center = NotificationCenter.default
        center.addObserver(forName: .AVCaptureDeviceWasConnected, object: nil, queue: .main) { [weak self] _ in self?.start() }
        center.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: nil, queue: .main) { [weak self] note in
            self?.disconnected(note.object as? AVCaptureDevice)
        }
    }

    func start() { queue.async { if self.session == nil, self.player == nil { self.open() } } }

    /// Plays clips in a loop instead of the adapter, or goes back to it if there is none. Not to be called while recording.
    func play(_ clips: [RawClip]) {
        queue.async {
            self.close()
            guard !clips.isEmpty else { self.player = nil; return self.open() }
            self.hasAudio = clips.contains { !$0.audio.isEmpty }
            let player = RawPlayer(clips)
            self.player = player
            player.start { [weak self] player, event in
                guard let self = self else { return false }
                return self.queue.sync {
                    guard self.player === player else { return false }
                    switch event {
                    case .clip(let number): DispatchQueue.main.async { self.onClip(number) }
                    case .video(let pixels, let time): self.receive(pixels, at: time)
                    case .sound(let buffer): self.receive(sound: buffer)
                    }
                    return true
                }
            }
        }
    }

    // MARK: Recording

    /// Starts with the next picture: immediately when a tape is playing, otherwise as soon as one appears.
    func startRecording(to url: URL, _ completion: @escaping (Result<Recording, Error>) -> Void) {
        queue.async {
            let result = Result { try Recording(url: url, hasAudio: self.hasAudio, keepsRaw: self.keepsRaw) }
            if case .success(let recording) = result {
                self.recentSound.forEach(recording.append(audio:))
                if let raw = recording.raw { self.recentRawSound.forEach(raw.append(audio:)) }
                self.recording = recording
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Completes on the main queue; `Recording.start` is nil if there was never a picture.
    func stopRecording(_ completion: @escaping (Recording, Error?) -> Void) {
        queue.async {
            guard let recording = self.recording else { return }
            self.recording = nil
            recording.finish { error in DispatchQueue.main.async { completion(recording, error) } }
        }
    }

    /// Seconds recorded so far, nil while still waiting for a picture.
    func recordedSeconds() -> Double? { queue.sync { recording?.start == nil ? nil : recording?.seconds } }

    private func abortRecording(_ error: Error?) {
        guard let recording = recording else { return }
        self.recording = nil
        recording.finish { finishError in DispatchQueue.main.async { self.onRecordingFailed(recording, error ?? finishError) } }
    }

    // MARK: Device

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        DispatchQueue.main.async { self.onState(new) }
    }

    private func open() {
        // MacroSilicon MS2107 family, USB 534d:0021.
        guard let camera = AVCaptureDevice.devices(for: .video).first(where: { $0.modelID.contains("VendorID_21325 ProductID_33") }) else { return set(.noAdapter) }
        guard let format = camera.formats.first(where: {
            let size = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return size.width == Decoder.width && size.height == Decoder.rows
                && CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_422YpCbCr8_yuvs
        }) else { return set(.failed("Cet adaptateur ne fournit pas d'image 720×576 non compressée.")) }
        do {
            let session = AVCaptureSession()
            session.addInput(try AVCaptureDeviceInput(device: camera))
            let video = AVCaptureVideoDataOutput()
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_422YpCbCr8_yuvs]
            video.alwaysDiscardsLateVideoFrames = false
            video.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(video)

            let microphone = AVCaptureDevice.devices(for: .audio).first { $0.localizedName.hasPrefix("USB Digital Audio") || $0.modelID.contains("21325") }
            hasAudio = microphone != nil
            if let microphone = microphone {
                session.addInput(try AVCaptureDeviceInput(device: microphone))
                let audio = AVCaptureAudioDataOutput()
                audio.audioSettings = Loudness.settings(for: microphone)
                audio.setSampleBufferDelegate(self, queue: queue)
                session.addOutput(audio)
            }
            // Holding the lock across startRunning stops the session from choosing its own format.
            try camera.lockForConfiguration()
            camera.activeFormat = format
            if let fastest = format.videoSupportedFrameRateRanges.map({ $0.minFrameDuration }).min() { camera.activeVideoMinFrameDuration = fastest }
            session.startRunning()
            camera.unlockForConfiguration()
            self.camera = camera
            self.session = session
            lastPicture = Date()
            set(.noPicture)
        } catch { set(.failed(error.localizedDescription)) }
    }

    private func close() {
        session?.stopRunning()
        session = nil; camera = nil
        speaker.stop()
        recentSound = []; recentRawSound = []
    }

    private func disconnected(_ device: AVCaptureDevice?) {
        queue.async {
            guard let device = device, device.uniqueID == self.camera?.uniqueID else { return }
            self.abortRecording(nil)
            self.close()
            self.set(.noAdapter)
        }
    }
}

extension Capture: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didDrop buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureVideoDataOutput { recording?.countDrop() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output is AVCaptureVideoDataOutput else { return receive(sound: buffer) }
        if let source = CMSampleBufferGetImageBuffer(buffer) { receive(source, at: CMSampleBufferGetPresentationTimeStamp(buffer)) }
    }

    private func receive(sound buffer: CMSampleBuffer) {
        if keepsRaw, let sound = RawSound(buffer) {
            recording?.raw?.append(audio: sound)
            recentRawSound.append(sound)
            if recentRawSound.count > 200 { recentRawSound.removeFirst() }
        }
        guard let (sound, samples) = loudness.process(buffer) else { return }
        speaker.play(samples)
        recording?.append(audio: sound)
        recentSound.append(sound)
        if recentSound.count > 200 { recentSound.removeFirst() }
    }

    private func receive(_ source: CVPixelBuffer, at time: CMTime) {
        guard let pool = pool else { return }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let picture = made else { recording?.countDrop(); return }

        let isBlank = decode(source, into: picture)
        if isBlank {
            if Date().timeIntervalSince(lastPicture) > 1 { set(.noPicture) }
        } else {
            lastPicture = Date()
            set(.live)
        }
        if let recording = recording, !isBlank || recording.start != nil {
            recording.raw?.append(video: source, at: time)
            do { try recording.append(video: picture, at: time) } catch { abortRecording(error) }
        }
        onFrame(picture, time)

        // The chip occasionally fails to lock on to the signal until its stream is restarted.
        if isBlank, player == nil, recording?.start == nil, Date().timeIntervalSince(lastPicture) > 15 {
            queue.async { if self.recording?.start == nil { self.close(); self.open() } }
            lastPicture = Date()
        }
    }

    /// Returns whether the adapter is sending a plain screen, which is copied as is.
    private func decode(_ source: CVPixelBuffer, into picture: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(picture, [])
        defer {
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
            CVPixelBufferUnlockBaseAddress(picture, [])
        }
        let from = CVPixelBufferGetBaseAddress(source)!.assumingMemoryBound(to: UInt8.self), fromStride = CVPixelBufferGetBytesPerRow(source)
        let to = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt8.self), toStride = CVPixelBufferGetBytesPerRow(picture)
        let isBlank = Decoder.isBlank(from, fromStride)
        if isBlank {
            for row in 0..<Decoder.rows { memcpy(to + row * toStride, from + row * fromStride, 2 * Decoder.width) }
        } else {
            decoder.decode(from, fromStride, to, toStride)
        }
        for (key, value) in [(kCVImageBufferPixelAspectRatioKey, [kCVImageBufferPixelAspectRatioHorizontalSpacingKey: 16,
                                                                 kCVImageBufferPixelAspectRatioVerticalSpacingKey: 15] as CFTypeRef),
                             (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4),
                             (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_EBU_3213),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2)] {
            CVBufferSetAttachment(picture, key, value, .shouldPropagate)
        }
        return isBlank
    }
}
