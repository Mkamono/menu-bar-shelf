import CoreGraphics
import Foundation

struct MenuBarGlyphs {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        .union(.byteOrder32Big)

    private let width: Int
    private let height: Int
    private let pixels: [UInt8]
    private let upperBackground: [Double]
    private let lowerBackground: [Double]

    init?(capture: CGImage) {
        let width = capture.width
        let height = capture.height
        guard width > 0, height >= 8,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: Self.colorSpace,
                                      bitmapInfo: Self.bitmapInfo.rawValue),
              let data = context.data else { return nil }
        context.setBlendMode(.copy)
        context.draw(capture, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let pixels = Array(UnsafeBufferPointer(start: bytes, count: width * height * 4))
        self.width = width
        self.height = height
        self.pixels = pixels
        upperBackground = Self.background(in: pixels, width: width, rows: 1...3)
        lowerBackground = Self.background(in: pixels, width: width, rows: (height - 4)...(height - 2))
    }

    func image(in rect: CGRect) -> CGImage? {
        let crop = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !crop.isNull, crop.width >= 1, crop.height >= 1 else { return nil }
        let cropWidth = Int(crop.width)
        let cropHeight = Int(crop.height)
        let firstX = Int(crop.minX)
        let firstY = Int(crop.minY)
        var output = [UInt8](repeating: 0, count: cropWidth * cropHeight * 4)
        var hasForeground = false

        for row in 0..<cropHeight {
            let y = firstY + row
            let mix = min(1, max(0, Double(y - 2) / Double(height - 5)))
            for column in 0..<cropWidth {
                let x = firstX + column
                let source = (y * width + x) * 4
                let target = (row * cropWidth + column) * 4
                let background = background(at: x, mix: mix)
                let observed = RGB(r: Double(pixels[source]), g: Double(pixels[source + 1]),
                                   b: Double(pixels[source + 2]))
                let difference = max(abs(observed.r - background.r), abs(observed.g - background.g),
                                     abs(observed.b - background.b))
                guard difference > 12 else { continue }

                // Find the smallest opacity that can composite this pixel over
                // the estimated wallpaper, without picking a fixed key color.
                let opacity = max(Self.opacity(observed.r, background.r),
                                  Self.opacity(observed.g, background.g),
                                  Self.opacity(observed.b, background.b))
                guard opacity > 0.06 else { continue }
                let softness = min(1, (difference - 12) / 12)
                let backgroundWeight = 1 - opacity
                output[target] = Self.byte((observed.r - background.r * backgroundWeight) * softness)
                output[target + 1] = Self.byte((observed.g - background.g * backgroundWeight) * softness)
                output[target + 2] = Self.byte((observed.b - background.b * backgroundWeight) * softness)
                output[target + 3] = Self.byte(opacity * softness * 255)
                hasForeground = hasForeground || output[target + 3] >= 24
            }
        }

        guard hasForeground, let provider = CGDataProvider(data: Data(output) as CFData) else { return nil }
        return CGImage(width: cropWidth, height: cropHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: cropWidth * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private struct RGB {
        let r: Double
        let g: Double
        let b: Double
    }

    private func background(at x: Int, mix: Double) -> RGB {
        let index = x * 3
        return RGB(r: upperBackground[index] * (1 - mix) + lowerBackground[index] * mix,
                   g: upperBackground[index + 1] * (1 - mix) + lowerBackground[index + 1] * mix,
                   b: upperBackground[index + 2] * (1 - mix) + lowerBackground[index + 2] * mix)
    }

    private static func background(in pixels: [UInt8], width: Int, rows: ClosedRange<Int>) -> [Double] {
        (0..<(width * 3)).map { index in
            let offset = (index / 3) * 4 + index % 3
            let samples = rows.map { pixels[$0 * width * 4 + offset] }.sorted()
            return Double(samples[samples.count / 2])
        }
    }

    private static func opacity(_ observed: Double, _ background: Double) -> Double {
        if observed > background {
            return (observed - background) / (255 - background)
        }
        if observed < background {
            return (background - observed) / background
        }
        return 0
    }

    private static func byte(_ value: Double) -> UInt8 {
        UInt8(clamping: Int(value.rounded()))
    }
}
