import CoreGraphics
import Foundation
import TFDomain

/// Splits a large image into tiles with overlap (OCR-10), reads the strips around cuts that clip text once more,
/// and merges everything into one result.
public enum ImageTiling {
    public static let maxEdge = 2000
    public static let overlap = 48
    /// A box this close to a cut is read as clipped by it. Vision stops clipped boxes a few pixels short of the edge.
    static let clippedTolerance: CGFloat = 8
    /// Room kept around clipped lines, so that a strip sees them and the lines next to them whole.
    static let clearance: CGFloat = 32

    /// Pixels of one part per pixel of the full image.
    public struct Zoom: Equatable, Sendable {
        public let x: CGFloat
        public let y: CGFloat
        public static let identity = Zoom(x: 1, y: 1)

        public init(x: CGFloat, y: CGFloat) {
            self.x = x
            self.y = y
        }

        func frame(_ box: FrameRect, in part: CGRect) -> FrameRect {
            FrameRect(x: Double(part.minX) + box.minX / Double(x), y: Double(part.minY) + box.minY / Double(y),
                      width: box.width / Double(x), height: box.height / Double(y))
        }

        func point(_ point: CGPoint, in part: CGRect) -> CGPoint {
            CGPoint(x: part.minX + point.x / x, y: part.minY + point.y / y)
        }
    }

    /// A strip around a cut where the tiles clipped lines. Its whole lines replace the pieces the tiles saw of them.
    public struct Seam: Equatable, Sendable {
        public let rect: CGRect
        /// The cut is a vertical line, so text is clipped at its start or end. Otherwise it is clipped at its top or bottom.
        public let vertical: Bool
        /// The band both neighbouring tiles share, along the text direction.
        public let cut: ClosedRange<CGFloat>
        /// Below identity when a line longer than the engine's limit had to be shrunk to fit the strip.
        public let zoom: Zoom

        public init(rect: CGRect, vertical: Bool, cut: ClosedRange<CGFloat>, zoom: Zoom = .identity) {
            self.rect = rect
            self.vertical = vertical
            self.cut = cut
            self.zoom = zoom
        }
    }

    public static func tiles(width: Int, height: Int, maxEdge: Int = maxEdge, overlap: Int = overlap) -> [CGRect] {
        func ranges(_ length: Int) -> [(Int, Int)] {
            guard length > maxEdge else { return [(0, length)] }
            var result: [(Int, Int)] = []
            var first = 0
            while first < length {
                let last = min(first + maxEdge, length)
                result.append((first, last - first))
                if last == length { break }
                first = last - overlap
            }
            return result
        }
        return ranges(height).flatMap { y in ranges(width).map { x in CGRect(x: x.0, y: y.0, width: x.1, height: y.1) } }
    }

    /// Recognizes a large image tile by tile, then the strips around cuts that clip text, and merges the parts (OCR-10).
    public static func recognize(
        _ image: PixelImage, maxEdge: Int, hints: [LanguageCode], detail: AnalysisDetail, engine: any RecognitionEngine
    ) async throws(AppError) -> RawRecognition {
        var parts: [(CGRect, RawRecognition)] = []
        for tile in tiles(width: image.cgImage.width, height: image.cgImage.height, maxEdge: maxEdge) {
            if Task.isCancelled { throw AppError.cancelled }
            guard let crop = image.cgImage.cropping(to: tile) else { continue }
            let recognized = try await engine.recognize(PixelImage(cgImage: crop, scale: image.scale), hints: hints, detail: detail)
            parts.append((tile, recognized))
        }
        var strips: [Seam] = []
        for seam in seams(parts, maxEdge: maxEdge) {
            if Task.isCancelled { throw AppError.cancelled }
            guard let crop = image.cgImage.cropping(to: seam.rect) else { continue }
            let width = max(Int((CGFloat(crop.width) * seam.zoom.x).rounded()), 1)
            let height = max(Int((CGFloat(crop.height) * seam.zoom.y).rounded()), 1)
            let zoom = Zoom(x: CGFloat(width) / seam.rect.width, y: CGFloat(height) / seam.rect.height)
            let strip = try await engine.recognize(
                PixelImage(cgImage: try shrunk(crop, width: width, height: height), scale: image.scale * Double(zoom.x)), hints: hints, detail: detail
            )
            parts.append((seam.rect, strip))
            strips.append(Seam(rect: seam.rect, vertical: seam.vertical, cut: seam.cut, zoom: zoom))
        }
        return merge(parts, seams: strips)
    }

