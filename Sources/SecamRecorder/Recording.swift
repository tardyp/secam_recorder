import AVFoundation
import SecamCore

/// One movie file being written. Used only from the capture queue.
final class Recording {
    let url: URL
    let raw: RawRecording?
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private(set) var start: CMTime?
    private(set) var seconds = 0.0
    private(set) var frames = 0
    private(set) var dropped = 0
    /// Held while the encoder is busy, notably during the fraction of a second it takes to start.
    private var pendingVideo: [(CVPixelBuffer, CMTime)] = []
    private var pendingAudio: [CMSampleBuffer] = []

    /// With `keepsRaw`, the adapter's data is also saved next to the movie.
    init(url: URL, hasAudio: Bool, keepsRaw: Bool) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)   // readable even after a crash
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Decoder.width,
            AVVideoHeightKey: Decoder.rows,
            AVVideoPixelAspectRatioKey: [AVVideoPixelAspectRatioHorizontalSpacingKey: 16,
                                         AVVideoPixelAspectRatioVerticalSpacingKey: 15],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_EBU_3213,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_601_4],
            // Generous for 576p25: tape noise is expensive to encode and turns blocky when starved.
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                              AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
                                              AVVideoExpectedSourceFrameRateKey: 25,
                                              AVVideoMaxKeyFrameIntervalKey: 50]])
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
        video.expectsMediaDataInRealTime = true
        audio.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        if hasAudio { writer.add(audio) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        do { raw = keepsRaw ? try RawRecording(folder: Library.rawFolder(for: url)) : nil } catch {
            writer.cancelWriting()
            throw error
        }
    }

    func append(video pixels: CVPixelBuffer, at time: CMTime) throws {
        if start == nil {
            writer.startSession(atSourceTime: time)
            start = time
            pendingAudio.removeAll { CMSampleBufferGetPresentationTimeStamp($0) < time }
        }
        seconds = (time - start!).seconds
        if pendingVideo.count < 50 { pendingVideo.append((pixels, time)) } else { dropped += 1 }
        try flush()
    }

    private func flush() throws {
        while let (pixels, time) = pendingVideo.first, video.isReadyForMoreMediaData {
            guard adaptor.append(pixels, withPresentationTime: time) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            pendingVideo.removeFirst()
            frames += 1
        }
        while let buffer = pendingAudio.first, audio.isReadyForMoreMediaData {
            guard audio.append(buffer) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            pendingAudio.removeFirst()
        }
    }

    func append(audio buffer: CMSampleBuffer) {
        // Sound arrives before the matching picture: keep the latest until the first one is known.
        if start == nil, pendingAudio.count >= 200 { pendingAudio.removeFirst() }
        if pendingAudio.count < 500 { pendingAudio.append(buffer) }   // written with the next picture
    }

    func countDrop() { if start != nil { dropped += 1 } }

    /// Completes with nil on success. A recording that never saw a picture leaves no file.
    func finish(_ completion: @escaping (Error?) -> Void) {
        guard start != nil else { writer.cancelWriting(); raw?.discard(); completion(nil); return }
        guard let raw = raw else { return finishMovie(completion) }
        finishMovie { error in raw.close { completion(error) } }
    }

    private func finishMovie(_ completion: @escaping (Error?) -> Void) {
        guard writer.status == .writing else { completion(writer.error); return }
        let deadline = Date().addingTimeInterval(2)
        while (try? flush()) != nil, !(pendingVideo.isEmpty && pendingAudio.isEmpty), Date() < deadline { usleep(5000) }
        for input in writer.inputs { input.markAsFinished() }
        writer.finishWriting { [writer] in completion(writer.status == .completed ? nil : writer.error) }
    }
}
