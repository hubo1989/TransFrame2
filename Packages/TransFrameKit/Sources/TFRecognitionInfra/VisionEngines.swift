import CoreGraphics
import Foundation
import ImageIO
import os
import TFDomain
import TFNetworkInfra
@preconcurrency import Vision

// MARK: - Vision text recognition (OCR-01, OCR-02, N-17)

struct VisionTextEngine: RecognitionEngine {
    let descriptor: EngineDescriptor
    var preparation = VisionTextPreparation()

    func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
        let lines = try await preparation.recognize { () throws(AppError) in
            try await VisionOCR.lines(in: image.cgImage, hints: hints)
        }
        let observations = lines.map { line in
            RawObservation(
                text: line.text, box: line.box, quad: line.quad, confidence: line.confidence,
                style: SegmentStyleHint(fontSize: line.box.height * 0.82)
            )
        }
        return RawRecognition(observations: observations, languages: hints, sent: .nothing)
    }
}

enum VisionOCR {
    struct Line {
        let text: String
        let box: FrameRect
        let quad: [CGPoint]
        let confidence: Double
        let findings: [SensitiveFinding]
    }

    /// How long a failed request waits before its second attempt.
    static let retryDelay = Duration.milliseconds(200)

    /// Runs `work` once more after a transient Vision failure. Cancellation is never retried.
    static func withRetry<Value>(_ work: () async throws -> Value) async throws -> Value {
        var attempts = 0
        while true {
            do {
                return try await work()
            } catch {
                attempts += 1
                // The failure seen was a text model that failed to compile while another one was being loaded.
                // The second attempt waits for that load to settle instead of meeting it again.
                if attempts == 2 || Task.isCancelled || error is CancellationError { throw error }
                do {
                    try await Task.sleep(for: retryDelay)
                } catch {
                    throw AppError.cancelled
                }
            }
        }
    }

    private static let cachedSupportedLanguages: [String] = {
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        probe.usesLanguageCorrection = true
        return (try? probe.supportedRecognitionLanguages()) ?? []
    }()

    static func makeRequest(hints: [LanguageCode]) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if hints.isEmpty {
            request.automaticallyDetectsLanguage = true
            return request
        }
        let supported = cachedSupportedLanguages
        let wanted = hints.map(\.bcp47).compactMap { hint in
            supported.first { $0.lowercased().hasPrefix(hint.lowercased()) || hint.lowercased().hasPrefix($0.lowercased()) }
        }
        if wanted.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = wanted
        }
        return request
    }

    /// Accurate recognition with language correction; cancelling the task cancels the Vision request.
    static func lines(in image: CGImage, hints: [LanguageCode], detectSensitive: Bool = false) async throws(AppError) -> [Line] {
        let width = Double(image.width), height = Double(image.height)
        do {
            // A fresh request per attempt: one that failed to compile its compute pipeline cannot be reused.
            let observations: [VNRecognizedTextObservation] = try await withRetry {
                let request = makeRequest(hints: hints)
                return try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    try handler.perform([request])
                    try Task.checkCancellation()
                    return request.results ?? []
                } onCancel: {
                    request.cancel()
                }
            }
            return observations.compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let b = observation.boundingBox
                let box = VisionGeometry.frameRect(b, width: width, height: height)
                let quad = [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft].map {
                    VisionGeometry.framePoint($0, width: width, height: height)
                }
                let findings: [SensitiveFinding] = detectSensitive ? SensitiveTextClassifier.matches(in: candidate.string).map { match in
                    let rect = (try? candidate.boundingBox(for: match.range))?.boundingBox
                    let mask = rect.map {
                        VisionGeometry.frameRect($0, width: width, height: height)
                    } ?? box
                    let padded = FrameRect(mask.raw.insetBy(dx: -2, dy: -2).integral)
                    return SensitiveFinding(category: match.category, box: padded, confidence: match.confidence)
                } : []
                return Line(text: candidate.string, box: box, quad: quad, confidence: Double(candidate.confidence), findings: findings)
            }
        } catch is CancellationError {
            throw .cancelled
        } catch {
            if Task.isCancelled { throw .cancelled }
            throw .recognition(.imageUnreadable)
        }
    }
}

// MARK: - Structured document recognition, macOS 26+ (AI-01, ADR-0007)

struct VisionDocumentEngine: RecognitionEngine {
    let descriptor: EngineDescriptor

    func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
        guard #available(macOS 26.0, *) else { throw .engine(.unavailableOnThisOS(descriptor.id, minimum: OSVersion(26))) }
        return try await DocumentRecognizer.recognize(image, hints: hints, engine: descriptor.id)
    }
}

