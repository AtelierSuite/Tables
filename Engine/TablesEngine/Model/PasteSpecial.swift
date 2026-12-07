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
                    cell.savedResultInputs = nil
                    cell.isSpilled = false
                    cell.value = copied.value
                    self[address] = cell
                case .formulas:
                    var cell = self[address]
                    cell.arrayExtent = copied.arrayExtent
                    cell.savedResultInputs = nil
                    cell.isSpilled = false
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
        var box = range.normalized
        let isOneCell = box.start == box.end
        if isOneCell {
            box.end = CellAddress(row: box.start.row + styles.count - 1, column: box.start.column + width - 1)
        }
        box.end = CellAddress(row: min(box.end.row, rowCount - 1), column: min(box.end.column, columnCount - 1))
        guard box.start.row <= box.end.row, box.start.column <= box.end.column else { return }
        func style(at address: CellAddress) -> CellStyle {
            styles[(address.row - box.start.row) % styles.count][(address.column - box.start.column) % width]
        }
        func paint(_ address: CellAddress) {
            var cell = self[address]
            cell.richText = nil
            cell.style = style(at: address)
            self[address] = cell
        }
        guard box.cellCount > Self.paintedCellLimit else { return box.forEachAddress(paint) }

        // Whole columns or rows take the formatting themselves, rather than a cell for every address.
        let spansRows = box.start.row == 0 && box.end.row == rowCount - 1
        let spansColumns = box.start.column == 0 && box.end.column == columnCount - 1
        if spansRows, styles.allSatisfy({ $0 == styles[0] }) {
            for column in box.columnRange { columnStyles[column] = styles[0][(column - box.start.column) % width] }
            if spansColumns {
                rowStyles = [:]
            } else {
                for row in rowStyles.keys {
                    for column in box.columnRange { paint(CellAddress(row: row, column: column)) }
                }
            }
            storedAddresses(in: box).forEach(paint)
        } else if spansColumns, box.rowRange.count <= Self.paintedCellLimit, styles.allSatisfy({ Set($0).count == 1 }) {
            for row in box.rowRange { rowStyles[row] = styles[(row - box.start.row) % styles.count][0] }
            storedAddresses(in: box).forEach(paint)
        } else {
            trimmedToContent(box).forEachAddress(paint)
        }
    }

    /// The most cells a format painter gives a record each.
    static let paintedCellLimit = 100_000
}
