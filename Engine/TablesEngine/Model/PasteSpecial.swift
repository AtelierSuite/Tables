import Foundation

/// What a paste takes from the copied cells, and how it lays them down.
public struct PasteOptions: Hashable, Sendable {
    public enum Part: String, Hashable, Sendable, CaseIterable {
        case all, values, formats, formulas
    }

    public var part: Part
    public var transposes: Bool
    public var skipsBlanks: Bool

    public init(part: Part = .all, transposes: Bool = false, skipsBlanks: Bool = false) {
        self.part = part
        self.transposes = transposes
        self.skipsBlanks = skipsBlanks
    }
}

extension Worksheet {
    /// Lays copied cells down from `origin` and returns the cells they took.
    /// Relative references move by the distance each cell travelled.
    @discardableResult
    public mutating func paste(
        _ cells: [[Cell]], comments: [[CellComment?]] = [], from source: CellAddress? = nil,
        at origin: CellAddress, options: PasteOptions = PasteOptions()
    ) -> CellRange {
        var last = origin
        for (rowOffset, row) in cells.enumerated() {
            for (columnOffset, original) in row.enumerated() {
                let address = options.transposes
                    ? CellAddress(row: origin.row + columnOffset, column: origin.column + rowOffset)
                    : CellAddress(row: origin.row + rowOffset, column: origin.column + columnOffset)
                guard contains(address) else { continue }
                last = CellAddress(row: max(last.row, address.row), column: max(last.column, address.column))
                if options.skipsBlanks, original.formula == nil, original.value == .empty { continue }
                var copied = original
                copied.isSpilled = false
                if options.transposes { copied.arrayExtent = nil }
                if let formula = copied.formula, let source {
                    copied.formula = FormulaReferenceShifter.translated(
                        formula, rowDelta: address.row - (source.row + rowOffset),
                        columnDelta: address.column - (source.column + columnOffset))
                }
                switch options.part {
                case .all:
                    self[address] = copied
                    if rowOffset < comments.count, columnOffset < comments[rowOffset].count {
                        self.comments[address] = comments[rowOffset][columnOffset]
                    }
                case .values:
                    var cell = self[address]
                    cell.formula = nil
                    cell.arrayExtent = nil
                    cell.value = copied.value
                    self[address] = cell
                case .formulas:
                    var cell = self[address]
                    cell.arrayExtent = copied.arrayExtent
                    cell.value = copied.value
                    cell.formula = copied.formula
                    self[address] = cell
                case .formats:
                    var cell = self[address]
                    cell.richText = nil
                    cell.style = copied.styleWithoutRuns
                    self[address] = cell
                }
            }
        }
        return CellRange(start: origin, end: last)
    }

    /// Gives `range` the formatting of copied cells, repeating them over a
    /// range larger than they are, as a format painter does.
    public mutating func paintFormats(_ styles: [[CellStyle]], over range: CellRange) {
        guard let width = styles.first?.count, width > 0 else { return }
        let box = range.normalized
        let isOneCell = box.start == box.end
        let rows = isOneCell ? styles.count : box.rowRange.count
        let columns = isOneCell ? width : box.columnRange.count
        for rowOffset in 0..<rows {
            for columnOffset in 0..<columns {
                let address = CellAddress(row: box.start.row + rowOffset, column: box.start.column + columnOffset)
                guard contains(address) else { continue }
                var cell = self[address]
                cell.richText = nil
                cell.style = styles[rowOffset % styles.count][columnOffset % width]
                self[address] = cell
            }
        }
    }
}
