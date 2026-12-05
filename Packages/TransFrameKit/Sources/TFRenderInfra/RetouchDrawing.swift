import CoreGraphics
import TFDomain

enum RetouchDrawing {
    private static let maximumPatchEdge = 192

    static func draw(
        _ retouch: RetouchAnnotation, base: PixelImage, visible: CGRect, protected: [DocumentRect], in context: CGContext
    ) {
        let limits = visible.intersection(base.pixelSize.bounds)
        let region = retouch.rect.raw.integral.intersection(limits)
        guard !region.isEmpty else { return }
        let size = PixelSize(width: min(Int(region.width), maximumPatchEdge), height: min(Int(region.height), maximumPatchEdge))
        guard size.width > 0, size.height > 0, let repair = patch(over: region, size: size, base: base, visible: limits, protected: protected)
        else { return }
        Bitmap.drawImage(repair, in: region, context: context)
        guard let text = retouch.replacement, !text.isEmpty else { return }
        let frame = retouch.rect.raw
        var fontSize = max(3, min(retouch.fontSize ?? frame.height * 0.8, frame.height * 0.85))
        while fontSize > 3, TextDrawing.measure(text, fontSize: fontSize, maxWidth: frame.width).height > frame.height {
            fontSize *= 0.85
        }
        context.saveGState()
        context.clip(to: region)
        TextDrawing.draw(text, in: frame, fontSize: fontSize, color: retouch.color, alignment: .leading, rightToLeft: false, context: context)
        context.restoreGState()
    }

    private static func patch(
        over region: CGRect, size: PixelSize, base: PixelImage, visible: CGRect, protected: [DocumentRect]
    ) -> CGImage? {
        let horizontal = PixelSize(width: size.width, height: 1)
        let vertical = PixelSize(width: 1, height: size.height)
        let top = sample(CGRect(x: region.minX, y: region.minY - 1, width: region.width, height: 1), size: horizontal)
        let bottom = sample(CGRect(x: region.minX, y: region.maxY, width: region.width, height: 1), size: horizontal)
        let left = sample(CGRect(x: region.minX - 1, y: region.minY, width: 1, height: region.height), size: vertical)
        let right = sample(CGRect(x: region.maxX, y: region.minY, width: 1, height: region.height), size: vertical)
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        guard let patch = Bitmap.context(size: size, colorSpace: space), let bytes = patch.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for row in 0..<size.height {
            for column in 0..<size.width {
                let x = (Double(column) + 0.5) * region.width / Double(size.width)
                let y = (Double(row) + 0.5) * region.height / Double(size.height)
                var color = SIMD3<Double>.zero
                var totalWeight = 0.0
                blend(top, index: column, distance: y)
                blend(bottom, index: column, distance: region.height - y)
                blend(left, index: row, distance: x)
                blend(right, index: row, distance: region.width - x)
                color = totalWeight > 0 ? color / totalWeight : SIMD3(repeating: 255)
                let byte = row * patch.bytesPerRow + column * 4
                bytes[byte] = UInt8(clamping: Int(color.x.rounded()))
                bytes[byte + 1] = UInt8(clamping: Int(color.y.rounded()))
                bytes[byte + 2] = UInt8(clamping: Int(color.z.rounded()))
                bytes[byte + 3] = 255

                func blend(_ strip: [SIMD3<Double>]?, index: Int, distance: Double) {
                    guard let strip else { return }
                    let weight = 1 / max(distance, 0.5)
                    color += strip[index] * weight
                    totalWeight += weight
                }
            }
        }
        return patch.makeImage()

        func sample(_ rect: CGRect, size: PixelSize) -> [SIMD3<Double>]? {
            guard visible.contains(rect), !protected.contains(where: { $0.raw.intersects(rect) }),
                  let image = base.cgImage.cropping(to: rect),
                  let strip = Bitmap.context(size: size, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
                  let data = strip.data?.assumingMemoryBound(to: UInt8.self)
            else { return nil }
            strip.draw(image, in: size.bounds)
            return (0..<max(size.width, size.height)).map { index in
                let byte = size.width == 1 ? index * strip.bytesPerRow : index * 4
                let transparent = 255 - Double(data[byte + 3])
                return SIMD3(Double(data[byte]) + transparent, Double(data[byte + 1]) + transparent, Double(data[byte + 2]) + transparent)
            }
        }
    }
}
