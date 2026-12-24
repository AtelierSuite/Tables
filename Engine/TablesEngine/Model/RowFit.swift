import Foundation

extension Worksheet {
    /// How tall `row` has to be to show everything in it: each cell's lines,
    /// counting the ones wrapping makes, in its font size. Widths are
    /// estimated from the characters, as fitting a column does.
    public func fittedHeight(ofRow row: Int) -> Double {
        fittedHeight(of: cells.filter { $0.key.row == row }.map { ($0.key, $0.value) })
    }

    private func fittedHeight(of cells: [(CellAddress, Cell)]) -> Double {
        var tallest = standardRowHeight
        for (address, cell) in cells where !hiddenColumns.contains(address.column) {
            if let inset = cell.style.textInset {
                tallest = max(tallest, numbersHeight(of: cell, at: address, inset: inset) ?? 0)
                continue
            }
            let text = CellFormatter.displayText(for: cell)
            guard !text.isEmpty else { continue }
            let style = cell.styleWithoutRuns
            let merged = mergedRange(containing: address)?.normalized
            // A cell merged down the sheet is not one row's to fit.
            if let merged, merged.start.row != merged.end.row { continue }
            let room = (merged?.columnRange ?? address.column...address.column)
                .reduce(0) { $0 + width(ofColumn: $1) } - 8
            var lines = 0
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let width = Double(line.count) * style.fontSize * 0.62
                lines += style.wrapsText && room > 0 ? max(1, Int((width / room).rounded(.up))) : 1
            }
            tallest = max(tallest, Double(lines) * style.fontSize * 1.3 + 8)
        }
        return tallest
    }

    /// How tall Numbers makes a row for `cell`: its lines of text, at least
    /// one, and the padding above and below them. `nil` for a cell merged
    /// down the sheet, which is not one row's to fit.
    func numbersHeight(of cell: Cell, at address: CellAddress, inset: Double) -> Double? {
        let merged = mergedRange(containing: address)?.normalized
        if let merged, merged.start.row != merged.end.row { return nil }
        let style = cell.styleWithoutRuns
        var lines = 1
        let text = CellFormatter.displayText(for: cell)
        if !text.isEmpty {
            var room = 0.0
            if style.wrapsText, case .text = cell.value {
                room = (merged?.columnRange ?? address.column...address.column)
                    .reduce(0) { $0 + width(ofColumn: $1) } - 2 * inset
            }
            lines = style.wrappedLineCount(of: text, width: room)
        }
        return Double(lines) * style.numbersLineHeight + 2 * inset
    }

    /// Sizes `rows` to their contents, and marks them fitted so Excel goes on fitting them.
    public mutating func fitRows(_ rows: ClosedRange<Int>) {
        var held: [Int: [(CellAddress, Cell)]] = [:]
        for (address, cell) in cells where rows.contains(address.row) { held[address.row, default: []].append((address, cell)) }
        // Rows holding nothing are already as short as they get, unless one was made taller.
        let reached = Set(held.keys).union(rowHeights.keys.filter(rows.contains)).union(fittedRows.filter(rows.contains))
        for row in reached.sorted() where !hiddenRows.contains(row) {
            let height = fittedHeight(of: held[row] ?? [])
            if height > standardRowHeight {
                rowHeights[row] = height
                fittedRows.insert(row)
            } else {
                rowHeights[row] = nil
                fittedRows.remove(row)
            }
        }
    }
}
