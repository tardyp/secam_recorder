import Foundation

/// Recovers SECAM colour from frames an MS2107-family chip decoded as PAL.
///
/// The chip demodulates the SECAM FM carrier against its 4.4336 MHz PAL oscillator, so U + jV is
/// the carrier at baseband. It also inverts V on alternate lines (the PAL switch, whose phase
/// slips now and then) and stretches one ~275-line field to 576 rows by linear interpolation.
/// Decoding undoes the stretch, works out each line's component and V sign, then demodulates.
public final class Decoder {
    public static let width = 720, half = 360, rows = 576

    /// Index in `Geometry.all` of the latest frame's interpolation phase: all that is remembered between frames.
    public private(set) var previousPhase: Int?
    /// Results of every stage for the latest frame, if `keepsStages`.
    public private(set) var last: FrameStages?
    public var keepsStages = false
    /// May change from one frame to the next.
    public var filters: PictureFilters = []
    /// Multiplies the colours, 1 leaving them as they are. May change from one frame to the next.
    public var saturation: Float = 1
    private let restorer = PictureRestorer()

    public init() {
        // Computed now rather than during the first frame.
        _ = Geometry.all
        _ = Coefficients.shared
    }

    public static func isBlank(_ src: UnsafePointer<UInt8>, _ stride: Int) -> Bool {
        var lo = UInt8.max, hi = UInt8.min
        for y in Swift.stride(from: 8, to: rows, by: 16) {
            for x in Swift.stride(from: 0, to: 1440, by: 34) { let v = src[y * stride + x]; lo = min(lo, v); hi = max(hi, v) }
        }
        return hi - lo < 6
    }

    /// Input and output are 720x576 4:2:2, Y0 Cb Y1 Cr.
    public func decode(_ src: UnsafePointer<UInt8>, _ srcStride: Int, _ dst: UnsafeMutablePointer<UInt8>, _ dstStride: Int) {
        let errors = Calibration.errors(src, srcStride), phase = Calibration.choose(errors, previous: previousPhase)
        previousPhase = phase
        let g = Geometry.all[phase]
        let lines = FieldLines.run(src, srcStride, g)
        let luma = LumaFilter.run(lines.luma)
        let bell = Bell.run(cb: lines.cb, cr: lines.cr)
        let freq = Discriminator.run(re: bell.re, im: bell.im)
        let costs = LineTracker.costs(freq), levels = LineTracker.levels(re: bell.re, im: bell.im)
        let (dbParity, sign) = LineTracker.track(costs, levels)
        let carrier = Carrier.run(cb: lines.cb, cr: lines.cr, re: bell.re, im: bell.im, dbParity: dbParity, sign: sign)
        let steady = Discriminator.run(re: carrier.re, im: carrier.im)
        let colour = ColourFinish.run(freq: filters.contains(.halos) ? DeckBell.run(steady, dbParity: dbParity) : steady, dbParity: dbParity)
        let clean = ClickRepair.run(colour, re: carrier.re, im: carrier.im)
        let picture = restorer.run(luma: luma, colour: clean, dbParity: dbParity, phase: phase, filters: filters)
        Compose.run(luma: picture.luma, clean: picture.colour, g: g, dbParity: dbParity, saturation: saturation, dst, dstStride)
        if keepsStages {
            last = FrameStages(errors: errors, phase: phase, fieldLuma: lines.luma, cb: lines.cb, cr: lines.cr, luma: luma,
                               re: bell.re, im: bell.im, freq: freq, costs: costs, levels: levels, dbParity: dbParity, sign: sign,
                               carrierRe: carrier.re, carrierIm: carrier.im, colour: colour, clean: clean)
        }
    }
}

/// Everything the stages computed for one frame, before `PictureRestorer`.
public struct FrameStages {
    public let errors: [Float]
    public let phase: Int
    public let fieldLuma, cb, cr, luma, re, im, freq, costs, levels: Plane
    public let dbParity: Int
    public let sign: [Int]
    public let carrierRe, carrierIm, colour, clean: Plane
}
