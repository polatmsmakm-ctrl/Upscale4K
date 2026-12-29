import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Quality: String, CaseIterable, Identifiable {
    case fast, best
    var id: String { rawValue }
    var title: String { self == .fast ? "سريع" : "أدق" }
    var modelName: String { self == .fast ? "UpscaleFast" : "UpscaleBest" }
}

enum UpscaleError: LocalizedError {
    case unreadable, modelMissing, prediction, encode

    var errorDescription: String? {
        switch self {
        case .unreadable: return "ما قدرت أقرأ الصورة"
        case .modelMissing: return "ملف الذكاء الاصطناعي ناقص، ثبّت التطبيق من جديد"
        case .prediction: return "توقفت المعالجة، خل التطبيق مفتوح وحاول مرة ثانية"
        case .encode: return "ما قدرت أحفظ النتيجة، تأكد من المساحة"
        }
    }
}

/// 8-bit RGBA pixels, already rotated upright.
struct Pixels {
    var width: Int
    var height: Int
    var data: [UInt8]
    var space: CGColorSpace
}

/// Upscales with Real-ESRGAN (x4) in overlapping tiles, resampling every tile
/// straight to the final size so a full x4 image is never held in memory.
final class Upscaler {
    static let targetLongSide = 3840

    private let tile = 256
    private let pad = 16
    private let feather = 8
    private let factor = 4

    private let model: MLModel
    private let inputBuffer: CVPixelBuffer

