import CoreGraphics
import TFDomain

public enum ImageCanvas {
    private static let maximumTileEdge = 1200
    private static let spacing = 16

    public static func collage(_ images: [PixelImage], layout: CollageLayout) throws(AppError) -> PixelImage {
        guard images.count >= 2, images.count <= CollageLayout.maximumInputs else { throw .render(.canvasTooLarge) }
        let tileSize = min(maximumTileEdge, images.map { max($0.pixelSize.width, $0.pixelSize.height) }.max() ?? 1)
        if layout == .grid {
            let columns = Int(ceil(sqrt(Double(images.count))))
            let rows = (images.count + columns - 1) / columns
            let size = PixelSize(width: extent(cells: columns, tileSize: tileSize), height: extent(cells: rows, tileSize: tileSize))
            return try render(size) { context in
                for (index, image) in images.enumerated() {
                    let cell = CGRect(
                        x: spacing + index % columns * (tileSize + spacing), y: spacing + index / columns * (tileSize + spacing),
                        width: tileSize, height: tileSize
                    )
                    Bitmap.drawImage(image.cgImage, in: fitted(image.pixelSize, to: cell), context: context)
                }
            }
        }
        let horizontal = layout == .horizontal
        let lengths = images.map { image in
            let aspect = Double(image.pixelSize.width) / Double(image.pixelSize.height)
            let factor = horizontal ? aspect : 1 / aspect
            return max(1, Int((Double(tileSize) * factor).rounded()))
        }
        let length = lengths.reduce(0, +) + (lengths.count + 1) * spacing
        let cross = extent(cells: 1, tileSize: tileSize)
        return try render(PixelSize(width: horizontal ? length : cross, height: horizontal ? cross : length)) { context in
            var offset = spacing
            for (image, length) in zip(images, lengths) {
                let rect = horizontal
                    ? CGRect(x: offset, y: spacing, width: length, height: tileSize)
                    : CGRect(x: spacing, y: offset, width: tileSize, height: length)
                Bitmap.drawImage(image.cgImage, in: rect, context: context)
                offset += length + spacing
            }
        }
    }

    public static func fit(_ image: PixelImage, to preset: SocialCanvasPreset) throws(AppError) -> PixelImage {
        let size = preset.pixelSize
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        return try render(size) { context in
            Bitmap.drawImage(image.cgImage, in: fitted(image.pixelSize, to: bounds), context: context)
        }
    }

    private static func extent(cells: Int, tileSize: Int) -> Int { cells * tileSize + (cells + 1) * spacing }

    private static func fitted(_ source: PixelSize, to target: CGRect) -> CGRect {
        let scale = min(target.width / Double(source.width), target.height / Double(source.height))
        let width = (Double(source.width) * scale).rounded(), height = (Double(source.height) * scale).rounded()
        return CGRect(x: target.minX + floor((target.width - width) / 2), y: target.minY + floor((target.height - height) / 2),
                      width: max(width, 1), height: max(height, 1))
    }

    private static func render(_ size: PixelSize, draw: (CGContext) -> Void) throws(AppError) -> PixelImage {
        guard size.pixelCount <= RenderPlan.maximumCanvasPixels, max(size.width, size.height) <= 32_768 else { throw .render(.canvasTooLarge) }
        guard let context = Bitmap.context(size: size, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
            throw .render(.contextUnavailable)
        }
        Bitmap.flip(context, height: size.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        context.interpolationQuality = .high
        draw(context)
        guard let image = PixelImage(bitmap: context, scale: 1) else { throw .render(.contextUnavailable) }
        return image
    }
}
