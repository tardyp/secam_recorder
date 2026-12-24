import AVFoundation
import SecamCore

/// One buffer of sound exactly as the adapter sent it, before `Loudness`.
struct RawSound {
    let data: Data
    let time: CMTime

    init?(_ buffer: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
        var data = Data(count: CMBlockBufferGetDataLength(block))
        let length = data.count
        guard length > 0, data.withUnsafeMutableBytes({
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
        }) == noErr else { return nil }
        self.data = data
        time = CMSampleBufferGetPresentationTimeStamp(buffer)
    }
}

/// The adapter's untouched data for one recording, to replay it in tests of the decoders.
///
/// The folder contains:
/// - `video.yuv`: 720x576 frames, Y0 Cb Y1 Cr, without padding;
/// - `audio.pcm`: 48 kHz stereo, interleaved 16-bit little-endian;
/// - `index.csv`: for each buffer in both files, its kind, capture time (value / timescale) and size.
///
/// Appending happens on the capture queue, writing on another one so that a slow disk never delays the capture.
final class RawRecording {
    enum Failure: LocalizedError {
        case diskAlmostFull, tooSlow(Int)
        var errorDescription: String? {
            switch self {
            case .diskAlmostFull: return "Il ne reste presque plus de place sur le disque."
            case .tooSlow(let count): return "Le disque est trop lent : \(count) images brutes perdues."
            }
        }
    }

    /// Left free for the movie, which matters more.
    private static let reserve: Int64 = 5_000_000_000

    let folder: URL
    /// Why the data is incomplete. Valid once closed.
    private(set) var error: Error?
    private let queue = DispatchQueue(label: "raw recording", qos: .utility)
    private let slots = DispatchSemaphore(value: 50)   // frames waiting for the disk, 40 MB
    private var video, audio, index: UnsafeMutablePointer<FILE>?
    private var pendingSound: [RawSound] = []
    private var hasStarted = false
    private var frames = 0, dropped = 0

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            video = try Self.create("video.yuv", in: folder)
            audio = try Self.create("audio.pcm", in: folder)
            index = try Self.create("index.csv", in: folder)
        } catch {
            discard()
            throw error
        }
        fputs("kind,value,timescale,bytes\n", index)
    }

    private static func create(_ name: String, in folder: URL) throws -> UnsafeMutablePointer<FILE> {
        guard let file = fopen(folder.appendingPathComponent(name).path, "wb") else { throw posixError() }
        return file
    }

    private static func posixError() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    func append(video pixels: CVPixelBuffer, at time: CMTime) {
        if !hasStarted {
            hasStarted = true
            pendingSound.filter { $0.time >= time }.forEach(enqueue)
            pendingSound = []
        }
        guard slots.wait(timeout: .now()) == .success else { dropped += 1; return }
        // Copied, because the capture stalls if its own buffers are kept.
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        let from = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self), stride = CVPixelBufferGetBytesPerRow(pixels)
        var data = Data(capacity: 2 * Decoder.width * Decoder.rows)
        for row in 0..<Decoder.rows { data.append(from + row * stride, count: 2 * Decoder.width) }
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        queue.async {
            if self.frames % 25 == 0 { self.checkSpace() }
            self.frames += 1
            self.write(data, to: self.video, "video", time)
            self.slots.signal()
        }
    }

    func append(audio sound: RawSound) {
        if hasStarted { return enqueue(sound) }
        // As in `Recording`: sound arrives before the matching picture.
        if pendingSound.count >= 200 { pendingSound.removeFirst() }
        pendingSound.append(sound)
    }

    private func enqueue(_ sound: RawSound) {
        queue.async { self.write(sound.data, to: self.audio, "audio", sound.time) }
    }

    private func checkSpace() {
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize] as? NSNumber
        if error == nil, let free = free, free.int64Value < Self.reserve { error = Failure.diskAlmostFull }
    }

    /// Stops for good at the first error, which leaves a usable beginning.
    private func write(_ data: Data, to file: UnsafeMutablePointer<FILE>?, _ kind: String, _ time: CMTime) {
        guard error == nil else { return }
        guard data.withUnsafeBytes({ fwrite($0.baseAddress!, 1, $0.count, file!) }) == data.count,
              fputs("\(kind),\(time.value),\(time.timescale),\(data.count)\n", index) >= 0
        else { error = Self.posixError(); return }
    }

    /// Completes on a private queue once everything is on disk.
    func close(_ completion: @escaping () -> Void) {
        let dropped = self.dropped
        queue.async {
            self.closeFiles()
            if self.error == nil, dropped > 0 { self.error = Failure.tooSlow(dropped) }
            completion()
        }
    }

    /// For a recording that never saw a picture: nothing has been queued yet.
    func discard() {
        closeFiles()
        try? FileManager.default.removeItem(at: folder)
    }

    private func closeFiles() {
        for file in [video, audio, index].compactMap({ $0 }) where fclose(file) != 0 && error == nil { error = Self.posixError() }
        video = nil; audio = nil; index = nil
    }
}