    init(quality: Quality) throws {
        guard let url = Bundle.main.url(forResource: quality.modelName, withExtension: "mlmodelc") else {
            throw UpscaleError.modelMissing
        }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all
        #endif
        model = try MLModel(contentsOf: url, configuration: config)

        var buffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, tile, tile, kCVPixelFormatType_32BGRA, attrs, &buffer)
        guard let buffer else { throw UpscaleError.prediction }
        inputBuffer = buffer
    }

    static func outputSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let scale = Double(targetLongSide) / Double(max(width, height))
        return (max(1, Int((Double(width) * scale).rounded())),
                max(1, Int((Double(height) * scale).rounded())))
    }

    func upscale(_ source: Pixels, progress: @escaping (Double) -> Void) throws -> Pixels {
        let out = Self.outputSize(width: source.width, height: source.height)
        let long = max(source.width, source.height)
        // Very small pictures need more than x4, so the model runs twice.
        guard Double(Self.targetLongSide) / Double(long * factor) > 1.6 else {
            return try enlarge(source, to: out, progress: progress)
        }
        let firstShare = 0.1
        let middle = try enlarge(source, to: (source.width * factor, source.height * factor)) {
            progress($0 * firstShare)
        }
        // Tiny inputs may still be short of 4K; the resampler covers what is left.
        return try enlarge(middle, to: out) { progress(firstShare + $0 * (1 - firstShare)) }
    }

    // MARK: - Tiles

    /// How one tile contributes to the output along one axis.
    private struct Axis {
        var outStart: Int
        var count: Int
        var taps: Int
        var index: [Int]      // count * taps, positions inside the enlarged tile
        var weight: [Float]   // count * taps
        var blend: [Float]    // count, ramps to zero over the seam
    }

    private func axis(tileIndex: Int, tileCount: Int, size: Int, outSize: Int) -> Axis {
        let core = tile - 2 * pad
        let enlarged = tile * factor
        let step = Double(size * factor) / Double(outSize)
        let start = tileIndex * core
        let end = min(start + core, size)
        let low = Double(start * factor), high = Double(end * factor)
        let ramp = Double(feather * factor)
        let isFirst = tileIndex == 0, isLast = tileIndex == tileCount - 1

        let from = isFirst ? 0 : max(0, Int(((low - ramp) / step).rounded(.down)))
        let to = isLast ? outSize : min(outSize, Int(((high + ramp) / step).rounded(.up)))
        let stretch = max(1, step)
        let support = 3 * stretch
        let taps = Int(support.rounded(.up)) * 2 + 1
        let origin = Double((start - pad) * factor)

        var result = Axis(outStart: from, count: max(0, to - from), taps: taps, index: [], weight: [], blend: [])
        for o in from..<max(from, to) {
            let edge = (Double(o) + 0.5) * step
            var b = 1.0
            if !isFirst { b *= min(1, max(0, (edge - (low - ramp)) / (2 * ramp))) }
            if !isLast { b *= 1 - min(1, max(0, (edge - (high - ramp)) / (2 * ramp))) }
            result.blend.append(Float(b))

            let center = edge - 0.5 - origin
            let first = Int(center.rounded()) - taps / 2
            var weights = [Double](repeating: 0, count: taps)
            var sum = 0.0
            for t in 0..<taps {
                let w = lanczos((Double(first + t) - center) / stretch)
                weights[t] = w
                sum += w
            }
            for t in 0..<taps {
                result.index.append(min(enlarged - 1, max(0, first + t)))
                result.weight.append(Float(weights[t] / sum))
            }
        }
        return result
    }

    private func lanczos(_ x: Double) -> Double {
        if abs(x) < 1e-9 { return 1 }
        if abs(x) >= 3 { return 0 }
        let p = Double.pi * x
        return 3 * sin(p) * sin(p / 3) / (p * p)
    }

    private func enlarge(_ src: Pixels, to out: (width: Int, height: Int),
                         progress: (Double) -> Void) throws -> Pixels {
        let core = tile - 2 * pad
        let cols = (src.width + core - 1) / core
        let rows = (src.height + core - 1) / core
        let xAxes = (0..<cols).map { axis(tileIndex: $0, tileCount: cols, size: src.width, outSize: out.width) }

        var sum = [Float](repeating: 0, count: out.width * out.height * 3)
        var done = 0
        for r in 0..<rows {
            let y = axis(tileIndex: r, tileCount: rows, size: src.height, outSize: out.height)
            for c in 0..<cols {
                try Task.checkCancellation()
                try autoreleasepool {
                    fillInput(src, x0: c * core - pad, y0: r * core - pad)
                    let result = try predict()
                    accumulate(result, x: xAxes[c], y: y, outWidth: out.width, into: &sum)
                }
                done += 1
                progress(Double(done) / Double(cols * rows))
            }
        }

        var bytes = [UInt8](repeating: 255, count: out.width * out.height * 4)
        sum.withUnsafeBufferPointer { s in
            bytes.withUnsafeMutableBufferPointer { b in
                for i in 0..<(out.width * out.height) {
                    for ch in 0..<3 {
                        b[i * 4 + ch] = UInt8(max(0, min(255, s[i * 3 + ch] + 0.5)))
                    }
                }
            }
        }
        return Pixels(width: out.width, height: out.height, data: bytes, space: src.space)
    }

    private func fillInput(_ src: Pixels, x0: Int, y0: Int) {
        CVPixelBufferLockBaseAddress(inputBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(inputBuffer, []) }
        let dst = CVPixelBufferGetBaseAddress(inputBuffer)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(inputBuffer)
        src.data.withUnsafeBufferPointer { s in
            for y in 0..<tile {
                let sy = min(src.height - 1, max(0, y0 + y))
                for x in 0..<tile {
                    let sx = min(src.width - 1, max(0, x0 + x))
                    let from = (sy * src.width + sx) * 4
                    let to = y * stride + x * 4
                    dst[to] = s[from + 2]
                    dst[to + 1] = s[from + 1]
                    dst[to + 2] = s[from]
                    dst[to + 3] = 255
                }
            }
        }
    }

    private func predict() throws -> CVPixelBuffer {
        do {
            let input = try MLDictionaryFeatureProvider(
                dictionary: ["image": MLFeatureValue(pixelBuffer: inputBuffer)])
            let output = try model.prediction(from: input)
            guard let buffer = output.featureValue(for: "output")?.imageBufferValue else {
                throw UpscaleError.prediction
            }
            return buffer
        } catch {
            throw UpscaleError.prediction
        }
    }

    private func accumulate(_ buffer: CVPixelBuffer, x: Axis, y: Axis, outWidth: Int, into sum: inout [Float]) {
        guard x.count > 0, y.count > 0, let top = y.index.min(), let bottom = y.index.max() else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let pixels = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let lineLength = x.count * 3
        var lines = [Float](repeating: 0, count: (bottom - top + 1) * lineLength)

        lines.withUnsafeMutableBufferPointer { lines in
            x.index.withUnsafeBufferPointer { index in
                x.weight.withUnsafeBufferPointer { weight in
                    for row in top...bottom {
                        let line = pixels + row * stride
                        let base = (row - top) * lineLength
                        for i in 0..<x.count {
                            var r: Float = 0, g: Float = 0, b: Float = 0
                            for t in (i * x.taps)..<((i + 1) * x.taps) {
                                let p = line + index[t] * 4
                                let w = weight[t]
                                b += w * Float(p[0])
                                g += w * Float(p[1])
                                r += w * Float(p[2])
                            }
                            let k = x.blend[i]
                            lines[base + i * 3] = r * k
                            lines[base + i * 3 + 1] = g * k
                            lines[base + i * 3 + 2] = b * k
                        }
                    }
                }
            }
            sum.withUnsafeMutableBufferPointer { sum in
                for i in 0..<y.count {
                    let to = ((y.outStart + i) * outWidth + x.outStart) * 3
                    for t in 0..<y.taps {
                        let w = y.weight[i * y.taps + t] * y.blend[i]
                        if w == 0 { continue }
                        let from = (y.index[i * y.taps + t] - top) * lineLength
                        for k in 0..<lineLength { sum[to + k] += w * lines[from + k] }
                    }
                }
            }
        }
    }
}

