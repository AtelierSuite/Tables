import Foundation

extension Worksheet {
    /// How tall `row` has to be to show everything in it: each cell's lines,
    /// counting the ones wrapping makes, in its font size. Widths are
    /// estimated from the characters, as fitting a column does.
    public func fittedHeight(ofRow row: Int) -> Double {
        var tallest = standardRowHeight
        for (address, cell) in cells where address.row == row && !hiddenColumns.contains(address.column) {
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

    /// Sizes `rows` to their contents, and marks them fitted so Excel goes on fitting them.
    public mutating func fitRows(_ rows: ClosedRange<Int>) {
        for row in rows where !hiddenRows.contains(row) {
            let height = fittedHeight(ofRow: row)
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
