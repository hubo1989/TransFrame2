import CoreGraphics
import Foundation
import TFDomain

/// In-place bilingual layout (ADR-0006 "原位渲染"). Pure given the injected text measurer.
/// Order of attempts: paragraph block reflow (replace mode) → fit (normal / condensed) → wrap → shrink → fallback →
/// dense condensed shrink → truncated prefix → omit (only when too tiny for readable text).
public struct TranslationLayoutPlanner: Sendable {
    let measurer: any TextMeasuring

    public static let minimumScale = 0.6
    public static let minimumPoints = 9.0
    public static let backdropAlpha = 0.88
    public static let replaceHeightTolerance = 1.15
    public static let blockHeightTolerance = 1.08
    /// Replacing text never shrinks below 75 % of the original; beyond that it moves below the line instead.
    public static let replaceMinimumScale = 0.75
    /// Minimum box width relative to floor font size required before drawing a truncated prefix.
    private static let minimumTruncatedWidthFactor = 3.0

    public init(measurer: any TextMeasuring) {
        self.measurer = measurer
    }

    public func layout(
        analysis: AnalysisResult, translations: [BilingualSegment], mode: OverlayMode,
        offsetX: Double, offsetY: Double, canvas: CanvasRect, scale: Double
    ) -> [TranslationPlacement] {
        let byID = Dictionary(translations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let boxes = analysis.segments.map { CanvasRect($0.box.raw.offsetBy(dx: offsetX, dy: offsetY)) }
        let indexByID = Dictionary(uniqueKeysWithValues: analysis.segments.enumerated().map { ($0.element.id, $0.offset) })

        var placements: [TranslationPlacement] = []
        var consumedIndices: Set<Int> = []

        // P1: Paragraph-level block reflow in replaceOriginal mode merges multi-line paragraphs into one region.
        if mode == .replaceOriginal {
            for block in analysis.blocks {
                guard let group = reflowEligibleGroup(
                    for: block, analysis: analysis, byID: byID, indexByID: indexByID, boxes: boxes
                ) else { continue }
                let placement = reflowParagraph(
                    group: group, boxes: boxes, canvas: canvas, scale: scale
                )
                placements.append(placement)
                consumedIndices.formUnion(group.indices)
            }
        }

        for (index, segment) in analysis.segments.enumerated() where !consumedIndices.contains(index) {
            guard segment.translatability.isTranslatable,
                  let bilingual = byID[segment.id], bilingual.status == .translated,
                  let text = bilingual.translated?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { continue }
            let box = boxes[index]
            let estimate = estimatedFontSize(segment, scale: scale)
            let floor = max(estimate * Self.minimumScale, Self.minimumPoints * scale)
            let background = segment.style?.background
            let foreground = textColor(for: segment, background: background)
            let rtl = bilingual.to.isRightToLeft
            let alignment: RenderTextAlignment = rtl ? .trailing : (segment.style?.alignment ?? .leading)
            let monospaced = segment.style?.monospaced ?? false
            let context = PlacementContext(
                segment: segment, text: text, box: box, index: index, boxes: boxes, canvas: canvas, scale: scale, estimate: estimate,
                floor: floor, background: background, foreground: foreground, alignment: alignment, rtl: rtl, monospaced: monospaced
            )
            // Overflow (SPEC "译文过长"): primary → fallback → dense condensed shrink → truncated → omitted.
            let primary = mode == .replaceOriginal ? replacing(context) : below(context)
            if primary.fit != .omitted {
                placements.append(primary)
                continue
            }
            let fallback = mode == .replaceOriginal ? below(context) : replacing(context)
            if fallback.fit != .omitted {
                placements.append(fallback)
                continue
            }
            let dense = denseRescue(context)
            placements.append(dense.fit != .omitted ? dense : primary)
        }
        return placements
    }

    struct PlacementContext {
        let segment: TextSegment
        let text: String
        let box: CanvasRect
        let index: Int
        let boxes: [CanvasRect]
        let canvas: CanvasRect
        let scale: Double
        let estimate: Double
        let floor: Double
        let background: RGBA?
        let foreground: RGBA
        let alignment: RenderTextAlignment
        let rtl: Bool
        let monospaced: Bool
    }

    private struct ReflowGroup {
        let segments: [TextSegment]
        let texts: [String]
        let indices: [Int]
        let unionBox: CanvasRect
        let rtl: Bool
    }

    private func reflowEligibleGroup(
        for block: ContentBlock,
        analysis: AnalysisResult,
        byID: [SegmentID: BilingualSegment],
        indexByID: [SegmentID: Int],
        boxes: [CanvasRect]
    ) -> ReflowGroup? {
        guard block.kind == .paragraph else { return nil }
        var segments: [TextSegment] = []
        var texts: [String] = []
        var indices: [Int] = []
        var expectedRTL: Bool?

        for child in block.children {
            guard case .segment(let id) = child, let index = indexByID[id] else { return nil }
            let segment = analysis.segments[index]
            guard segment.kind == .text,
                  segment.translatability.isTranslatable,
                  segment.style?.monospaced != true,
                  let bilingual = byID[id],
                  bilingual.status == .translated,
                  let text = bilingual.translated?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty
            else { return nil }
            if let expectedRTL, expectedRTL != bilingual.to.isRightToLeft { return nil }
            expectedRTL = bilingual.to.isRightToLeft
            segments.append(segment)
            texts.append(text)
            indices.append(index)
        }
        guard segments.count >= 2 else { return nil }

        let indexSet = Set(indices)
        let unionBox = indices.dropFirst().reduce(boxes[indices[0]]) { $0.union(boxes[$1]) }
        // Do not reflow across an unrelated segment that overlaps the paragraph's bounding box.
        for (other, candidate) in boxes.enumerated() where !indexSet.contains(other) {
            if candidate.raw.intersects(unionBox.raw) { return nil }
        }
        return ReflowGroup(segments: segments, texts: texts, indices: indices, unionBox: unionBox, rtl: expectedRTL ?? false)
    }

    private func reflowParagraph(
        group: ReflowGroup, boxes: [CanvasRect], canvas: CanvasRect, scale: Double
    ) -> TranslationPlacement {
        let joined = group.texts.dropFirst().reduce(group.texts[0]) { RecognitionNormalizer.joinFragments($0, $1) }
        let estimates = group.segments.map { estimatedFontSize($0, scale: scale) }.sorted()
        let estimate = estimates[estimates.count / 2]
        let floor = max(estimate * Self.replaceMinimumScale, Self.minimumPoints * scale)
        let first = group.segments[0]
        let background = first.style?.background
        let foreground = textColor(for: first, background: background)
        let alignment: RenderTextAlignment = group.rtl ? .trailing : (first.style?.alignment ?? .leading)
        let backdrop: Backdrop = background.map { .sampled($0.withAlpha(1)) } ?? .fill(RGBA.white.withAlpha(Self.backdropAlpha))
        let cover = coverFrame(for: group.unionBox, excluding: Set(group.indices), boxes: boxes, scale: scale)
        let coveredIDs = group.segments.map(\.id)

        let decision = fit(
            joined, in: group.unionBox, estimate: estimate, floor: floor, allowGrowDown: false,
            monospaced: false, allowCondensedShrink: true, heightTolerance: Self.blockHeightTolerance, centred: true
        )
        if decision.fit != .omitted {
            return TranslationPlacement(
                segment: first.id, text: joined, frame: decision.frame ?? group.unionBox, fontSize: decision.fontSize,
                color: foreground, backdrop: backdrop, backdropFrame: cover, alignment: alignment,
                fit: decision.fit, isRightToLeft: group.rtl, monospaced: false, condensed: decision.condensed,
                coveredSegments: coveredIDs
            )
        }
        if let truncatedText = truncatedText(
            joined, in: group.unionBox, fontSize: floor, monospaced: false, condensed: true,
            heightTolerance: Self.blockHeightTolerance
        ) {
            let metrics = measurer.measure(truncatedText, fontSize: floor, maxWidth: group.unionBox.width, monospaced: false, condensed: true)
            let rect = frame(in: group.unionBox, height: min(metrics.height, group.unionBox.height), centred: true)
            return TranslationPlacement(
                segment: first.id, text: truncatedText, frame: rect, fontSize: floor,
                color: foreground, backdrop: backdrop, backdropFrame: cover, alignment: alignment,
                fit: .truncated, isRightToLeft: group.rtl, monospaced: false, condensed: true,
                coveredSegments: coveredIDs
            )
        }
        return TranslationPlacement(
            segment: first.id, text: joined, frame: group.unionBox, fontSize: floor,
            color: foreground, backdrop: backdrop, backdropFrame: nil, alignment: alignment,
            fit: .omitted, isRightToLeft: group.rtl, monospaced: false, condensed: true,
            coveredSegments: coveredIDs
        )
    }

    /// Text in the space under the original line, up to the next line or the canvas edge.
    func below(_ c: PlacementContext) -> TranslationPlacement {
        let gap = max(2 * c.scale, 1)
        let top = c.box.maxY + gap
        let limit = nextObstacleTop(below: c.box, index: c.index, boxes: c.boxes, canvasBottom: c.canvas.maxY)
        let width = min(max(c.box.width, c.estimate * 4), max(c.canvas.maxX - c.box.minX, c.box.width))
        let available = CanvasRect(x: c.box.minX, y: top, width: width, height: max(limit - top, 0))
        let decision = fit(c.text, in: available, estimate: c.estimate, floor: c.floor, allowGrowDown: true, monospaced: c.monospaced)
        let backdropColor = (c.background ?? .white).withAlpha(c.background == nil ? Self.backdropAlpha : 1)
        return TranslationPlacement(
            segment: c.segment.id, text: c.text, frame: decision.frame ?? available, fontSize: decision.fontSize, color: c.foreground,
            backdrop: .fill(backdropColor), backdropFrame: decision.frame?.insetBy(dx: -2 * c.scale, dy: -1 * c.scale),
            alignment: c.alignment, fit: decision.fit, isRightToLeft: c.rtl, monospaced: c.monospaced, condensed: decision.condensed
        )
    }

    /// The translation takes the original's place: same background (opaque when sampled), vertically centred, and a single line
    /// may use the box's leading (15 %) so it keeps the original size instead of shrinking.
    func replacing(_ c: PlacementContext, allowCondensedShrink: Bool = false) -> TranslationPlacement {
        let floor = max(c.floor, c.estimate * Self.replaceMinimumScale)
        let decision = fit(
            c.text, in: c.box, estimate: c.estimate, floor: floor, allowGrowDown: false, monospaced: c.monospaced,
            allowCondensedShrink: allowCondensedShrink, heightTolerance: Self.replaceHeightTolerance, centred: true
        )
        let backdrop: Backdrop = c.background.map { .sampled($0.withAlpha(1)) } ?? .fill(RGBA.white.withAlpha(Self.backdropAlpha))
        return TranslationPlacement(
            segment: c.segment.id, text: c.text, frame: decision.frame ?? c.box, fontSize: decision.fontSize, color: c.foreground,
            backdrop: backdrop,
            backdropFrame: decision.fit == .omitted ? nil : coverFrame(for: c.box, index: c.index, boxes: c.boxes, scale: c.scale),
            alignment: c.alignment, fit: decision.fit, isRightToLeft: c.rtl, monospaced: c.monospaced, condensed: decision.condensed
        )
    }

    /// Dense fallback when both primary and secondary placements overflow: try condensed shrinking, then readable truncation.
    private func denseRescue(_ c: PlacementContext) -> TranslationPlacement {
        if !c.monospaced {
            let condensed = replacing(c, allowCondensedShrink: true)
            if condensed.fit != .omitted { return condensed }
        }
        let floor = max(c.floor, c.estimate * Self.replaceMinimumScale)
        let useCondensed = !c.monospaced
        let backdrop: Backdrop = c.background.map { .sampled($0.withAlpha(1)) } ?? .fill(RGBA.white.withAlpha(Self.backdropAlpha))
        if let text = truncatedText(
            c.text, in: c.box, fontSize: floor, monospaced: c.monospaced, condensed: useCondensed,
            heightTolerance: Self.replaceHeightTolerance
        ) {
            let metrics = measurer.measure(text, fontSize: floor, maxWidth: c.box.width, monospaced: c.monospaced, condensed: useCondensed)
            let rect = frame(in: c.box, height: metrics.height, centred: true)
            return TranslationPlacement(
                segment: c.segment.id, text: text, frame: rect, fontSize: floor, color: c.foreground,
                backdrop: backdrop, backdropFrame: coverFrame(for: c.box, index: c.index, boxes: c.boxes, scale: c.scale),
                alignment: c.alignment, fit: .truncated, isRightToLeft: c.rtl, monospaced: c.monospaced, condensed: useCondensed
            )
        }
        return TranslationPlacement(
            segment: c.segment.id, text: c.text, frame: c.box, fontSize: floor, color: c.foreground,
            backdrop: backdrop, backdropFrame: nil, alignment: c.alignment,
            fit: .omitted, isRightToLeft: c.rtl, monospaced: c.monospaced, condensed: useCondensed
        )
    }

    struct Decision {
        let frame: CanvasRect?
        let fontSize: Double
        let fit: FitDecision
        let condensed: Bool
    }

    func fit(
        _ text: String, in area: CanvasRect, estimate: Double, floor: Double, allowGrowDown: Bool, monospaced: Bool = false,
        allowCondensedShrink: Bool = false, heightTolerance: Double = 1, centred: Bool = false
    ) -> Decision {
        guard area.width > 1, area.height > 1 else {
            return Decision(frame: nil, fontSize: estimate, fit: .omitted, condensed: false)
        }
        func measure(_ size: Double, _ width: Double, _ condensed: Bool) -> TextMetrics {
            measurer.measure(text, fontSize: size, maxWidth: width, monospaced: monospaced, condensed: condensed)
        }
        let single = measure(estimate, .greatestFiniteMagnitude, false)
        if single.width <= area.width, single.height <= area.height * heightTolerance {
            return Decision(frame: frame(in: area, height: single.height, centred: centred), fontSize: estimate, fit: .fits, condensed: false)
        }
        if !monospaced {
            let singleCondensed = measure(estimate, .greatestFiniteMagnitude, true)
            if singleCondensed.width <= area.width, singleCondensed.height <= area.height * heightTolerance {
                return Decision(frame: frame(in: area, height: singleCondensed.height, centred: centred), fontSize: estimate, fit: .fits, condensed: true)
            }
        }
        let wrapped = measure(estimate, area.width, false)
        if wrapped.height <= area.height * (wrapped.lineCount == 1 ? heightTolerance : 1), wrapped.width <= area.width + 0.5 {
            return Decision(frame: frame(in: area, height: wrapped.height, centred: centred), fontSize: estimate, fit: .wrapped, condensed: false)
        }
        if !monospaced {
            let wrappedCondensed = measure(estimate, area.width, true)
            if wrappedCondensed.height <= area.height * (wrappedCondensed.lineCount == 1 ? heightTolerance : 1),
               wrappedCondensed.width <= area.width + 0.5 {
                return Decision(
                    frame: frame(in: area, height: wrappedCondensed.height, centred: centred),
                    fontSize: estimate, fit: .wrapped, condensed: true
                )
            }
        }
        var size = estimate
        while size - 0.5 >= floor {
            size -= 0.5
            let metrics = measure(size, area.width, false)
            let tolerance = metrics.lineCount == 1 ? heightTolerance : 1
            if metrics.height <= area.height * tolerance, metrics.width <= area.width + 0.5 {
                return Decision(frame: frame(in: area, height: metrics.height, centred: centred), fontSize: size, fit: .shrunk, condensed: false)
            }
            if allowCondensedShrink && !monospaced {
                let condensedMetrics = measure(size, area.width, true)
                let condensedTolerance = condensedMetrics.lineCount == 1 ? heightTolerance : 1
                if condensedMetrics.height <= area.height * condensedTolerance, condensedMetrics.width <= area.width + 0.5 {
                    return Decision(
                        frame: frame(in: area, height: condensedMetrics.height, centred: centred),
                        fontSize: size, fit: .shrunk, condensed: true
                    )
                }
            }
        }
        return Decision(frame: nil, fontSize: floor, fit: .omitted, condensed: false)
    }

    /// Binary-searches the longest readable prefix + "…" that fits inside `area` at `fontSize`.
    private func truncatedText(
        _ text: String, in area: CanvasRect, fontSize: Double, monospaced: Bool, condensed: Bool, heightTolerance: Double
    ) -> String? {
        guard area.width >= fontSize * Self.minimumTruncatedWidthFactor, area.height > 1 else { return nil }
        let chars = Array(text)
        guard chars.count >= 3 else { return nil }
        func fits(_ count: Int) -> Bool {
            let candidate = String(chars.prefix(count)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            let metrics = measurer.measure(candidate, fontSize: fontSize, maxWidth: area.width, monospaced: monospaced, condensed: condensed)
            let tolerance = metrics.lineCount == 1 ? heightTolerance : 1
            return metrics.height <= area.height * tolerance && metrics.width <= area.width + 0.5
        }
        guard fits(2) else { return nil }
        var lo = 2, hi = chars.count - 1, best = 2
        while lo <= hi {
            let mid = (lo + hi) / 2
            if fits(mid) {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        let prefix = String(chars.prefix(best)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return nil }
        return prefix + "…"
    }

    /// Top-aligned for text below the original; centred on the original line when replacing it.
    private func frame(in area: CanvasRect, height: Double, centred: Bool = false) -> CanvasRect {
        let h = height.rounded(.up)
        guard centred else { return CanvasRect(x: area.minX, y: area.minY, width: area.width, height: min(h, area.height)) }
        return CanvasRect(x: area.minX, y: area.midY - h / 2, width: area.width, height: h)
    }

    func estimatedFontSize(_ segment: TextSegment, scale: Double) -> Double {
        if let size = segment.style?.fontSize, size > 0 { return size }
        if let first = segment.lines?.first { return max(first.box.height * 0.78, Self.minimumPoints * scale) }
        let lineCount = max(Double(segment.effectiveText.split(separator: "\n").count), 1)
        return max(segment.box.height / lineCount * 0.78, Self.minimumPoints * scale)
    }

    private func textColor(for segment: TextSegment, background: RGBA?) -> RGBA {
        let backdrop = background ?? .white
        if let foreground = segment.style?.foreground, RGBA.contrastRatio(foreground, backdrop) >= 4.5 { return foreground }
        return RGBA.contrastRatio(.black, backdrop) >= RGBA.contrastRatio(.white, backdrop) ? .black : .white
    }

    /// OCR boxes hug the glyphs' x-height band, so ascenders and descenders peek out. The cover grows ~18 % vertically and a
    /// few pixels sideways, but never past the midpoint to a neighbouring line or column.
    func coverFrame(for box: CanvasRect, index: Int, boxes: [CanvasRect], scale: Double) -> CanvasRect {
        coverFrame(for: box, excluding: [index], boxes: boxes, scale: scale)
    }

    func coverFrame(for box: CanvasRect, excluding excluded: Set<Int>, boxes: [CanvasRect], scale: Double) -> CanvasRect {
        let growY = max(box.height * 0.18, 1 * scale)
        let growX = 2 * scale
        var top = box.minY - growY, bottom = box.maxY + growY
        var left = box.minX - growX, right = box.maxX + growX
        for (other, candidate) in boxes.enumerated() where !excluded.contains(other) {
            if candidate.minX < box.maxX, candidate.maxX > box.minX {
                if candidate.maxY <= box.minY + 0.5 { top = max(top, (candidate.maxY + box.minY) / 2) }
                if candidate.minY >= box.maxY - 0.5 { bottom = min(bottom, (box.maxY + candidate.minY) / 2) }
            }
            if candidate.minY < box.maxY, candidate.maxY > box.minY {
                if candidate.maxX <= box.minX + 0.5 { left = max(left, (candidate.maxX + box.minX) / 2) }
                if candidate.minX >= box.maxX - 0.5 { right = min(right, (box.maxX + candidate.minX) / 2) }
            }
        }
        return CanvasRect(x: left, y: top, width: max(right - left, box.width), height: max(bottom - top, box.height))
    }

    /// Top of the nearest box below that overlaps horizontally, or the canvas bottom.
    private func nextObstacleTop(below box: CanvasRect, index: Int, boxes: [CanvasRect], canvasBottom: Double) -> Double {
        var limit = canvasBottom
        for (other, candidate) in boxes.enumerated() where other != index {
            let overlapsHorizontally = candidate.minX < box.maxX && candidate.maxX > box.minX
            if overlapsHorizontally, candidate.minY >= box.maxY - 0.5, candidate.minY < limit { limit = candidate.minY }
        }
        return limit
    }
}
