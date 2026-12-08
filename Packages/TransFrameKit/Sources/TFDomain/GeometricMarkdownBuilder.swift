import CoreGraphics
import Foundation

/// Pure geometric layout reconstruction from OCR observations to structured Markdown:
/// multi-column reading order, grid tables, heading hierarchy, lists, code blocks, and paragraphs.
public enum GeometricMarkdownBuilder {
    public static func build(from recognition: RawRecognition) -> String {
        build(from: recognition.observations)
    }

    public static func build(from observations: [RawObservation]) -> String {
        let items = observations.compactMap { obs -> ObsItem? in
            let trimmed = obs.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, obs.box.width > 0, obs.box.height > 0 else { return nil }
            return ObsItem(text: trimmed, box: obs.box, fontSize: obs.style?.fontSize ?? obs.box.height * 0.8)
        }
        guard !items.isEmpty else { return "" }

        let medianH = bodyFontHeight(items.map(\.box.height))
        let pageMinX = items.map(\.box.minX).min() ?? 0
        let pageMaxX = items.map(\.box.maxX).max() ?? 0
        let pageWidth = max(1, pageMaxX - pageMinX)

        let orderedRegions = splitColumnsRecursively(items, pageWidth: pageWidth, medianH: medianH)
        var blocks: [String] = []
        for region in orderedRegions {
            let rendered = renderRegion(region, medianH: medianH)
            if !rendered.isEmpty {
                blocks.append(rendered)
            }
        }
        return blocks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Internal types

    private struct ObsItem {
        let text: String
        let box: FrameRect
        let fontSize: Double
        var minX: Double { box.minX }
        var maxX: Double { box.maxX }
        var minY: Double { box.minY }
        var maxY: Double { box.maxY }
        var midX: Double { box.minX + box.width * 0.5 }
        var midY: Double { box.minY + box.height * 0.5 }
        var height: Double { box.height }
    }

    private struct VisualRow {
        var items: [ObsItem]
        var minY: Double { items.map(\.minY).min() ?? 0 }
        var maxY: Double { items.map(\.maxY).max() ?? 0 }
        var minX: Double { items.map(\.minX).min() ?? 0 }
        var maxX: Double { items.map(\.maxX).max() ?? 0 }
        var height: Double { items.map(\.height).max() ?? 0 }
        var midY: Double { (minY + maxY) * 0.5 }

        var mergedText: String {
            let sorted = items.sorted { $0.minX < $1.minX }
            guard let first = sorted.first else { return "" }
            var result = first.text
            var prev = first
            for item in sorted.dropFirst() {
                let gap = item.minX - prev.maxX
                if needsSpace(between: prev.text, and: item.text, gap: gap, lineHeight: max(prev.height, item.height)) {
                    result += " "
                }
                result += item.text
                prev = item
            }
            return result
        }
    }

    // MARK: - Multi-column detection & reading order

    private static func splitColumnsRecursively(_ items: [ObsItem], pageWidth: Double, medianH: Double) -> [[ObsItem]] {
        guard items.count >= 4 else { return [items] }
        let regionMinX = items.map(\.minX).min() ?? 0
        let regionMaxX = items.map(\.maxX).max() ?? 0
        let regionW = regionMaxX - regionMinX
        guard regionW > medianH * 6 else { return [items] }

        // Ignore full-width banners/headers when searching for a vertical column gutter.
        let narrow = items.filter { $0.box.width <= regionW * 0.62 }
        guard narrow.count >= 4 else { return [items] }

        let minGutter = max(14.0, medianH * 1.1)
        guard let gutterX = findVerticalGutter(in: narrow, minGutterWidth: minGutter) else {
            return [items]
        }

        // Do not split a grid table across its column gutters (3+ columns, or 2+ compact cell columns).
        let candidateRows = groupIntoRows(items)
        let multiCellRows = candidateRows.filter { row in
            row.items.contains(where: { $0.maxX <= gutterX }) && row.items.contains(where: { $0.minX >= gutterX })
        }
        if multiCellRows.count >= 2, multiCellRows.count * 2 >= candidateRows.count {
            let maxCellsInRow = multiCellRows.map { trySplitRowCells($0, medianH: medianH).count }.max() ?? 2
            let avgCellLen = multiCellRows.flatMap(\.items).map(\.text.count).reduce(0, +)
                / max(1, multiCellRows.flatMap(\.items).count)
            if maxCellsInRow >= 3 || avgCellLen <= 20 {
                return [items]
            }
        }

        // Partition items into top full-width, left/right columns, and bottom full-width.
        let spanning = items.filter { $0.minX < gutterX && $0.maxX > gutterX }
        let leftItems = items.filter { $0.maxX <= gutterX }
        let rightItems = items.filter { $0.minX >= gutterX }
        guard !leftItems.isEmpty, !rightItems.isEmpty else { return [items] }

        let colMinY = min(leftItems.map(\.minY).min() ?? .greatestFiniteMagnitude,
                          rightItems.map(\.minY).min() ?? .greatestFiniteMagnitude)
        let colMaxY = max(leftItems.map(\.maxY).max() ?? 0,
                          rightItems.map(\.maxY).max() ?? 0)

        let topFull = spanning.filter { $0.midY < colMinY }
        let bottomFull = spanning.filter { $0.midY > colMaxY }
        let midSpanning = spanning.filter { $0.midY >= colMinY && $0.midY <= colMaxY }

        // If spanning items sit in the middle of the page, split horizontally at the first middle span.
        if let splitter = midSpanning.min(by: { $0.minY < $1.minY }) {
            let above = items.filter { $0.maxY <= splitter.minY + medianH * 0.25 }
            let below = items.filter { $0.minY >= splitter.maxY - medianH * 0.25 }
            let middle = items.filter { $0.maxY > splitter.minY + medianH * 0.25 && $0.minY < splitter.maxY - medianH * 0.25 }
            var result: [[ObsItem]] = []
            if !above.isEmpty { result.append(contentsOf: splitColumnsRecursively(above, pageWidth: pageWidth, medianH: medianH)) }
            if !middle.isEmpty { result.append(middle) }
            if !below.isEmpty { result.append(contentsOf: splitColumnsRecursively(below, pageWidth: pageWidth, medianH: medianH)) }
            return result
        }

        var result: [[ObsItem]] = []
        if !topFull.isEmpty { result.append(topFull) }
        result.append(contentsOf: splitColumnsRecursively(leftItems, pageWidth: pageWidth, medianH: medianH))
        result.append(contentsOf: splitColumnsRecursively(rightItems, pageWidth: pageWidth, medianH: medianH))
        if !bottomFull.isEmpty { result.append(bottomFull) }
        return result
    }

    private static func findVerticalGutter(in items: [ObsItem], minGutterWidth: Double) -> Double? {
        let intervals = items.map { ($0.minX, $0.maxX) }.sorted { $0.0 < $1.0 }
        guard let first = intervals.first else { return nil }
        var merged: [(Double, Double)] = [first]
        for (start, end) in intervals.dropFirst() {
            if start <= merged[merged.count - 1].1 + minGutterWidth * 0.5 {
                merged[merged.count - 1].1 = max(merged[merged.count - 1].1, end)
            } else {
                merged.append((start, end))
            }
        }
        guard merged.count >= 2 else { return nil }

        // Pick the widest clean gutter whose both sides have vertical overlap.
        var bestCenter: Double?
        var bestWidth = 0.0
        for idx in 0..<(merged.count - 1) {
            let gapStart = merged[idx].1
            let gapEnd = merged[idx + 1].0
            let width = gapEnd - gapStart
            guard width >= minGutterWidth else { continue }
            let mid = (gapStart + gapEnd) * 0.5
            let left = items.filter { $0.maxX <= mid }
            let right = items.filter { $0.minX >= mid }
            guard left.count >= 2, right.count >= 2 else { continue }
            let lRange = (left.map(\.minY).min() ?? 0)...(left.map(\.maxY).max() ?? 0)
            let rRange = (right.map(\.minY).min() ?? 0)...(right.map(\.maxY).max() ?? 0)
            guard lRange.overlaps(rRange), width > bestWidth else { continue }
            bestWidth = width
            bestCenter = mid
        }
        return bestCenter
    }

    // MARK: - Region rendering (tables, code, lists, headings, paragraphs)

    private static func renderRegion(_ items: [ObsItem], medianH: Double) -> String {
        let rows = groupIntoRows(items)
        guard !rows.isEmpty else { return "" }

        let baseX = rows.map(\.minX).min() ?? 0
        var blocks: [String] = []
        var idx = 0

        while idx < rows.count {
            if let (tableBlock, nextIdx) = tryConsumeTable(rows: rows, start: idx, medianH: medianH) {
                blocks.append(tableBlock)
                idx = nextIdx
                continue
            }
            if let (codeBlock, nextIdx) = tryConsumeCodeBlock(rows: rows, start: idx, baseX: baseX, medianH: medianH) {
                blocks.append(codeBlock)
                idx = nextIdx
                continue
            }
            let row = rows[idx]
            let text = row.mergedText
            if let heading = formatHeading(text: text, height: row.height, medianH: medianH) {
                blocks.append(heading)
                idx += 1
                continue
            }
            if let listItem = formatListItem(text: text, minX: row.minX, baseX: baseX, medianH: medianH) {
                var listLines = [listItem]
                idx += 1
                while idx < rows.count {
                    let next = rows[idx]
                    if let nextList = formatListItem(text: next.mergedText, minX: next.minX, baseX: baseX, medianH: medianH) {
                        listLines.append(nextList)
                        idx += 1
                    } else {
                        break
                    }
                }
                blocks.append(listLines.joined(separator: "\n"))
                continue
            }
            let (para, nextIdx) = consumeParagraph(rows: rows, start: idx, baseX: baseX, medianH: medianH)
            blocks.append(para)
            idx = nextIdx
        }

        return blocks.joined(separator: "\n\n")
    }

    private static func groupIntoRows(_ items: [ObsItem]) -> [VisualRow] {
        let sorted = items.sorted { $0.midY < $1.midY }
        var rows: [VisualRow] = []
        for item in sorted {
            if let matchIdx = rows.lastIndex(where: { row in
                let minH = min(row.height, item.height)
                let overlap = min(row.maxY, item.maxY) - max(row.minY, item.minY)
                return overlap >= 0.45 * minH || abs(row.midY - item.midY) <= 0.45 * minH
            }) {
                rows[matchIdx].items.append(item)
            } else {
                rows.append(VisualRow(items: [item]))
            }
        }
        return rows.map { row in
            VisualRow(items: row.items.sorted { $0.minX < $1.minX })
        }.sorted { $0.minY < $1.minY }
    }

    // MARK: - Table detection

    private static func trySplitRowCells(_ row: VisualRow, medianH: Double) -> [ObsItem] {
        let cellGap = max(10.0, medianH * 0.75)
        var count = 0
        var prev: ObsItem?
        var representatives: [ObsItem] = []
        for item in row.items {
            if let last = prev, item.minX - last.maxX < cellGap {
                prev = item
            } else {
                representatives.append(item)
                prev = item
                count += 1
            }
        }
        _ = count
        return representatives
    }

    private static func tryConsumeTable(rows: [VisualRow], start: Int, medianH: Double) -> (String, Int)? {
        let cellGap = max(10.0, medianH * 0.75)
        func splitCells(_ row: VisualRow) -> [String] {
            var cells: [[ObsItem]] = []
            for item in row.items {
                if let last = cells.last, let prev = last.last, item.minX - prev.maxX < cellGap {
                    cells[cells.count - 1].append(item)
                } else {
                    cells.append([item])
                }
            }
            return cells.map { group in
                VisualRow(items: group).mergedText
            }
        }
        func cellBoxes(_ row: VisualRow) -> [(minX: Double, maxX: Double, text: String)] {
            var groups: [[ObsItem]] = []
            for item in row.items {
                if let last = groups.last, let prev = last.last, item.minX - prev.maxX < cellGap {
                    groups[groups.count - 1].append(item)
                } else {
                    groups.append([item])
                }
            }
            return groups.map { group in
                let minX = group.map(\.minX).min() ?? 0
                let maxX = group.map(\.maxX).max() ?? 0
                return (minX, maxX, VisualRow(items: group).mergedText)
            }
        }

        let firstCells = cellBoxes(rows[start])
        guard firstCells.count >= 2 else { return nil }

        // Collect consecutive multi-cell rows with aligned columns.
        var tableRows: [[(minX: Double, maxX: Double, text: String)]] = [firstCells]
        var idx = start + 1
        while idx < rows.count {
            let vGap = rows[idx].minY - rows[idx - 1].maxY
            guard vGap <= medianH * 2.5 else { break }
            let cells = cellBoxes(rows[idx])
            guard cells.count >= 2 else { break }
            tableRows.append(cells)
            idx += 1
        }
        guard tableRows.count >= 2 else { return nil }

        // Cluster column X-centers across the candidate rows.
        var colCenters: [Double] = firstCells.map { ($0.minX + $0.maxX) * 0.5 }
        let tol = max(24.0, medianH * 1.8)
        for row in tableRows.dropFirst() {
            for cell in row {
                let cx = (cell.minX + cell.maxX) * 0.5
                if !colCenters.contains(where: { abs($0 - cx) <= tol }) {
                    colCenters.append(cx)
                }
            }
        }
        colCenters.sort()
        guard colCenters.count >= 2, colCenters.count <= 12 else { return nil }

        // Verify at least 70% of rows align cleanly to <= colCenters.count without collisions.
        var grid: [[String]] = []
        for row in tableRows {
            var line = [String](repeating: "", count: colCenters.count)
            for cell in row {
                let cx = (cell.minX + cell.maxX) * 0.5
                guard let colIdx = colCenters.enumerated().min(by: { abs($0.element - cx) < abs($1.element - cx) })?.offset else {
                    continue
                }
                let escaped = cell.text.replacingOccurrences(of: "|", with: "\\|")
                line[colIdx] = line[colIdx].isEmpty ? escaped : "\(line[colIdx]) \(escaped)"
            }
            grid.append(line)
        }
        let nonEmptyRows = grid.filter { $0.filter { !$0.isEmpty }.count >= 2 }
        guard nonEmptyRows.count >= 2 else { return nil }

        let header = "| " + grid[0].joined(separator: " | ") + " |"
        let sep = "| " + [String](repeating: "---", count: colCenters.count).joined(separator: " | ") + " |"
        let body = grid.dropFirst().map { "| " + $0.joined(separator: " | ") + " |" }
        return (([header, sep] + body).joined(separator: "\n"), idx)
    }

    // MARK: - Code blocks

    private static func tryConsumeCodeBlock(rows: [VisualRow], start: Int, baseX: Double, medianH: Double) -> (String, Int)? {
        guard isCodeLike(rows[start].mergedText) else { return nil }
        var codeRows = [rows[start]]
        var idx = start + 1
        while idx < rows.count {
            let vGap = rows[idx].minY - rows[idx - 1].maxY
            guard vGap <= medianH * 1.6 else { break }
            let text = rows[idx].mergedText
            if isCodeLike(text) || rows[idx].minX - baseX > medianH * 1.2 {
                codeRows.append(rows[idx])
                idx += 1
            } else {
                break
            }
        }
        guard codeRows.count >= 2 else { return nil }
        let blockBaseX = codeRows.map(\.minX).min() ?? baseX
        let indentStep = max(8.0, medianH * 0.9)
        let lines = codeRows.map { row in
            let level = max(0, Int(((row.minX - blockBaseX) / indentStep).rounded()))
            let indent = String(repeating: " ", count: min(level, 16) * 2)
            return indent + row.mergedText
        }
        return ("```\n" + lines.joined(separator: "\n") + "\n```", idx)
    }

    private static func isCodeLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if ["}", "};", "})", "]", "];"].contains(trimmed) { return true }
        let keywords = [
            "func ", "let ", "var ", "struct ", "class ", "enum ", "import ",
            "def ", "return ", "if ", "for ", "while ", "const ", "public ", "private ",
        ]
        if keywords.contains(where: { trimmed.hasPrefix($0) }) { return true }
        let symbols: [Character] = ["{", "}", ";", "(", ")", "[", "]", "=", "<", ">"]
        let symCount = trimmed.filter { symbols.contains($0) }.count
        return symCount >= 3 || trimmed.contains("->") || trimmed.contains("=>") || trimmed.hasPrefix("//") || trimmed.hasPrefix("#include")
    }

