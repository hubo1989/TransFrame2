import Accelerate
import CONNXOCR
import CoreGraphics
import Foundation
import TFDomain

private final class ONNXSessionBox {
    let handle: OpaquePointer
    init(_ handle: OpaquePointer) { self.handle = handle }
    deinit { connx_ocr_destroy(handle) }
}

public actor ONNXPaddleRuntime {
    private var session: ONNXSessionBox?
    private var loadedPaths: ONNXPaddleModelPaths?

    public init() {}

    public func recognize(_ image: CGImage, paths: ONNXPaddleModelPaths) throws(AppError) -> RawRecognition {
        let handle = try ensureSession(paths: paths)
        let origW = image.width
        let origH = image.height
        guard origW > 0, origH > 0 else { throw .recognition(.imageUnreadable) }

        let bgra = try Self.renderBGRA(image)
        defer { bgra.deallocate() }

        let items = try detectCropItems(handle: handle, bgra: bgra, origW: origW, origH: origH)
        guard !items.isEmpty else { return RawRecognition(observations: [], sent: .nothing) }

        let recognized = try recognizeCropItems(handle: handle, bgra: bgra, origW: origW, origH: origH, items: items)
        var observations: [RawObservation] = []
        observations.reserveCapacity(items.count)
        for (itemIdx, item) in items.enumerated() {
            guard let rec = recognized[itemIdx] else { continue }
            let trimmed = rec.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            observations.append(RawObservation(
                text: rec.text,
                box: item.origBox,
                quad: item.origQuad,
                confidence: Double(rec.confidence),
                style: SegmentStyleHint(fontSize: item.origBox.height * 0.8)
            ))
        }
        return RawRecognition(observations: observations, sent: .nothing)
    }

    private struct CropItem {
        let origBox: FrameRect
        let origQuad: [CGPoint]
        let cropX: Int
        let cropY: Int
        let cropW: Int
        let cropH: Int
        let isVertical: Bool
        let recWidth: Int
    }

    private func detectCropItems(
        handle: OpaquePointer,
        bgra: UnsafeMutablePointer<UInt8>,
        origW: Int,
        origH: Int
    ) throws(AppError) -> [CropItem] {
        let (detW, detH) = Self.detDimensions(width: origW, height: origH)
        let detData = try Self.prepareDetInput(bgra: bgra, srcWidth: origW, srcHeight: origH, dstWidth: detW, dstHeight: detH)

        var detResult = CONNXOCRDetResult()
        var errPtr: UnsafeMutablePointer<CChar>?
        let detStatus = detData.withUnsafeBufferPointer { buf in
            connx_ocr_detect(handle, buf.baseAddress, Int32(detH), Int32(detW), 0.3, 0.6, 1.5, 1000, &detResult, &errPtr)
        }
        defer {
            connx_ocr_free_det_result(&detResult)
            if let errPtr { connx_ocr_free_string(errPtr) }
        }
        guard detStatus == 0 else {
            let msg = errPtr.map { String(cString: $0) } ?? "detection failed"
            throw .engine(.invalidResponse(.paddleLocal, detail: msg))
        }
        let boxCount = detResult.count
        guard boxCount > 0, let boxesPtr = detResult.boxes else { return [] }

        let scaleX = Double(origW) / Double(detW)
        let scaleY = Double(origH) / Double(detH)
        let boxes = Array(UnsafeBufferPointer(start: boxesPtr, count: detResult.count))

        var items: [CropItem] = []
        items.reserveCapacity(boxes.count)
        for b in boxes {
            let x0 = max(0.0, min(Double(origW), Double(b.x) * scaleX))
            let y0 = max(0.0, min(Double(origH), Double(b.y) * scaleY))
            let x1 = max(x0, min(Double(origW), Double(b.x + b.width) * scaleX))
            let y1 = max(y0, min(Double(origH), Double(b.y + b.height) * scaleY))
            let w = Int(x1.rounded(.up) - x0.rounded(.down))
            let h = Int(y1.rounded(.up) - y0.rounded(.down))
            guard w >= 2, h >= 2 else { continue }

            let cx = max(0, min(origW - 1, Int(x0.rounded(.down))))
            let cy = max(0, min(origH - 1, Int(y0.rounded(.down))))
            let cw = max(2, min(origW - cx, w))
            let ch = max(2, min(origH - cy, h))
            let isVertical = Double(ch) > Double(cw) * 1.5
            let orientedW = isVertical ? ch : cw
            let orientedH = isVertical ? cw : ch
            let recW = max(16, min(3200, Int((Double(orientedW) * 48.0 / Double(orientedH)).rounded())))
            let origBox = FrameRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            let quad = [
                CGPoint(x: Double(b.quad.0) * scaleX, y: Double(b.quad.1) * scaleY),
                CGPoint(x: Double(b.quad.2) * scaleX, y: Double(b.quad.3) * scaleY),
                CGPoint(x: Double(b.quad.4) * scaleX, y: Double(b.quad.5) * scaleY),
                CGPoint(x: Double(b.quad.6) * scaleX, y: Double(b.quad.7) * scaleY),
            ]
            items.append(CropItem(
                origBox: origBox, origQuad: quad,
                cropX: cx, cropY: cy, cropW: cw, cropH: ch,
                isVertical: isVertical, recWidth: recW
            ))
        }
        return items
    }

    private func recognizeCropItems(
        handle: OpaquePointer,
        bgra: UnsafeMutablePointer<UInt8>,
        origW: Int,
        origH: Int,
        items: [CropItem]
    ) throws(AppError) -> [(text: String, confidence: Float)?] {
        let sortedIndices = items.indices.sorted { items[$0].recWidth < items[$1].recWidth }
        let batchSize = 12
        var recognized = [(text: String, confidence: Float)?](repeating: nil, count: items.count)

        for start in stride(from: 0, to: sortedIndices.count, by: batchSize) {
            let end = min(start + batchSize, sortedIndices.count)
            let batchSlice = Array(sortedIndices[start..<end])
            let batchMaxW = max(32, batchSlice.map { items[$0].recWidth }.max() ?? 32)
            let alignedBatchW = ((batchMaxW + 7) / 8) * 8

            var batchTensor = [Float](repeating: 0, count: batchSlice.count * 3 * 48 * alignedBatchW)
            for (bIdx, itemIdx) in batchSlice.enumerated() {
                try Self.fillRecCrop(
                    bgra: bgra, srcSize: (origW, origH), item: items[itemIdx],
                    batchStrideW: alignedBatchW, into: &batchTensor, batchIndex: bIdx
                )
            }

            var recResult = CONNXOCRRecResult()
            var recErrPtr: UnsafeMutablePointer<CChar>?
            let recStatus = batchTensor.withUnsafeBufferPointer { buf in
                connx_ocr_recognize_batch(handle, buf.baseAddress, Int32(batchSlice.count), 48, Int32(alignedBatchW), &recResult, &recErrPtr)
            }
            defer {
                connx_ocr_free_rec_result(&recResult)
                if let recErrPtr { connx_ocr_free_string(recErrPtr) }
            }
            guard recStatus == 0, recResult.count == batchSlice.count, let recItems = recResult.items else {
                let msg = recErrPtr.map { String(cString: $0) } ?? "recognition failed"
                throw .engine(.invalidResponse(.paddleLocal, detail: msg))
            }

            for (bIdx, itemIdx) in batchSlice.enumerated() {
                let text = recItems[bIdx].text.map { String(cString: $0) } ?? ""
                recognized[itemIdx] = (text, recItems[bIdx].confidence)
            }
        }
        return recognized
    }

    private func ensureSession(paths: ONNXPaddleModelPaths) throws(AppError) -> OpaquePointer {
        if let session, loadedPaths == paths {
            return session.handle
        }
        self.session = nil
        self.loadedPaths = nil
        var errPtr: UnsafeMutablePointer<CChar>?
        let threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)))
        let created = connx_ocr_create(paths.detModelPath, paths.recModelPath, paths.keysPath, threads, &errPtr)
        defer { if let errPtr { connx_ocr_free_string(errPtr) } }
        guard let created else {
            let msg = errPtr.map { String(cString: $0) } ?? "failed to initialize ONNX Runtime"
            throw .engine(.invalidResponse(.paddleLocal, detail: msg))
        }
        self.session = ONNXSessionBox(created)
        self.loadedPaths = paths
        return created
    }

    static func detDimensions(width: Int, height: Int, maxEdge: Int = 1280) -> (Int, Int) {
        let longest = max(width, height)
        let ratio = longest > maxEdge ? Double(maxEdge) / Double(longest) : 1.0
        let w = max(32, Int((Double(width) * ratio / 32.0).rounded()) * 32)
        let h = max(32, Int((Double(height) * ratio / 32.0).rounded()) * 32)
        return (w, h)
    }

    private static func renderBGRA(_ image: CGImage) throws(AppError) -> UnsafeMutablePointer<UInt8> {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: height * bytesPerRow)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: space, bitmapInfo: bitmapInfo
              ) else {
            buffer.deallocate()
            throw .recognition(.imageUnreadable)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    private static func prepareDetInput(
        bgra: UnsafeMutablePointer<UInt8>,
        srcWidth: Int,
        srcHeight: Int,
        dstWidth: Int,
        dstHeight: Int
    ) throws(AppError) -> [Float] {
        var srcBuf = vImage_Buffer(
            data: bgra,
            height: vImagePixelCount(srcHeight),
            width: vImagePixelCount(srcWidth),
            rowBytes: srcWidth * 4
        )
        let scaledBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: dstHeight * dstWidth * 4)
        defer { scaledBytes.deallocate() }
        var dstBuf = vImage_Buffer(
            data: scaledBytes,
            height: vImagePixelCount(dstHeight),
            width: vImagePixelCount(dstWidth),
            rowBytes: dstWidth * 4
        )

        if srcWidth == dstWidth && srcHeight == dstHeight {
            memcpy(scaledBytes, bgra, dstHeight * dstWidth * 4)
        } else {
            let err = vImageScale_ARGB8888(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
            guard err == kvImageNoError else { throw .recognition(.imageUnreadable) }
        }

        let planeSize = dstWidth * dstHeight
        var tensor = [Float](repeating: 0, count: 3 * planeSize)
        // ImageNet mean/std in BGR order (matching det PreProcess img_mode: BGR)
        let meanB: Float = 0.406, meanG: Float = 0.456, meanR: Float = 0.485
        let invStdB: Float = 1.0 / (255.0 * 0.225)
        let invStdG: Float = 1.0 / (255.0 * 0.224)
        let invStdR: Float = 1.0 / (255.0 * 0.229)
        let normMeanB = meanB / 0.225
        let normMeanG = meanG / 0.224
        let normMeanR = meanR / 0.229

        for i in 0..<planeSize {
            let offset = i * 4
            tensor[i] = Float(scaledBytes[offset]) * invStdB - normMeanB
            tensor[planeSize + i] = Float(scaledBytes[offset + 1]) * invStdG - normMeanG
            tensor[2 * planeSize + i] = Float(scaledBytes[offset + 2]) * invStdR - normMeanR
        }
        return tensor
    }

    private static func fillRecCrop(
        bgra: UnsafeMutablePointer<UInt8>,
        srcSize: (width: Int, height: Int),
        item: CropItem,
        batchStrideW: Int,
        into tensor: inout [Float],
        batchIndex: Int
    ) throws(AppError) {
        let srcOffset = (item.cropY * srcSize.width + item.cropX) * 4
        var cropBuf = vImage_Buffer(
            data: bgra.advanced(by: srcOffset),
            height: vImagePixelCount(item.cropH),
            width: vImagePixelCount(item.cropW),
            rowBytes: srcSize.width * 4
        )

        let orientedW = item.isVertical ? item.cropH : item.cropW
        let orientedH = item.isVertical ? item.cropW : item.cropH
        let orientedBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: orientedH * orientedW * 4)
        defer { orientedBytes.deallocate() }
        var orientedBuf = vImage_Buffer(
            data: orientedBytes,
            height: vImagePixelCount(orientedH),
            width: vImagePixelCount(orientedW),
            rowBytes: orientedW * 4
        )

        if item.isVertical {
            let bgColor: [UInt8] = [255, 255, 255, 255]
            let err = vImageRotate90_ARGB8888(&cropBuf, &orientedBuf, UInt8(kRotate90DegreesCounterClockwise), bgColor, vImage_Flags(kvImageNoFlags))
            guard err == kvImageNoError else { throw .recognition(.imageUnreadable) }
        }

        let dstWidth = item.recWidth
        let dstHeight = 48
        let scaledBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: dstHeight * dstWidth * 4)
        defer { scaledBytes.deallocate() }
        var dstBuf = vImage_Buffer(
            data: scaledBytes,
            height: vImagePixelCount(dstHeight),
            width: vImagePixelCount(dstWidth),
            rowBytes: dstWidth * 4
        )

        var scaleSrc = item.isVertical ? orientedBuf : cropBuf
        let err = vImageScale_ARGB8888(&scaleSrc, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
        guard err == kvImageNoError else { throw .recognition(.imageUnreadable) }

        let planeStride = dstHeight * batchStrideW
        let batchBase = batchIndex * 3 * planeStride
        let scale: Float = 1.0 / 127.5
        for y in 0..<dstHeight {
            let srcRow = y * dstWidth * 4
            let dstRow = y * batchStrideW
            for x in 0..<dstWidth {
                let p = srcRow + x * 4
                let d = dstRow + x
                tensor[batchBase + d] = Float(scaledBytes[p]) * scale - 1.0
                tensor[batchBase + planeStride + d] = Float(scaledBytes[p + 1]) * scale - 1.0
                tensor[batchBase + 2 * planeStride + d] = Float(scaledBytes[p + 2]) * scale - 1.0
            }
        }
    }
}

struct ONNXPaddleEngine: RecognitionEngine {
    let descriptor: EngineDescriptor
    let modelStore: ONNXPaddleModelStore
    let runtime: ONNXPaddleRuntime
    let customModelDirectory: String?

    func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
        let paths = try await modelStore.ensureModels(customDirectory: customModelDirectory, onProgress: { _ in })
        return try await runtime.recognize(image.cgImage, paths: paths)
    }
}
