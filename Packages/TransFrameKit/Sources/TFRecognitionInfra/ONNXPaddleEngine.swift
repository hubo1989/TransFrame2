import Accelerate
import CONNXOCR
import CoreGraphics
import Foundation
import ImageIO
import os
import TFDomain

private final class ONNXSessionBox {
    let handle: OpaquePointer?
    private let onDestroy: (@Sendable () -> Void)?

    init(_ handle: OpaquePointer) {
        self.handle = handle
        self.onDestroy = nil
    }

    init(onDestroy: @escaping @Sendable () -> Void) {
        self.handle = nil
        self.onDestroy = onDestroy
    }

    deinit {
        if let handle { connx_ocr_destroy(handle) }
        onDestroy?()
    }
}

public actor ONNXPaddleRuntime {
    public static let defaultIdleTimeout: Duration = .seconds(12 * 60)
    public static let defaultRecBatchSize = 12
    public static var defaultIntraThreads: Int {
        max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))
    }

    struct TestHooks: Sendable {
        let onCreate: @Sendable (ONNXPaddleModelPaths, Int32) throws(AppError) -> Void
        let onWarmup: @Sendable () async throws(AppError) -> Void
        let onRecognize: @Sendable (CGImage) async throws(AppError) -> RawRecognition
        let onDestroy: @Sendable () -> Void
    }

    enum Backend: Sendable {
        case native
        case test(TestHooks)
    }

    private static let logger = Logger(subsystem: "com.transframe.v2", category: "recognition")

    private var session: ONNXSessionBox?
    private var loadedPaths: ONNXPaddleModelPaths?
    private var isWarmedUp = false
    private var initWaiters: [UUID: AsyncStream<Void>.Continuation]?
    private var activeRequests = 0
    private var activityToken: UInt64 = 0
    private var idleTask: Task<Void, Never>?

    private let idleTimeout: Duration?
    private let intraThreads: Int
    private let recBatchSize: Int
    private let backend: Backend

    private(set) var sessionCreateCount = 0
    private(set) var warmupCount = 0
    private(set) var releaseCount = 0

    var hasActiveSession: Bool { session != nil }

    public init(
        idleTimeout: Duration? = ONNXPaddleRuntime.defaultIdleTimeout,
        intraThreads: Int = ONNXPaddleRuntime.defaultIntraThreads,
        recBatchSize: Int = ONNXPaddleRuntime.defaultRecBatchSize
    ) {
        self.idleTimeout = idleTimeout
        self.intraThreads = max(2, min(6, intraThreads))
        self.recBatchSize = max(1, recBatchSize)
        self.backend = .native
    }

    init(
        idleTimeout: Duration? = ONNXPaddleRuntime.defaultIdleTimeout,
        intraThreads: Int = ONNXPaddleRuntime.defaultIntraThreads,
        recBatchSize: Int = ONNXPaddleRuntime.defaultRecBatchSize,
        testHooks: TestHooks
    ) {
        self.idleTimeout = idleTimeout
        self.intraThreads = max(2, min(6, intraThreads))
        self.recBatchSize = max(1, recBatchSize)
        self.backend = .test(testHooks)
    }

    /// Give an immediate user action at launch the first 100 ms to claim the runtime before synthetic warmup.
    public func prepareAtLaunch(paths: ONNXPaddleModelPaths) async throws(AppError) {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { throw .cancelled }
        try await prepare(paths: paths)
    }

    /// Warm up the ONNX Runtime session in the background; coalesces concurrent preparation and recognition calls.
    public func prepare(paths: ONNXPaddleModelPaths) async throws(AppError) {
        guard try await claimInitialization(paths: paths) else { return }
        defer { releaseInitWaiters() }

        activeRequests += 1
        defer {
            activeRequests -= 1
            scheduleIdleRelease()
        }

        _ = try ensureSession(paths: paths)
        if !isWarmedUp {
            try await runWarmup(paths: paths)
            isWarmedUp = true
            warmupCount += 1
        }
    }

    /// Release the underlying `OrtSession` immediately to reclaim resident memory.
    public func releaseSession() {
        idleTask?.cancel()
        idleTask = nil
        guard session != nil else { return }
        session = nil
        loadedPaths = nil
        isWarmedUp = false
        releaseCount += 1
        Self.logger.info("Released idle ONNX PaddleOCR session (releases=\(self.releaseCount))")
    }

    public func recognize(_ image: CGImage, paths: ONNXPaddleModelPaths) async throws(AppError) -> RawRecognition {
        let needsInit = try await claimInitialization(paths: paths)
        if needsInit {
            defer { releaseInitWaiters() }
            return try await performRecognize(image, paths: paths)
        }
        return try await performRecognize(image, paths: paths)
    }

    private func performRecognize(_ image: CGImage, paths: ONNXPaddleModelPaths) async throws(AppError) -> RawRecognition {
        activeRequests += 1
        defer {
            activeRequests -= 1
            scheduleIdleRelease()
        }

        switch backend {
        case .test(let hooks):
            _ = try ensureSession(paths: paths)
            let result = try await hooks.onRecognize(image)
            isWarmedUp = true
            return result
        case .native:
            let handle = try ensureSession(paths: paths)
            let result = try runNativeRecognize(image, handle: handle)
            isWarmedUp = true
            return result
        }
    }

    private func runNativeRecognize(_ image: CGImage, handle: OpaquePointer) throws(AppError) -> RawRecognition {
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

    private func runWarmup(paths: ONNXPaddleModelPaths) async throws(AppError) {
        switch backend {
        case .test(let hooks):
            try await hooks.onWarmup()
        case .native:
            let handle = try ensureSession(paths: paths)
            let sample = try Self.warmupSample()
            _ = try runNativeRecognize(sample, handle: handle)
        }
    }

    private func claimInitialization(paths: ONNXPaddleModelPaths) async throws(AppError) -> Bool {
        while initWaiters != nil {
            guard !Task.isCancelled else { throw .cancelled }
            let id = UUID()
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            initWaiters?[id] = continuation
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            initWaiters?[id] = nil
        }
        guard !Task.isCancelled else { throw .cancelled }
        if session != nil, loadedPaths == paths, isWarmedUp {
            return false
        }
        initWaiters = [:]
        return true
    }

    private func releaseInitWaiters() {
        initWaiters?.values.forEach { $0.finish() }
        initWaiters = nil
    }

    private func scheduleIdleRelease() {
        activityToken &+= 1
        idleTask?.cancel()
        idleTask = nil
        guard session != nil, activeRequests == 0, let idleTimeout else { return }
        let expectedToken = activityToken
        idleTask = Task { [weak self] in
            do {
                try await Task.sleep(for: idleTimeout)
            } catch {
                return
            }
            await self?.releaseIfIdle(expectedToken: expectedToken)
        }
    }

    private func releaseIfIdle(expectedToken: UInt64) {
        guard expectedToken == activityToken, activeRequests == 0, session != nil else { return }
        releaseSession()
    }

    private static func warmupSample() throws(AppError) -> CGImage {
        if let url = Bundle.module.url(forResource: "VisionPreparation", withExtension: "png"),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: 160, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw .recognition(.imageUnreadable)
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 48))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 16, y: 14, width: 24, height: 20))
        guard let fallback = ctx.makeImage() else { throw .recognition(.imageUnreadable) }
        return fallback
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
        let batchSize = recBatchSize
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
        if let session, loadedPaths == paths, let handle = session.handle {
            return handle
        }
        if case .test(let hooks) = backend {
            if session == nil || loadedPaths != paths {
                session = nil
                loadedPaths = nil
                isWarmedUp = false
                try hooks.onCreate(paths, Int32(intraThreads))
                session = ONNXSessionBox(onDestroy: hooks.onDestroy)
                loadedPaths = paths
                sessionCreateCount += 1
            }
            // Placeholder pointer is never dereferenced in `.test` mode.
            return OpaquePointer(bitPattern: 1)!
        }
        self.session = nil
        self.loadedPaths = nil
        self.isWarmedUp = false
        var loadErrPtr: UnsafeMutablePointer<CChar>?
        let loadStatus = connx_ocr_load_runtime(paths.runtimeLibraryPath, &loadErrPtr)
        defer { if let loadErrPtr { connx_ocr_free_string(loadErrPtr) } }
        guard loadStatus == 0 else {
            let msg = loadErrPtr.map { String(cString: $0) } ?? "failed to load ONNX Runtime"
            throw .engine(.invalidResponse(.paddleLocal, detail: msg))
        }
        var errPtr: UnsafeMutablePointer<CChar>?
        let threads = Int32(intraThreads)
        let created = connx_ocr_create(paths.detModelPath, paths.recModelPath, paths.keysPath, threads, &errPtr)
        defer { if let errPtr { connx_ocr_free_string(errPtr) } }
        guard let created else {
            let msg = errPtr.map { String(cString: $0) } ?? "failed to initialize ONNX Runtime"
            throw .engine(.invalidResponse(.paddleLocal, detail: msg))
        }
        self.session = ONNXSessionBox(created)
        self.loadedPaths = paths
        self.sessionCreateCount += 1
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
        let err = vImageScale_ARGB8888(&scaleSrc, &dstBuf, nil, vImage_Flags(kvImageNoFlags))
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
