import CoreGraphics
import Foundation
import TFDomain

private enum ScrollCaptureIngestResult {
    case unchanged
    case aligned
    case needsAdjustment
}

/// Scrolling capture (N-09): samples the rect, appends only newly scrolled rows found by overlap search, stops at 20 000 px.
public actor ScrollCaptureService: ScrollCaptureWorkflow {
    public static let maxHeight = 20_000
    private static let pollInterval: Duration = .milliseconds(50)

    private let capturer: any ScrollCapturing
    private let sessions: DocumentSessionStore
    private var runID: UUID?
    private var loop: Task<Void, Never>?
    private var lastProfile: StripProfile?
    private var strips: [CGImage] = []
    private var offsets: [Int] = []
    private var bodyHeight = 0
    private var footerStrip: CGImage?
    private var scale = 1.0
    private var width = 0
    private var lastReportedHeight = 0
    private var lastAlignment = ScrollCaptureAlignment.waiting

    private var totalHeight: Int { bodyHeight + (footerStrip?.height ?? 0) }

    public init(capturer: any ScrollCapturing, sessions: DocumentSessionStore) {
        self.capturer = capturer
        self.sessions = sessions
    }

    public func begin(_ rect: QuartzRect, excluding: Set<WindowID>) async throws(AppError) -> AsyncStream<ScrollCaptureEvent> {
        guard !Task.isCancelled else { throw .cancelled }
        cancelRun()
        let id = UUID()
        runID = id
        let first: PixelImage
        do {
            first = try await capturer.captureStrip(rect, excluding: excluding)
        } catch {
            if runID == id { cancelRun() }
            throw error
        }
        guard runID == id else { throw .cancelled }
        if Task.isCancelled {
            cancelRun()
            throw .cancelled
        }
        let original = first.cgImage
        let initial = if original.height > Self.maxHeight {
            original.cropping(to: CGRect(x: 0, y: 0, width: original.width, height: Self.maxHeight))
        } else { original }
        guard let initial else { cancelRun(); throw .render(.contextUnavailable) }
        scale = first.scale
        width = initial.width
        appendBody(initial)
        lastProfile = StripProfile(image: initial, scale: scale)
        lastReportedHeight = totalHeight
        lastAlignment = .waiting
        let (stream, continuation) = AsyncStream<ScrollCaptureEvent>.makeStream()
        continuation.yield(.progress(height: totalHeight))
        continuation.yield(.alignment(.waiting))
        loop = Task { [capturer] in
            while self.runID == id, !Task.isCancelled, self.totalHeight < Self.maxHeight {
                do { try await Task.sleep(for: Self.pollInterval) } catch { break }
                guard self.runID == id, !Task.isCancelled else { break }
                guard let strip = try? await capturer.captureStrip(rect, excluding: excluding) else { continue }
                guard self.runID == id, !Task.isCancelled else { break }
                switch self.ingest(strip.cgImage) {
                case .unchanged:
                    break
                case .needsAdjustment:
                    if self.lastAlignment != .needsAdjustment {
                        self.lastAlignment = .needsAdjustment
                        continuation.yield(.alignment(.needsAdjustment))
                    }
                case .aligned:
                    if self.lastAlignment != .aligned {
                        self.lastAlignment = .aligned
                        continuation.yield(.alignment(.aligned))
                    }
                    if self.totalHeight != self.lastReportedHeight {
                        self.lastReportedHeight = self.totalHeight
                        continuation.yield(.progress(height: self.totalHeight))
                    }
                }
            }
            if self.runID == id, self.totalHeight >= Self.maxHeight { continuation.yield(.reachedLimit) }
            continuation.finish()
        }
        continuation.onTermination = { [weak self] reason in
            Task { await self?.endStream(for: id, reason: reason) }
        }
        return stream
    }

    private func endStream(for id: UUID, reason: AsyncStream<ScrollCaptureEvent>.Continuation.Termination) {
        guard runID == id else { return }
        switch reason {
        case .cancelled: cancelRun()
        case .finished: stopLoop(for: id)
        @unknown default: cancelRun()
        }
    }

    private func stopLoop(for id: UUID) {
        guard runID == id else { return }
        loop?.cancel()
        loop = nil
    }

    private func cancelRun() {
        if let runID { stopLoop(for: runID) }
        runID = nil
        reset()
    }

    /// Finds how far the new strip scrolled relative to the last one using tolerant luma row profiles; appends new rows only.
    private func ingest(_ strip: CGImage) -> ScrollCaptureIngestResult {
        guard strip.width == width, let previous = lastProfile,
              let current = StripProfile(image: strip, scale: scale),
              current.height == previous.height else { return .needsAdjustment }
        guard let match = Self.matchScroll(previous: previous, current: current) else { return .needsAdjustment }
        guard match.shift > 0 else { return .unchanged }

        let newFooterHeight = strip.height - match.dynamicBottom
        if footerStrip == nil, newFooterHeight > 0 {
            trimTrailingBody(newFooterHeight)
        }
        let previousFooterHeight = footerStrip?.height ?? (newFooterHeight > 0 ? newFooterHeight : 0)
        let delta = match.shift + match.dynamicBottom - (strip.height - previousFooterHeight)
        let remaining = Self.maxHeight - bodyHeight - newFooterHeight
        let newRows = min(delta, remaining)

        var progressed = false
        if newRows > 0,
           let crop = strip.cropping(to: CGRect(x: 0, y: match.dynamicBottom - newRows, width: strip.width, height: newRows)) {
            appendBody(crop)
            progressed = true
        } else if delta < 0, remaining > 0 {
            let trim = min(-delta, bodyHeight)
            if trim > 0 {
                trimTrailingBody(trim)
                progressed = true
            }
        }
        guard progressed else { return .aligned }
        if newFooterHeight > 0 {
            footerStrip = strip.cropping(to: CGRect(x: 0, y: match.dynamicBottom, width: strip.width, height: newFooterHeight))
        } else {
            footerStrip = nil
        }
        lastProfile = current
        return .aligned
    }

    private func appendBody(_ image: CGImage) {
        strips.append(image)
        offsets.append(bodyHeight)
        bodyHeight += image.height
    }

    /// Trims `rowsToTrim` rows from the end of committed body strips when a fixed footer is first discovered.
    private func trimTrailingBody(_ rowsToTrim: Int) {
        var remaining = rowsToTrim
        while remaining > 0, let last = strips.popLast(), let offset = offsets.popLast() {
            if last.height <= remaining {
                remaining -= last.height
                bodyHeight = offset
            } else {
                let keptHeight = last.height - remaining
                if let cropped = last.cropping(to: CGRect(x: 0, y: 0, width: last.width, height: keptHeight)) {
                    strips.append(cropped)
                    offsets.append(offset)
                    bodyHeight = offset + keptHeight
                } else {
                    bodyHeight = offset
                }
                remaining = 0
            }
        }
    }

    /// Smallest shift s where the previous strip's rows [s...] equal the current strip's rows [0..<n-s] (≥ 85 % match).
    public static func scrollShift(previous: [UInt64], current: [UInt64]) -> Int? {
        let n = min(previous.count, current.count)
        guard n > 8 else { return nil }
        let minOverlap = max(n / 5, 8)
        for shift in 1...(n - minOverlap) {
            let overlap = n - shift
            var matches = 0
            for i in stride(from: 0, to: overlap, by: max(overlap / 64, 1)) where previous[i + shift] == current[i] { matches += 1 }
            let samples = (overlap + max(overlap / 64, 1) - 1) / max(overlap / 64, 1)
            if Double(matches) >= Double(samples) * 0.85 { return shift }
        }
        return nil
    }

    struct ScrollMatch: Equatable {
        let shift: Int
        let dynamicTop: Int
        let dynamicBottom: Int
    }

    /// Compact, noise-tolerant representation of a strip's interior rows (excluding macOS scrollbar & edge chrome).
    struct StripProfile {
        let height: Int
        let sampleCount: Int
        let samples: [UInt8]
        let informative: [Bool]

        init?(image: CGImage, scale: Double) {
            let width = image.width
            let height = image.height
            guard width > 0, height > 0,
                  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

            // Exclude right-edge macOS overlay scrollbar (~18 pt) and a thin left window border (~4 pt) when wide enough.
            let rightMargin = min(Int((18.0 * max(scale, 1.0)).rounded()), width / 6)
            let leftMargin = min(Int((4.0 * max(scale, 1.0)).rounded()), width / 16)
            let interiorStart = width - leftMargin - rightMargin >= 8 ? leftMargin : 0
            let interiorEnd = width - leftMargin - rightMargin >= 8 ? width - rightMargin : width
            let interiorWidth = max(interiorEnd - interiorStart, 1)
            let sampleCount = min(interiorWidth, 64)
            let columns: [Int] = (0..<sampleCount).map { idx in
                if sampleCount == 1 { return interiorStart }
                return interiorStart + (idx * (interiorWidth - 1)) / (sampleCount - 1)
            }

            var samples = [UInt8](repeating: 0, count: height * sampleCount)
            var horizontalDetail = [Bool](repeating: false, count: height)
            for row in 0..<height {
                let rowBase = row * width * 4
                let outBase = row * sampleCount
                var minLuma: UInt8 = 255
                var maxLuma: UInt8 = 0
                for colIdx in 0..<sampleCount {
                    let px = rowBase + columns[colIdx] * 4
                    let luma = UInt8((77 &* Int(data[px]) &+ 150 &* Int(data[px + 1]) &+ 29 &* Int(data[px + 2])) >> 8)
                    samples[outBase + colIdx] = luma
                    if luma < minLuma { minLuma = luma }
                    if luma > maxLuma { maxLuma = luma }
                }
                horizontalDetail[row] = (maxLuma &- minLuma) >= 8
            }

            // A row is informative if it has horizontal texture OR differs vertically from its immediate neighbor.
            var informative = horizontalDetail
            for row in 0..<height where !informative[row] {
                if row > 0, Self.rowMAD(samples, rowA: row, samples, rowB: row - 1, sampleCount: sampleCount) >= 2 {
                    informative[row] = true
                } else if row + 1 < height, Self.rowMAD(samples, rowA: row, samples, rowB: row + 1, sampleCount: sampleCount) >= 2 {
                    informative[row] = true
                }
            }

            self.height = height
            self.sampleCount = sampleCount
            self.samples = samples
            self.informative = informative
        }

        static func rowMAD(_ a: [UInt8], rowA: Int, _ b: [UInt8], rowB: Int, sampleCount: Int) -> Double {
            let baseA = rowA * sampleCount
            let baseB = rowB * sampleCount
            var sum = 0
            for idx in 0..<sampleCount {
                sum += abs(Int(a[baseA + idx]) - Int(b[baseB + idx]))
            }
            return Double(sum) / Double(sampleCount)
        }
    }

    static func matchScroll(previous: StripProfile, current: StripProfile) -> ScrollMatch? {
        let height = min(previous.height, current.height)
        guard height > 8, previous.sampleCount == current.sampleCount else { return nil }

        // 1. Check for no-scroll (stationary screen with minor cursor blink / hover noise).
        let zeroEval = evaluateShift(0, previous: previous, current: current, top: 0, bottom: height, maxSamples: 96)
        if zeroEval.matchRatio >= 0.96, zeroEval.meanMAD <= 2.5 { return nil }

        // 2. Detect textured static top/bottom chrome (sticky headers, fixed navbars, footers, input bars).
        let (dynamicTop, dynamicBottom) = detectDynamicBounds(previous: previous, current: current, height: height)
        let dynamicHeight = dynamicBottom - dynamicTop
        guard dynamicHeight >= max(height / 4, 12) else { return nil }

        let minOverlap = max(min(dynamicHeight / 10, 48), 8)
        let maxShift = dynamicHeight - minOverlap
        guard maxShift >= 1 else { return nil }

        // 3. Coarse-to-fine search over candidate downward shifts.
        let coarseStep = dynamicHeight > 200 ? 4 : (dynamicHeight > 80 ? 2 : 1)
        var topCandidates: [(shift: Int, mad: Double)] = []
        for shift in stride(from: 1, through: maxShift, by: coarseStep) {
            let eval = evaluateShift(shift, previous: previous, current: current, top: dynamicTop, bottom: dynamicBottom, maxSamples: 48)
            insertCandidate((shift, eval.rankScore), into: &topCandidates, limit: 6)
        }

        var refinedShifts = Set<Int>()
        for shift in 1...min(coarseStep, maxShift) { refinedShifts.insert(shift) }
        for candidate in topCandidates {
            let lo = max(1, candidate.shift - coarseStep)
            let hi = min(maxShift, candidate.shift + coarseStep)
            for shift in lo...hi { refinedShifts.insert(shift) }
        }

        var bestShift: Int?
        var bestEval: ShiftEvaluation?
        for shift in refinedShifts.sorted() {
            let eval = evaluateShift(shift, previous: previous, current: current, top: dynamicTop, bottom: dynamicBottom, maxSamples: 128)
            guard eval.isAcceptable else { continue }
            if let existing = bestEval {
                if eval.isBetter(than: existing) {
                    bestShift = shift
                    bestEval = eval
                }
            } else {
                bestShift = shift
                bestEval = eval
            }
        }

        guard let shift = bestShift else { return nil }
        return ScrollMatch(shift: shift, dynamicTop: dynamicTop, dynamicBottom: dynamicBottom)
    }

    private struct ShiftEvaluation {
        let meanMAD: Double
        let matchRatio: Double
        let informativeCount: Int
        let informativeMAD: Double
        let informativeMatchRatio: Double

        var rankScore: Double {
            informativeCount > 0 ? (informativeMAD * 0.7 + meanMAD * 0.3) : meanMAD + 100.0
        }

        var isAcceptable: Bool {
            guard informativeCount > 0 else { return false }
            return meanMAD <= 5.5
                && matchRatio >= 0.85
                && informativeMAD <= 8.0
                && informativeMatchRatio >= 0.80
        }

        func isBetter(than other: ShiftEvaluation) -> Bool {
            if abs(rankScore - other.rankScore) > 0.5 { return rankScore < other.rankScore }
            if abs(informativeMatchRatio - other.informativeMatchRatio) > 0.02 {
                return informativeMatchRatio > other.informativeMatchRatio
            }
            return false // Prefer smaller shift (larger overlap) on ties.
        }
    }

    private static func evaluateShift(
        _ shift: Int, previous: StripProfile, current: StripProfile, top: Int, bottom: Int, maxSamples: Int
    ) -> ShiftEvaluation {
        let overlap = bottom - top - shift
        guard overlap > 0 else {
            return ShiftEvaluation(meanMAD: 255, matchRatio: 0, informativeCount: 0, informativeMAD: 255, informativeMatchRatio: 0)
        }
        let step = max(overlap / maxSamples, 1)
        var totalMAD = 0.0
        var matches = 0
        var sampleCount = 0
        var infoCount = 0
        var infoMAD = 0.0
        var infoMatches = 0

        var idx = 0
        while idx < overlap {
            let prevRow = top + shift + idx
            let currRow = top + idx
            let mad = StripProfile.rowMAD(previous.samples, rowA: prevRow, current.samples, rowB: currRow, sampleCount: previous.sampleCount)
            totalMAD += mad
            if mad <= 6.0 { matches += 1 }
            sampleCount += 1
            if previous.informative[prevRow] || current.informative[currRow] {
                infoCount += 1
                infoMAD += mad
                if mad <= 8.0 { infoMatches += 1 }
            }
            idx += step
        }

        return ShiftEvaluation(
            meanMAD: totalMAD / Double(max(sampleCount, 1)),
            matchRatio: Double(matches) / Double(max(sampleCount, 1)),
            informativeCount: infoCount,
            informativeMAD: infoCount > 0 ? infoMAD / Double(infoCount) : 255.0,
            informativeMatchRatio: infoCount > 0 ? Double(infoMatches) / Double(infoCount) : 0.0
        )
    }

    private static func detectDynamicBounds(previous: StripProfile, current: StripProfile, height: Int) -> (Int, Int) {
        let maxBand = height / 2
        var rawTop = 0
        var topHasTexture = false
        while rawTop < maxBand {
            let mad = StripProfile.rowMAD(previous.samples, rowA: rawTop, current.samples, rowB: rawTop, sampleCount: previous.sampleCount)
            guard mad <= 4.0 else { break }
            if previous.informative[rawTop] { topHasTexture = true }
            rawTop += 1
        }
        let dynamicTop = topHasTexture ? rawTop : 0

        var rawBottom = 0
        var bottomHasTexture = false
        while rawBottom < maxBand, height - 1 - rawBottom > dynamicTop {
            let row = height - 1 - rawBottom
            let mad = StripProfile.rowMAD(previous.samples, rowA: row, current.samples, rowB: row, sampleCount: previous.sampleCount)
            guard mad <= 4.0 else { break }
            if previous.informative[row] { bottomHasTexture = true }
            rawBottom += 1
        }
        let dynamicBottom = bottomHasTexture ? (height - rawBottom) : height
        return (dynamicTop, dynamicBottom)
    }

    private static func insertCandidate(_ candidate: (shift: Int, mad: Double), into list: inout [(shift: Int, mad: Double)], limit: Int) {
        if list.count < limit {
            list.append(candidate)
            list.sort { $0.mad < $1.mad }
        } else if let worst = list.last, candidate.mad < worst.mad {
            list[list.count - 1] = candidate
            list.sort { $0.mad < $1.mad }
        }
    }

    public func finish() async throws(AppError) -> SessionID {
        if let runID { stopLoop(for: runID) }
        runID = nil
        let finalHeight = totalHeight
        guard !strips.isEmpty, width > 0, finalHeight > 0, let context = CGContext(
            data: nil, width: width, height: finalHeight, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw .capture(.timedOut) }
        for (strip, offset) in zip(strips, offsets) {
            context.draw(strip, in: CGRect(x: 0, y: finalHeight - offset - strip.height, width: strip.width, height: strip.height))
        }
        if let footer = footerStrip {
            context.draw(footer, in: CGRect(x: 0, y: 0, width: footer.width, height: footer.height))
        }
        guard let image = context.makeImage() else { throw .render(.contextUnavailable) }
        reset()
        return await sessions.create(importing: PixelImage(cgImage: image, scale: scale), name: "Scrolling Capture")
    }

    public func cancel() async { cancelRun() }

    private func reset() {
        lastProfile = nil
        strips = []
        offsets = []
        bodyHeight = 0
        footerStrip = nil
    }
}
