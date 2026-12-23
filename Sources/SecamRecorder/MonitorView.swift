import AppKit
import AVFoundation

/// Shows decoded frames. Frames are skipped, never queued, when the display lags.
final class MonitorView: NSView {
    private let display = AVSampleBufferDisplayLayer()
    private var format: CMVideoFormatDescription?

    override init(frame: NSRect) {
        super.init(frame: frame)
        display.videoGravity = .resizeAspect
        display.backgroundColor = NSColor.black.cgColor
        layer = display
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Called on the capture queue.
    func show(_ pixels: CVPixelBuffer, at time: CMTime) {
        if display.status == .failed { display.flush() }
        guard display.isReadyForMoreMediaData else { return }
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: pixels) {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        }
        guard let format = format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var made: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &made)
        guard let sample = made else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)! as NSArray
        (attachments[0] as! NSMutableDictionary)[kCMSampleAttachmentKey_DisplayImmediately] = true
        display.enqueue(sample)
    }
}