    /// The crop at the given size. A strip that fits the engine's limit is used as it is; a longer one is scaled down.
    private static func shrunk(_ crop: CGImage, width: Int, height: Int) throws(AppError) -> CGImage {
        guard width != crop.width || height != crop.height else { return crop }
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw .recognition(.imageUnreadable) }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { throw .recognition(.imageUnreadable) }
        return scaled
    }

    // MARK: - Cuts

    /// A cut between two neighbouring tiles: its direction and the band both tiles share.
    private struct Cut: Hashable {
        let vertical: Bool
        let band: ClosedRange<CGFloat>
    }

    /// A box read by a tile around a cut, in full-image coordinates.
    private struct Fragment {
        let box: CGRect
        /// The box comes from the tile after the cut.
        let leading: Bool
    }

    /// Strips around the cuts where text continues past the shared band without either tile reading it whole.
    public static func seams(_ parts: [(CGRect, RawRecognition)], maxEdge: Int) -> [Seam] {
        let bounds = parts.reduce(CGRect.null) { $0.union($1.0) }
        var fragments: [Cut: [Fragment]] = [:]
        for before in parts.indices {
            for vertical in [true, false] {
                let tile = parts[before].0
                guard let after = parts.indices.first(where: { follows(parts[$0].0, tile, vertical: vertical) }) else { continue }
                let band = start(parts[after].0, vertical: vertical)...end(tile, vertical: vertical)
                fragments[Cut(vertical: vertical, band: band), default: []] += cutOff(before: parts[before], after: parts[after], vertical: vertical)
            }
        }
        return fragments.sorted { order($0.key, $1.key) }.flatMap { entry in
            strips(entry.value, cut: entry.key, maxEdge: maxEdge, bounds: bounds)
        }
    }

    /// Whether `next` continues `tile` along the text direction, in the same row or column.
    private static func follows(_ next: CGRect, _ tile: CGRect, vertical: Bool) -> Bool {
        start(next, vertical: vertical) > start(tile, vertical: vertical) && start(next, vertical: vertical) < end(tile, vertical: vertical)
            && acrossStart(next, vertical: vertical) == acrossStart(tile, vertical: vertical)
            && acrossEnd(next, vertical: vertical) == acrossEnd(tile, vertical: vertical)
    }

    private static func order(_ a: Cut, _ b: Cut) -> Bool {
        a.vertical != b.vertical ? a.vertical : (a.band.lowerBound, a.band.upperBound) < (b.band.lowerBound, b.band.upperBound)
    }

    /// The boxes around the cut between two tiles that no tile could read whole (OCR-10).
    private static func cutOff(before: (CGRect, RawRecognition), after: (CGRect, RawRecognition), vertical: Bool) -> [Fragment] {
        let cut = end(before.0, vertical: vertical), resume = start(after.0, vertical: vertical)
        let tails = before.1.observations.map { Fragment(box: moved($0.box, from: before.0), leading: false) }
        let heads = after.1.observations.map { Fragment(box: moved($0.box, from: after.0), leading: true) }
        // Text within that width of the shared band may be missing from the other tile's view.
        func lost(_ fragment: Fragment) -> CGFloat { min(CGFloat(overlap), min(fragment.box.width, fragment.box.height)) }
        func onLine(_ a: Fragment, _ b: Fragment) -> Bool {
            // Another column can be on the same baseline without sharing any text at this cut.
            sameLine(a.box, b.box, vertical: vertical)
                && min(end(a.box, vertical: vertical), end(b.box, vertical: vertical))
                    > max(start(a.box, vertical: vertical), start(b.box, vertical: vertical))
        }
        let clippedTails = tails.filter { tail in
            end(tail.box, vertical: vertical) >= cut - clippedTolerance && start(tail.box, vertical: vertical) < resume - lost(tail)
                && !heads.contains { head in
                    onLine(head, tail) && (start(head.box, vertical: vertical) >= resume + lost(tail)
                        || end(head.box, vertical: vertical) <= cut + clippedTolerance)
                }
        }
        let clippedHeads = heads.filter { head in
            start(head.box, vertical: vertical) <= resume + lost(head) && end(head.box, vertical: vertical) > cut + clippedTolerance
                && !tails.contains { tail in
                    onLine(tail, head) && (end(tail.box, vertical: vertical) <= cut - lost(head)
                        || abs(start(tail.box, vertical: vertical) - start(head.box, vertical: vertical)) <= clippedTolerance)
                }
        }
        return clippedTails + clippedHeads
    }

    /// Strips covering the clipped boxes of one cut. Lines next to each other share a strip no larger than a tile.
    private static func strips(_ fragments: [Fragment], cut: Cut, maxEdge: Int, bounds: CGRect) -> [Seam] {
        let vertical = cut.vertical
        func key(_ fragment: Fragment) -> (CGFloat, CGFloat, CGFloat) {
            (acrossStart(fragment.box, vertical: vertical), acrossEnd(fragment.box, vertical: vertical), start(fragment.box, vertical: vertical))
        }
        var windows: [[Fragment]] = []
        for fragment in fragments.sorted(by: { key($0) < key($1) }) {
            if let first = windows.last?.first,
               acrossEnd(fragment.box, vertical: vertical) - acrossStart(first.box, vertical: vertical) + 2 * clearance <= CGFloat(maxEdge) {
                windows[windows.count - 1].append(fragment)
            } else {
                windows.append([fragment])
            }
        }
        return windows.compactMap { strip($0, cut: cut, maxEdge: maxEdge, bounds: bounds) }
    }

    /// The strip for the clipped boxes of one group of lines.
    private static func strip(_ window: [Fragment], cut: Cut, maxEdge: Int, bounds: CGRect) -> Seam? {
        let vertical = cut.vertical
        let limit = CGFloat(maxEdge)
        let tails = window.filter { !$0.leading }
        let heads = window.filter(\.leading)
        func begins(_ fragment: Fragment) -> CGFloat { start(fragment.box, vertical: vertical) }
        func finishes(_ fragment: Fragment) -> CGFloat { end(fragment.box, vertical: vertical) }
        // Where the clipped lines begin and end, as far as the tiles saw.
        var low = (tails.map(begins).min() ?? cut.band.lowerBound) - clearance
        var high = (heads.map(finishes).max() ?? cut.band.upperBound) + clearance
        // A line that only one tile reported may continue past what that tile could see: the strip takes the whole
        // budget on that side.
        func partnerless(_ fragment: Fragment) -> Bool {
            !(fragment.leading ? tails : heads).contains { sameLine($0.box, fragment.box, vertical: vertical) }
        }
        if heads.contains(where: partnerless) { low = min(low, high - limit) }
        if tails.contains(where: partnerless) { high = max(high, low + limit) }
        low = max(low, start(bounds, vertical: vertical))
        high = min(high, end(bounds, vertical: vertical))
        let first = window[0].box
        let acrossLow = max(acrossStart(first, vertical: vertical) - clearance, acrossStart(bounds, vertical: vertical))
        let acrossHigh = min((window.map { acrossEnd($0.box, vertical: vertical) }.max() ?? 0) + clearance, acrossEnd(bounds, vertical: vertical))
        let rect = (vertical ? CGRect(x: low, y: acrossLow, width: high - low, height: acrossHigh - acrossLow)
            : CGRect(x: acrossLow, y: low, width: acrossHigh - acrossLow, height: high - low)).integral
        guard rect.width > 0, rect.height > 0 else { return nil }
        // Preserve glyph height when a wide strip is squeezed to fit the engine's width limit.
        let zoom = Zoom(x: min(1, limit / rect.width), y: min(1, limit / rect.height))
        return Seam(rect: rect, vertical: vertical, cut: cut.band, zoom: zoom)
    }

    // MARK: - Merging

    /// Offsets tile observations into the full image and drops duplicates from the shared bands. A part named in
    /// `seams` was read around a cut: its whole lines take the place of the fragments the tiles saw of them.
    public static func merge(_ parts: [(CGRect, RawRecognition)], seams: [Seam] = []) -> RawRecognition {
        var merged = Merge(parts: parts)
        for (tile, raw) in parts where !seams.contains(where: { $0.rect == tile }) { merged.absorb(tile, raw, seam: nil) }
        for seam in seams {
            guard let part = parts.first(where: { $0.0 == seam.rect }) else { continue }
            merged.absorb(part.0, part.1, seam: seam)
        }
        return merged.finish()
    }

    /// Observations and blocks gathered from the tiles first, then from the strips.
    private struct Merge {
        let bounds: CGRect
        var raw = RawRecognition(observations: [])
        /// Tile each observation came from, or nil for a line read whole from a strip.
        var origins: [CGRect?] = []
        /// Blocks that came from a strip or lost a line to one. They go when nothing refers to them any more.
        var unused: Set<Int> = []
        /// Lines read whole from a strip, with the cut they settle.
        var whole: [(line: RawObservation, seam: Seam)] = []

        init(parts: [(CGRect, RawRecognition)]) {
            bounds = parts.reduce(CGRect.null) { $0.union($1.0) }
            raw.sent = parts.first?.1.sent ?? .nothing
        }

        mutating func absorb(_ part: CGRect, _ source: RawRecognition, seam: Seam?) {
            let zoom = seam?.zoom ?? .identity
            let observations = source.observations.map { placed($0, in: part, zoom: zoom) }
            var blocks: [Int: Int] = [:]
            var cellOffsets: [Int: (row: Int, column: Int)] = [:]
            for (index, sourceBlock) in source.blocks.enumerated() {
                var block = sourceBlock
                block.box = zoom.frame(sourceBlock.box, in: part)
                block.parentIndex = sourceBlock.parentIndex.flatMap { blocks[$0] }
                if case .table = block.kind, let match = ImageTiling.tableMatch(for: index, observations: observations, merged: raw) {
                    blocks[index] = match.index
                    cellOffsets[index] = (match.row, match.column)
                    raw.blocks[match.index].box = raw.blocks[match.index].box.union(block.box)
                } else {
                    blocks[index] = raw.blocks.count
                    raw.blocks.append(block)
                    if seam != nil { unused.insert(raw.blocks.count - 1) }
                }
            }
            for var observation in observations {
                let block = observation.blockIndex
                observation.blockIndex = block.flatMap { blocks[$0] }
                if let offset = block.flatMap({ cellOffsets[$0] }), let ref = observation.kind.tableCell {
                    let shifted = TableCellRef(
                        table: ref.table, row: ref.row + offset.row, column: ref.column + offset.column,
                        rowSpan: ref.rowSpan, columnSpan: ref.columnSpan, isHeader: ref.isHeader
                    )
                    guard shifted.hasValidBounds else { continue }
                    observation.kind = .tableCell(shifted)
                }
                if let seam {
                    keepStripLine(observation, seam: seam)
                } else {
                    keepTileLine(observation, from: part)
                }
            }
            raw.languages += source.languages.filter { !raw.languages.contains($0) }
        }

        private mutating func keepTileLine(_ observation: RawObservation, from tile: CGRect) {
            // Identical lines seen in the shared band are exact duplicates.
            if raw.observations.contains(where: { ImageTiling.overlaps($0, observation) }) { return }
            // A line clipped at a tile edge is a short residual fragment of the fuller line the neighbouring tile
            // read. Keep the more complete text of the two.
            if let index = raw.observations.firstIndex(where: { ImageTiling.isResidualFragment($0, observation) }) {
                if ImageTiling.textLength(observation) > ImageTiling.textLength(raw.observations[index]) {
                    raw.observations[index] = observation
                    origins[index] = tile
                }
                return
            }
            raw.observations.append(observation)
            origins.append(tile)
        }

        /// A strip is narrow, so lines it clips at its own edges are left to the tiles. A whole line takes the
        /// place of the tile fragment on it. It is remembered with every line the tiles already read whole, so
        /// that the other pieces of those lines go as well.
        private mutating func keepStripLine(_ line: RawObservation, seam: Seam) {
            guard ImageTiling.isWhole(line.box.raw, in: seam.rect, bounds: bounds) else { return }
            if raw.observations.contains(where: { ImageTiling.overlaps($0, line) }) {
                whole.append((line, seam))
                return
            }
            guard let index = raw.observations.firstIndex(where: { ImageTiling.samePiece($0, line, vertical: seam.vertical) }) else {
                raw.observations.append(line)
                origins.append(nil)
                whole.append((line, seam))
                return
            }
            let existing = raw.observations[index]
            let tileFragment = origins[index].map { ImageTiling.isClipped(existing.box.raw, tile: $0, bounds: bounds) } ?? false
            guard tileFragment, ImageTiling.textLength(line) >= ImageTiling.textLength(existing) else {
                // The tile read this line whole, or read more of it than the strip did. What stays is now known
                // to hold the line, so only the other pieces of the line are left to go.
                whole.append((existing, seam))
                return
            }
            if let block = existing.blockIndex { unused.insert(block) }
            raw.observations[index] = line
            origins[index] = nil
            whole.append((line, seam))
        }

        mutating func finish() -> RawRecognition {
            dropSuperseded()
            dropUnusedBlocks()
            for index in raw.blocks.indices {
                guard case .table = raw.blocks[index].kind else { continue }
                let cells = raw.observations.filter { $0.blockIndex == index }.compactMap(\.kind.tableCell).filter(\.hasValidBounds)
                raw.blocks[index].kind = .table(
                    rows: cells.map { $0.row + $0.rowSpan }.max() ?? 0, columns: cells.map { $0.column + $0.columnSpan }.max() ?? 0
                )
            }
            return raw
        }

        /// Tile lines that are pieces of a line a strip read whole go, and so does a shorter reading that the strip's
        /// line takes in. A line that the tiles read the same way stays.
        private mutating func dropSuperseded() {
            var kept: [Int] = []
            for index in raw.observations.indices {
                guard let tile = origins[index] else {
                    kept.append(index)
                    continue
                }
                let fragment = raw.observations[index]
                let clipped = ImageTiling.isClipped(fragment.box.raw, tile: tile, bounds: bounds)
                let superseded = fragment.kind.tableCell == nil && whole.contains { entry in
                    let line = entry.line
                    return line.kind.tableCell == nil && !ImageTiling.overlaps(fragment, line)
                        && (clipped || ImageTiling.textLength(line) > ImageTiling.textLength(fragment))
                        && ImageTiling.sameLine(fragment.box.raw, line.box.raw, vertical: entry.seam.vertical)
                        && ImageTiling.covers(line.box.raw, fragment.box.raw, vertical: entry.seam.vertical)
                }
                if superseded {
                    if let block = fragment.blockIndex { unused.insert(block) }
                } else {
                    kept.append(index)
                }
            }
            raw.observations = kept.map { raw.observations[$0] }
            origins = kept.map { origins[$0] }
        }

        /// Blocks that came from a strip, and tile blocks that lost their lines to one, go when nothing refers to them.
        private mutating func dropUnusedBlocks() {
            var candidates = unused
            var changed = true
            while changed {
                changed = false
                for index in candidates.sorted() where isReferred(index, among: candidates) {
                    candidates.remove(index)
                    changed = true
                }
            }
            guard !candidates.isEmpty else { return }
            let kept = raw.blocks.indices.filter { !candidates.contains($0) }
            let index = Dictionary(uniqueKeysWithValues: kept.enumerated().map { ($1, $0) })
            raw.observations = raw.observations.map { observation in
                var moved = observation
                moved.blockIndex = observation.blockIndex.flatMap { index[$0] }
                return moved
            }
            raw.blocks = kept.map { position in
                var block = raw.blocks[position]
                block.parentIndex = block.parentIndex.flatMap { index[$0] }
                return block
            }
        }

        /// A line, or a block that stays itself, still refers to the block.
        private func isReferred(_ index: Int, among candidates: Set<Int>) -> Bool {
            raw.observations.contains { $0.blockIndex == index }
                || raw.blocks.indices.contains { raw.blocks[$0].parentIndex == index && !candidates.contains($0) }
        }
    }

    /// Moves an observation from its part into the full image. A shrunk strip is enlarged again, font size included.
    private static func placed(_ observation: RawObservation, in part: CGRect, zoom: Zoom) -> RawObservation {
        var placed = observation
        placed.box = zoom.frame(observation.box, in: part)
        placed.quad = observation.quad?.map { zoom.point($0, in: part) }
        placed.lines = observation.lines?.map { zoom.frame($0, in: part) }
        if let style = observation.style, let size = style.fontSize {
            placed.style = SegmentStyleHint(
                fontSize: size / Double(zoom.y), foreground: style.foreground, background: style.background,
                alignment: style.alignment, monospaced: style.monospaced
            )
        }
        return placed
    }

    private static func moved(_ box: FrameRect, from tile: CGRect) -> CGRect {
        box.raw.offsetBy(dx: tile.minX, dy: tile.minY)
    }

    private static func start(_ box: CGRect, vertical: Bool) -> CGFloat { vertical ? box.minX : box.minY }
    private static func end(_ box: CGRect, vertical: Bool) -> CGFloat { vertical ? box.maxX : box.maxY }
    private static func acrossStart(_ box: CGRect, vertical: Bool) -> CGFloat { vertical ? box.minY : box.minX }
    private static func acrossEnd(_ box: CGRect, vertical: Bool) -> CGFloat { vertical ? box.maxY : box.maxX }

    /// Whether a strip read the box whole: it stays clear of every strip edge that lies inside the image.
    private static func isWhole(_ box: CGRect, in strip: CGRect, bounds: CGRect) -> Bool {
        [(box.minX, strip.minX, bounds.minX), (box.maxX, strip.maxX, bounds.maxX),
         (box.minY, strip.minY, bounds.minY), (box.maxY, strip.maxY, bounds.maxY)].allSatisfy { side in
            let (edge, stripEdge, imageEdge) = side
            return abs(stripEdge - imageEdge) < 0.5 || abs(edge - stripEdge) > clippedTolerance
        }
    }

    /// Whether a tile clipped the box at one of its edges that lie inside the image.
    private static func isClipped(_ box: CGRect, tile: CGRect, bounds: CGRect) -> Bool {
        (tile.minX > bounds.minX && box.minX <= tile.minX + clippedTolerance)
            || (tile.maxX < bounds.maxX && box.maxX >= tile.maxX - clippedTolerance)
            || (tile.minY > bounds.minY && box.minY <= tile.minY + clippedTolerance)
            || (tile.maxY < bounds.maxY && box.maxY >= tile.maxY - clippedTolerance)
    }

    /// Two boxes on the same visual line: they overlap across the line by more than half of the thinner one.
    private static func sameLine(_ a: CGRect, _ b: CGRect, vertical: Bool) -> Bool {
        let overlap = min(acrossEnd(a, vertical: vertical), acrossEnd(b, vertical: vertical))
            - max(acrossStart(a, vertical: vertical), acrossStart(b, vertical: vertical))
        let thinner = min(vertical ? a.height : a.width, vertical ? b.height : b.width)
        return overlap > 0.5 * thinner
    }

    /// Whether `line` takes in more than half of `fragment` along the text direction.
    private static func covers(_ line: CGRect, _ fragment: CGRect, vertical: Bool) -> Bool {
        let overlap = min(end(line, vertical: vertical), end(fragment, vertical: vertical))
            - max(start(line, vertical: vertical), start(fragment, vertical: vertical))
        let length = end(fragment, vertical: vertical) - start(fragment, vertical: vertical)
        return overlap > 0.5 * length
    }

    private static func overlaps(_ a: RawObservation, _ b: RawObservation) -> Bool {
        a.text == b.text && (a.box.intersection(b.box)?.area ?? 0) > 0.3 * min(a.box.area, b.box.area)
    }

    /// Two text observations on the same visual line that cover the same part of it: the full line and a fragment.
    private static func samePiece(_ a: RawObservation, _ b: RawObservation, vertical: Bool) -> Bool {
        a.kind.tableCell == nil && b.kind.tableCell == nil && sameLine(a.box.raw, b.box.raw, vertical: vertical)
            && covers(a.box.raw, b.box.raw, vertical: vertical) && covers(b.box.raw, a.box.raw, vertical: vertical)
    }

    /// Two readings of one line: either the same span read differently, or a short fragment left at a
    /// tile edge inside the fuller line the neighbouring tile read (OCR-10).
    private static func isResidualFragment(_ a: RawObservation, _ b: RawObservation) -> Bool {
        guard a.kind == .text, b.kind == .text, sameLine(a.box.raw, b.box.raw, vertical: true) else { return false }
        return samePiece(a, b, vertical: true) || encloses(a.box.raw, b.box.raw) || encloses(b.box.raw, a.box.raw)
    }

    /// Most of `inner` lies within `outer` along the text direction, and `outer` is the longer reading.
    /// Vision places the whole line a few pixels to the right of the clipped fragment, so a fragment
    /// clipped at a tile edge can overlap it by as little as 70% of its own width. The whole line has
    /// to reach at least as far right: a box extending past it is the other half of the line, not a fragment.
    private static func encloses(_ outer: CGRect, _ inner: CGRect) -> Bool {
        guard outer.width > inner.width, outer.maxX >= inner.maxX else { return false }
        return min(outer.maxX, inner.maxX) - max(outer.minX, inner.minX) > 0.6 * inner.width
    }

    private static func textLength(_ observation: RawObservation) -> Int {
        observation.text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
    }

    private static func tableMatch(
        for index: Int, observations: [RawObservation], merged: RawRecognition
    ) -> (index: Int, row: Int, column: Int)? {
        let cells = observations.filter { $0.blockIndex == index }
        for cell in cells {
            guard let ref = cell.kind.tableCell, ref.hasValidBounds else { continue }
            if let previous = merged.observations.first(where: { $0.kind.tableCell?.hasValidBounds == true && overlaps($0, cell) }),
               let index = previous.blockIndex, let old = previous.kind.tableCell {
                let row = old.row - ref.row, column = old.column - ref.column
                guard cells.allSatisfy({ ($0.kind.tableCell?.row ?? 0) + row >= 0 && ($0.kind.tableCell?.column ?? 0) + column >= 0 })
                else { return nil }
                return (index, row, column)
            }
        }
        return nil
    }
}