@available(macOS 26.0, *)
enum DocumentRecognizer {
    static func recognize(_ image: PixelImage, hints: [LanguageCode], engine: EngineID) async throws(AppError) -> RawRecognition {
        let width = Double(image.cgImage.width), height = Double(image.cgImage.height)
        func rect(_ region: NormalizedRect) -> FrameRect {
            let b = region.cgRect
            return VisionGeometry.frameRect(b, width: width, height: height)
        }
        do {
            let documents = try await VisionOCR.withRetry {
                // A fresh request per attempt: one that failed to compile its model cannot be reused.
                var request = RecognizeDocumentsRequest()
                if !hints.isEmpty { request.textRecognitionOptions.recognitionLanguages = hints.map { Locale.Language(identifier: $0.bcp47) } }
                return try await request.perform(on: image.cgImage)
            }
            var observations: [RawObservation] = []
            var blocks: [RawBlock] = []
            for observation in documents {
                let document = observation.document
                for table in document.tables {
                    let tableIndex = blocks.count
                    let rows = table.rows.count
                    let columns = table.rows.map(\.count).max() ?? 0
                    blocks.append(RawBlock(kind: .table(rows: rows, columns: columns), box: rect(table.boundingRegion.boundingBox)))
                    for (r, row) in table.rows.enumerated() {
                        for (c, cell) in row.enumerated() {
                            let text = cell.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { continue }
                            let ref = TableCellRef(
                                table: BlockID(), row: r, column: c, rowSpan: cell.rowRange.count, columnSpan: cell.columnRange.count,
                                isHeader: r == 0)
                            observations.append(
                                RawObservation(
                                    text: text, box: rect(cell.content.boundingRegion.boundingBox), kind: .tableCell(ref), blockIndex: tableIndex))
                        }
                    }
                }
                for list in document.lists {
                    let listIndex = blocks.count
                    blocks.append(RawBlock(kind: .list(ordered: false), box: rect(list.boundingRegion.boundingBox)))
                    for item in list.items {
                        observations.append(RawObservation(
                            text: item.itemString, box: rect(item.content.boundingRegion.boundingBox),
                            kind: .listItem(level: 1, marker: item.markerString), blockIndex: listIndex
                        ))
                    }
                }
                let covered = observations.map(\.box)
                for paragraph in document.paragraphs {
                    let box = rect(paragraph.boundingRegion.boundingBox)
                    guard !covered.contains(where: { $0.intersection(box).map { $0.area > box.area * 0.6 } ?? false }) else { continue }
                    let index = blocks.count
                    blocks.append(RawBlock(kind: .paragraph, box: box))
                    observations.append(RawObservation(text: paragraph.transcript, box: box, blockIndex: index, style: SegmentStyleHint(fontSize: nil)))
                }
            }
            return RawRecognition(observations: observations, blocks: blocks, languages: hints, sent: .nothing)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            if Task.isCancelled { throw .cancelled }
            throw .recognition(.imageUnreadable)
        }
    }
}

// MARK: - Barcodes / QR (AI-02)

public struct VisionCodeDetector: CodeDetecting {
    public init() {}
    public func codes(in image: PixelImage) async -> [DetectedCode] {
        let cgImage = image.cgImage
        // A fresh request per attempt: one that failed to compile its model cannot be reused.
        let observations: [VNBarcodeObservation] = (try? await VisionOCR.withRetry {
            let request = VNDetectBarcodesRequest()
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
                return request.results ?? []
            } onCancel: {
                request.cancel()
            }
        }) ?? []
        let w = Double(cgImage.width), h = Double(cgImage.height)
        return observations.compactMap { observation in
            guard let payload = observation.payloadStringValue else { return nil }
            let b = observation.boundingBox
            return DetectedCode(payload: payload, box: VisionGeometry.frameRect(b, width: w, height: h))
        }
    }
}

// MARK: - On-device face detection (L2 privacy guard / smart mosaic)

enum VisionFaceDetector {
    static func faces(in image: CGImage) async throws(AppError) -> [SensitiveFinding] {
        let width = Double(image.width), height = Double(image.height)
        do {
            let observations: [VNFaceObservation] = try await VisionOCR.withRetry {
                let request = VNDetectFaceRectanglesRequest()
                return try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                    try Task.checkCancellation()
                    return request.results ?? []
                } onCancel: {
                    request.cancel()
                }
            }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            return observations.compactMap { observation in
                let raw = VisionGeometry.frameRect(observation.boundingBox, width: width, height: height).raw
                let padX = max(raw.width * 0.08, 4)
                let padY = max(raw.height * 0.10, 4)
                let padded = raw.insetBy(dx: -padX, dy: -padY).integral.intersection(bounds)
                guard !padded.isNull, padded.width >= 1, padded.height >= 1 else { return nil }
                return SensitiveFinding(category: .face, box: FrameRect(padded), confidence: Double(observation.confidence))
            }
        } catch is CancellationError {
            throw .cancelled
        } catch {
            if Task.isCancelled { throw .cancelled }
            throw .recognition(.imageUnreadable)
        }
    }
}

// MARK: - Privacy guard detector (ADR-0010 §4): Vision OCR + local rules + optional face detection

public struct LocalSensitiveContentDetector: SensitiveContentDetecting {
    private let preparation: VisionTextPreparation
    public init(preparation: VisionTextPreparation = VisionTextPreparation()) { self.preparation = preparation }

    public func detect(in image: PixelImage) async throws(AppError) -> [SensitiveFinding] {
        try await detectText(in: image)
    }