    // MARK: - Headings, Lists, Paragraphs

    private static func formatHeading(text: String, height: Double, medianH: Double) -> String? {
        guard text.count <= 120, !isCodeLike(text) else { return nil }
        let ratio = height / max(1, medianH)
        if ratio >= 1.65 { return "# \(text)" }
        if ratio >= 1.35 { return "## \(text)" }
        if ratio >= 1.15 { return "### \(text)" }
        return nil
    }

    private static func formatListItem(text: String, minX: Double, baseX: Double, medianH: Double) -> String? {
        let indentStep = max(10.0, medianH * 0.9)
        let level = max(0, min(6, Int(((minX - baseX) / indentStep).rounded())))
        let indent = String(repeating: "  ", count: level)
        let bullets = ["• ", "◦ ", "▪ ", "· ", "- ", "* ", "+ "]
        for bullet in bullets where text.hasPrefix(bullet) {
            let content = text.dropFirst(bullet.count).trimmingCharacters(in: .whitespaces)
            return "\(indent)- \(content)"
        }
        if let match = text.range(of: #"^\d+[\.\)]\s+"#, options: .regularExpression) {
            let prefix = String(text[match]).replacingOccurrences(of: ")", with: ".")
            let content = String(text[match.upperBound...]).trimmingCharacters(in: .whitespaces)
            return "\(indent)\(prefix)\(content)"
        }
        return nil
    }

