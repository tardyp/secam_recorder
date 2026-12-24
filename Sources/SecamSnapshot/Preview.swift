import CoreGraphics
import Foundation
import ImageIO
import SecamCore

/// An 8-bit picture for people to look at.
struct Picture {
    let width, height, channels: Int      // 1 = grey, 3 = RGB
    var pixels: [UInt8]

    /// Grey panels side by side; each gives the value (clamped to 0...255) at a row and column.
    init(height: Int, panels: [(width: Int, value: (Int, Int) -> Float)]) {
        width = panels.reduce(0) { $0 + $1.width }
        self.height = height
        channels = 1
        pixels = []
        pixels.reserveCapacity(width * height)
        for y in 0..<height {
            for panel in panels { for x in 0..<panel.width { pixels.append(Self.byte(panel.value(y, x))) } }
        }
    }

    /// 4:2:2 BT.601 to RGB.
    init(yuv frame: [UInt8]) {
        width = Decoder.width; height = Decoder.rows; channels = 3
        pixels = []
        pixels.reserveCapacity(3 * width * height)
        for i in 0..<width * height {
            let pair = i / 2 * 4
            let y = 1.164 * (Float(frame[2 * i]) - 16), cb = Float(frame[pair + 1]) - 128, cr = Float(frame[pair + 3]) - 128
            pixels.append(Self.byte(y + 1.596 * cr))
            pixels.append(Self.byte(y - 0.392 * cb - 0.813 * cr))
            pixels.append(Self.byte(y + 2.017 * cb))
        }
    }

    private static func byte(_ value: Float) -> UInt8 { value > 0 ? UInt8(min(value + 0.5, 255)) : 0 }   // NaN is black

    func write(to url: URL) throws {
        let space = channels == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * channels, bytesPerRow: channels * width,
                                  space: space, bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw SnapshotError("cannot create \(url.path)") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw SnapshotError("cannot write \(url.path)") }
    }
}
