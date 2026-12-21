import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// RGBA8 pixel buffer, row-major, premultiplied alpha (screenshots are opaque).
public struct Bitmap: Sendable {
    public let width: Int
    public let height: Int
    public var data: [UInt8]
    /// The source's own RGB space (e.g. Display P3), so pixel values match the file and nothing gets color-converted.
    public let colorSpace: CGColorSpace

    public init(width: Int, height: Int, data: [UInt8]? = nil, colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) {
        self.width = width
        self.height = height
        self.data = data ?? [UInt8](repeating: 255, count: width * height * 4)
        self.colorSpace = colorSpace
    }

    public init?(cgImage: CGImage) {
        let cs = cgImage.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        self.init(width: cgImage.width, height: cgImage.height, colorSpace: cs)
        let rect = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let ok = withContext { ctx in
            // undo the top-down flip: CGImage drawing expects the native bottom-up space
            ctx.translateBy(x: 0, y: rect.height); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cgImage, in: rect)
        }
        if !ok { return nil }
    }

    public init?(pngData: Data) {
        guard let src = CGImageSourceCreateWithData(pngData as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        self.init(cgImage: img)
    }

    public init?(url: URL) {
        guard let d = try? Data(contentsOf: url) else { return nil }
        self.init(pngData: d)
    }

    /// Runs drawing code in a CGContext backed by this buffer. The context is flipped so y=0 is the top row.
    @discardableResult
    public mutating func withContext(_ body: (CGContext) -> Void) -> Bool {
        let w = width, h = height, cs = colorSpace
        return data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            body(ctx)
            return true
        }
    }

    public func cgImage() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    public func pngData() -> Data? {
        guard let img = cgImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    @inline(__always) public func rgb(_ x: Int, _ y: Int) -> RGB {
        let i = (y * width + x) * 4
        return RGB(Double(data[i]), Double(data[i + 1]), Double(data[i + 2]))
    }

    @inline(__always) public mutating func set(_ x: Int, _ y: Int, _ c: RGB) {
        let i = (y * width + x) * 4
        data[i] = c.r.clampedByte; data[i + 1] = c.g.clampedByte; data[i + 2] = c.b.clampedByte; data[i + 3] = 255
    }

    /// Copies whole rows [from, from+count) of `src` into rows starting at `to` of self.
    public mutating func copyRows(from src: Bitmap, _ from: Int, count: Int, to: Int) {
        let rowBytes = width * 4
        for k in 0..<count {
            let sy = from + k, dy = to + k
            guard sy >= 0, sy < src.height, dy >= 0, dy < height else { continue }
            data.replaceSubrange(dy * rowBytes..<(dy + 1) * rowBytes, with: src.data[sy * rowBytes..<(sy + 1) * rowBytes])
        }
    }

    public mutating func fillRow(_ y: Int, x0: Int = 0, x1: Int? = nil, _ c: RGB) {
        guard y >= 0, y < height else { return }
        for x in max(0, x0)..<min(width, x1 ?? width) { set(x, y, c) }
    }
}

public struct RGB: Hashable, Sendable, Codable {
    public var r, g, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public init(hex: UInt32) { self.init(Double(hex >> 16 & 255), Double(hex >> 8 & 255), Double(hex & 255)) }
    public static let white = RGB(255, 255, 255)
    public static func + (a: RGB, b: RGB) -> RGB { RGB(a.r + b.r, a.g + b.g, a.b + b.b) }
    public static func - (a: RGB, b: RGB) -> RGB { RGB(a.r - b.r, a.g - b.g, a.b - b.b) }
    public static func * (a: RGB, k: Double) -> RGB { RGB(a.r * k, a.g * k, a.b * k) }
    public func dot(_ o: RGB) -> Double { r * o.r + g * o.g + b * o.b }
    public func maxDiff(_ o: RGB) -> Double { max(abs(r - o.r), abs(g - o.g), abs(b - o.b)) }
    public func mix(_ o: RGB, _ t: Double) -> RGB { self + (o - self) * t }
    public var cgColor: CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
}

extension Double {
    var clampedByte: UInt8 { UInt8(Swift.max(0, Swift.min(255, (self).rounded()))) }
}