    private static func consumeParagraph(rows: [VisualRow], start: Int, baseX: Double, medianH: Double) -> (String, Int) {
        var text = rows[start].mergedText
        var idx = start + 1
        while idx < rows.count {
            let prev = rows[idx - 1]
            let next = rows[idx]
            let vGap = next.minY - prev.maxY
            guard vGap <= medianH * 0.85 else { break }
            let nextText = next.mergedText
            if formatHeading(text: nextText, height: next.height, medianH: medianH) != nil
                || formatListItem(text: nextText, minX: next.minX, baseX: baseX, medianH: medianH) != nil
                || isCodeLike(nextText) {
                break
            }
            if needsSpace(between: text, and: nextText, gap: medianH * 0.3, lineHeight: medianH) {
                text += " "
            }
            text += nextText
            idx += 1
        }
        return (text, idx)
    }

    private static func needsSpace(between lhs: String, and rhs: String, gap: Double, lineHeight: Double) -> Bool {
        guard let last = lhs.last, let first = rhs.first else { return false }
        if gap > lineHeight * 0.22 { return true }
        return !(isCJK(last) && isCJK(first))
    }

    private static func isCJK(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    private static func bodyFontHeight(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 16 }
        // Use the 35th percentile so headings do not skew the body text baseline upward.
        let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * 0.35)))
        return sorted[index]
    }
}