// MARK: - Reading and writing files

enum ImageFile {
    /// Upright size without decoding the picture.
    static func size(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (h, w) : (w, h)
    }

    /// Decoded and rotated upright, no larger than `maxSide`.
    static func decode(_ url: URL, maxSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ] as CFDictionary)
    }

    static func pixels(from url: URL) throws -> Pixels {
        guard let size = size(of: url),
              let image = decode(url, maxSide: max(size.width, size.height)) else {
            throw UpscaleError.unreadable
        }
        var space = CGColorSpace(name: CGColorSpace.sRGB)!
        if let own = image.colorSpace, own.model == .rgb, own.supportsOutput, !CGColorSpaceUsesExtendedRange(own) {
            space = own
        }
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 255, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
            context.draw(image, in: rect)
            return true
        }
        guard ok else { throw UpscaleError.unreadable }
        return Pixels(width: w, height: h, data: data, space: space)
    }

    /// Writes a JPEG and keeps the original date, place and camera details.
    static func write(_ pixels: Pixels, original: URL, to url: URL) throws {
        guard let provider = CGDataProvider(data: Data(pixels.data) as CFData),
              let image = CGImage(width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: pixels.width * 4, space: pixels.space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw UpscaleError.encode }

        var info: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95,
                                     kCGImagePropertyOrientation: 1]
        if let source = CGImageSourceCreateWithURL(original as CFURL, nil),
           let old = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if var exif = old[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = pixels.width
                exif[kCGImagePropertyExifPixelYDimension] = pixels.height
                info[kCGImagePropertyExifDictionary] = exif
            }
            if var tiff = old[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                info[kCGImagePropertyTIFFDictionary] = tiff
            }
            info[kCGImagePropertyGPSDictionary] = old[kCGImagePropertyGPSDictionary]
        }
        CGImageDestinationAddImage(destination, image, info as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw UpscaleError.encode }
    }
}
