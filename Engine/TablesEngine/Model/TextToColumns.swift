import Foundation

/// What separates the pieces of a cell's text when it is split into columns.
public enum TextSplitDelimiter: Hashable, Sendable {
    case comma, semicolon, tab, space
    case other(String)

    public var text: String {
        switch self {
        case .comma: ","
        case .semicolon: ";"
        case .tab: "\t"
        case .space: " "
        case .other(let text): text
        }
    }
}

extension Worksheet {
    /// The pieces `text` splits into at `delimiter`. A piece that starts
    /// with a double quote keeps the delimiters inside its quotes, as a CSV
    /// field does; a quote anywhere else is text, and so is every quote
    /// when they are the delimiter. With `mergingRepeats`, delimiters in a
    /// row count as one.
    public static func pieces(of text: String, splitBy delimiter: TextSplitDelimiter, mergingRepeats: Bool) -> [String] {
        let separator = Array(delimiter.text)
        guard !separator.isEmpty else { return [text] }
        let characters = Array(text)
        var pieces: [String] = []
        var current = ""
        var isQuoted = false
        var isAtStart = true
        let quotes = !separator.contains("\"")
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if quotes, character == "\"", isQuoted || isAtStart {
                if isQuoted, index + 1 < characters.count, characters[index + 1] == "\"" {
                    current.append("\"")
                    index += 2
                    continue
                }
                isQuoted.toggle()
                isAtStart = false
                index += 1
                continue
            }
            if !isQuoted, characters[index...].starts(with: separator) {
                pieces.append(current)
                current = ""
                isAtStart = true
                index += separator.count
                if mergingRepeats {
                    while characters[index...].starts(with: separator) { index += separator.count }
                }
                continue
            }
            current.append(character)
            isAtStart = false
            index += 1
        }
        pieces.append(current)
        return pieces
    }

    /// Splits the text in the first column of `range` at `delimiter`, as
    /// Excel's Text to Columns does: the first piece stays, and the rest go
    /// into the cells to its right, replacing what was there. Each piece is
    /// read as if typed, so a number becomes a number. Formulas and cells
    /// that are not text are left alone. Returns how many cells were split.
    @discardableResult
    public mutating func splitTextToColumns(
        in range: CellRange, by delimiter: TextSplitDelimiter, mergingRepeats: Bool = false
    ) throws(SortFailure) -> Int {
        let box = range.normalized
        let column = box.start.column
        var splits: [(row: Int, pieces: [String])] = []
        let strip = CellRange(start: box.start, end: CellAddress(row: box.end.row, column: column))
        for address in storedAddresses(in: strip).sorted(by: { $0.row < $1.row }) {
            let cell = self[address]
            guard cell.formula == nil, !cell.isSpilled, case .text(let text) = cell.value else { continue }
            let pieces = Self.pieces(of: text, splitBy: delimiter, mergingRepeats: mergingRepeats)
            if pieces.count > 1 { splits.append((address.row, pieces)) }
        }
        guard let widest = splits.map(\.pieces.count).max() else { return 0 }
        let last = min(column + widest - 1, Worksheet.maximumColumnCount - 1)
        let reach = CellRange(start: CellAddress(row: box.start.row, column: column), end: CellAddress(row: box.end.row, column: last))
        guard !mergedRanges.contains(where: { $0.intersects(reach) }) else { throw .mergedCells }
        guard !hasArrayFormula(reaching: reach) else { throw .arrayFormula }
        if last >= columnCount { addColumns(last + 1 - columnCount) }

        for (row, pieces) in splits {
            for (offset, piece) in pieces.enumerated() where column + offset <= last {
                let address = CellAddress(row: row, column: column + offset)
                self[address] = CellInputParser.cell(from: piece, replacing: self[address])
            }
        }
        spills = [:]
        return splits.count
    }
}
