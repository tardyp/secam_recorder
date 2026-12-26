import AVFoundation
import SecamCore

/// The data of a `RawRecording`, to be played again.
struct RawClip {
    struct Buffer {
        let isVideo: Bool
        let time: CMTime
        let start, size: Int        // in its file
    }

    let video, audio: Data          // mapped, not loaded
    let buffers: [Buffer]           // in the order of their times

    /// Nil without a single picture. Stops at the first incomplete buffer: the disk may have been full.
    init?(folder: URL) {
        func map(_ name: String) -> Data { (try? Data(contentsOf: folder.appendingPathComponent(name), options: .alwaysMapped)) ?? Data() }
        guard let index = try? String(contentsOf: folder.appendingPathComponent("index.csv"), encoding: .utf8) else { return nil }
        video = map("video.yuv")
        audio = map("audio.pcm")
        var buffers: [Buffer] = [], videoEnd = 0, audioEnd = 0
        for line in index.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: ",")
            guard fields.count == 4, let value = Int64(fields[1]), let timescale = Int32(fields[2]), let size = Int(fields[3]), size > 0 else { break }
            let isVideo = fields[0] == "video", start = isVideo ? videoEnd : audioEnd
            guard start + size <= (isVideo ? video : audio).count, !isVideo || size == 2 * Decoder.width * Decoder.rows else { break }
            if isVideo { videoEnd += size } else { audioEnd += size }
            buffers.append(Buffer(isVideo: isVideo, time: CMTime(value: value, timescale: timescale), start: start, size: size))
        }
        guard videoEnd > 0 else { return nil }
        self.buffers = buffers.sorted { $0.time < $1.time }
    }

    /// Those of test_data/raw, in the folder of the application or in one that contains it: the application is built in the repository.
    static func testData() -> [RawClip] {
        var place = Bundle.main.bundleURL
        while place.path != "/" {
            place.deleteLastPathComponent()
            let raw = place.appendingPathComponent("test_data/raw", isDirectory: true)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: raw.path) else { continue }
            return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { RawClip(folder: raw.appendingPathComponent($0, isDirectory: true)) }
        }
        return []
    }
}

/// Sends clips one after the other, again and again, at their real speed and as the adapter would.
final class RawPlayer {
    enum Event { case clip(Int), video(CVPixelBuffer, CMTime), sound(CMSampleBuffer) }

    private let clips: [RawClip]

    /// `clips` must not be empty.
    init(_ clips: [RawClip]) { self.clips = clips }

    /// Calls `send` on a private queue until it returns false.
    func start(_ send: @escaping (RawPlayer, Event) -> Bool) {
        DispatchQueue(label: "raw player", qos: .userInitiated).async {
            let clock = CMClockGetHostTimeClock()
            var next = CMClockGetTime(clock)
            while true {
                for (number, clip) in self.clips.enumerated() {
                    guard send(self, .clip(number)) else { return }
                    let shift = next - clip.buffers[0].time
                    for buffer in clip.buffers {
                        guard let event = Self.event(buffer, of: clip, at: buffer.time + shift) else { continue }
                        let wait = (buffer.time + shift - CMClockGetTime(clock)).seconds
                        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                        guard send(self, event) else { return }
                    }
                    next = clip.buffers.last!.time + shift + CMTime(value: 1, timescale: 25)
                }
            }
        }
    }

    private static func event(_ buffer: RawClip.Buffer, of clip: RawClip, at time: CMTime) -> Event? {
        (buffer.isVideo ? clip.video : clip.audio).withUnsafeBytes { file in
            let bytes = file.baseAddress! + buffer.start
            return buffer.isVideo ? picture(bytes).map { .video($0, time) } : sound(bytes, buffer.size, time).map { .sound($0) }
        }
    }

    private static func picture(_ bytes: UnsafeRawPointer) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, Decoder.width, Decoder.rows, kCVPixelFormatType_422YpCbCr8_yuvs, nil, &made)
        guard let pixels = made else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        let to = CVPixelBufferGetBaseAddress(pixels)!, stride = CVPixelBufferGetBytesPerRow(pixels), size = 2 * Decoder.width
        for row in 0..<Decoder.rows { memcpy(to + row * stride, bytes + row * size, size) }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    /// Without a format: `Loudness` and `RawSound` know it.
    private static func sound(_ bytes: UnsafeRawPointer, _ size: Int, _ time: CMTime) -> CMSampleBuffer? {
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block!, offsetIntoDestination: 0, dataLength: size) == noErr,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: nil, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr
        else { return nil }
        return sample
    }
}