    public func detect(in image: PixelImage, options: SensitiveDetectionOptions) async throws(AppError) -> [SensitiveFinding] {
        guard !options.categories.isEmpty else { return [] }
        var findings: [SensitiveFinding] = []
        let needsText = options.categories.contains { $0 != .face }
        if needsText {
            findings += try await detectText(in: image)
        }
        if options.includeFaces {
            findings += try await VisionFaceDetector.faces(in: image.cgImage)
        }
        return findings
    }

    private func detectText(in image: PixelImage) async throws(AppError) -> [SensitiveFinding] {
        let lines = try await preparation.recognize { () throws(AppError) in
            try await VisionOCR.lines(in: image.cgImage, hints: [], detectSensitive: true)
        }
        let ordered = lines.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
        let text = ordered.map(\.text).joined(separator: "\n")
        let keyBlocks = SensitiveTextClassifier.matches(in: text)
            .filter { $0.category == .privateKey && text[$0.range].contains("\n") }
            .map { NSRange($0.range, in: text) }
        var offset = 0
        return ordered.flatMap { line -> [SensitiveFinding] in
            let range = NSRange(location: offset, length: line.text.utf16.count)
            offset += range.length + 1
            if keyBlocks.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                return [SensitiveFinding(category: .privateKey, box: FrameRect(line.box.raw.insetBy(dx: -2, dy: -2).integral), confidence: 0.99)]
            }
            return line.findings
        }
    }
}

// MARK: - Content blocks for smart selection (AI-03): local text-line clustering

public struct LocalContentBlockDetector: ContentBlockDetecting {
    public init() {}

    public func blocks(in frame: CapturedFrame) async throws(AppError) -> [SelectionCandidate] {
        // Window snapping consumes geometry only. Decoding every word here competes with the user's selected-region OCR.
        let image = frame.image.cgImage
        let boxes: [CGRect]
        do {
            boxes = try await VisionOCR.withRetry {
                // A fresh request per attempt: one that failed to compile its model cannot be reused.
                let request = VNDetectTextRectanglesRequest()
                return try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    try Task.checkCancellation()
                    return (request.results ?? []).map {
                        VisionGeometry.frameRect($0.boundingBox, width: Double(image.width), height: Double(image.height)).raw
                    }
                } onCancel: {
                    request.cancel()
                }
            }
        } catch {
            throw Task.isCancelled ? .cancelled : .recognition(.imageUnreadable)
        }
        let clusters = TextClustering.cluster(boxes)
        let scale = frame.pixelScale
        return clusters.compactMap { cluster in
            guard cluster.rect.width > 24, cluster.rect.height > 12 else { return nil }
            let padded = cluster.rect.insetBy(dx: -6 * scale, dy: -4 * scale)
            let quartz = QuartzRect(
                x: frame.display.frame.minX + padded.minX / scale, y: frame.display.frame.minY + padded.minY / scale,
                width: padded.width / scale, height: padded.height / scale
            )
            let score = min(1, 0.4 + Double(cluster.count) * 0.08)
            return SelectionCandidate(kind: .paragraph, rect: quartz, score: score)
        }
    }
}

enum TextClustering {
    struct Cluster {
        var rect: CGRect
        var count: Int
    }

    /// Union of line boxes whose vertical gap is under one line height and that overlap horizontally.
    static func cluster(_ boxes: [CGRect]) -> [Cluster] {
        var clusters: [Cluster] = []
        for box in boxes.sorted(by: { $0.minY < $1.minY }) {
            let gap = box.height * 0.9
            if let index = clusters.firstIndex(where: { c in
                c.rect.insetBy(dx: -box.height, dy: -gap).intersects(box)
            }) {
                clusters[index].rect = clusters[index].rect.union(box)
                clusters[index].count += 1
            } else {
                clusters.append(Cluster(rect: box, count: 1))
            }
        }
        return clusters
    }
}

extension Double {
    func clamped(_ low: Double, _ high: Double) -> Double { Swift.min(Swift.max(self, low), high) }
}

/// JPEG for vision models, longest edge capped.
enum UploadImage {
    static func jpeg(_ image: CGImage, maxEdge: Int = 2000, quality: Double = 0.85) -> Data? {
        let longest = max(image.width, image.height)
        let factor = longest > maxEdge ? Double(maxEdge) / Double(longest) : 1
        let w = max(Int(Double(image.width) * factor), 1), h = max(Int(Double(image.height) * factor), 1)
        guard
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// Vision's normalized, bottom-left coordinates → top-left frame pixels, in explicit Double math
/// (mixed CGFloat/Double operators are ambiguous on the Swift 6.2 compile floor).
enum VisionGeometry {
    static func frameRect(_ normalized: CGRect, width: Double, height: Double) -> FrameRect {
        let x = Double(normalized.minX), maxY = Double(normalized.maxY), w = Double(normalized.width), h = Double(normalized.height)
        return FrameRect(x: x * width, y: (1 - maxY) * height, width: w * width, height: h * height)
    }

    static func framePoint(_ normalized: CGPoint, width: Double, height: Double) -> CGPoint {
        CGPoint(x: Double(normalized.x) * width, y: (1 - Double(normalized.y)) * height)
    }
}
