import Foundation

/// One level of a sort: the sheet column to order by, and which way. In a
/// sort from left to right, `column` is the sheet row the columns are
/// ordered by.
public struct SortKey: Hashable, Sendable {
    /// What a level orders its cells by.
    public enum Order: Hashable, Sendable {
        /// Their values: numbers, then text, then booleans, then errors.
        case value
        /// Their place in a list, such as the days of the week. Values not
        /// in the list follow those that are, in the order of their values.
        case customList([String])
        /// Their fill: cells filled with the colour (`AARRGGBB`, or nil for
        /// no fill) come first, or last when the level is descending.
        case cellColor(String?)
        /// Their text colour, as for the fill.
        case fontColor(String?)
    }

    public var column: Int
    public var isAscending: Bool
    public var order: Order

    public init(column: Int, isAscending: Bool = true, order: Order = .value) {
        self.column = column
        self.isAscending = isAscending
        self.order = order
    }

    /// The keys `FormulaArrays.stableSorted` orders this level's cells by.
    func sortKeys(for cells: [Cell]) -> [([CellValue], Int)] {
        let direction = isAscending ? 1 : -1
        func sameColor(_ lhs: String?, _ rhs: String?) -> Bool { lhs?.uppercased() == rhs?.uppercased() }
        switch order {
        case .value:
            return [(cells.map(\.value), direction)]
        case .customList(let list):
            let places = Dictionary(list.enumerated().map { ($1.lowercased(), $0) }) { first, _ in first }
            let ranks = cells.map { cell -> CellValue in
                if cell.value.isEmpty { return .empty }
                let place = places[CellFormatter.displayText(for: cell).lowercased()] ?? (isAscending ? list.count : -1)
                return .number(Double(place))
            }
            return [(ranks, direction), (cells.map(\.value), 1)]
        case .cellColor(let color):
            return [(cells.map { .number(sameColor($0.style.fillColorHex, color) ? 0 : 1) }, direction)]
        case .fontColor(let color):
            return [(cells.map { .number(sameColor($0.styleWithoutRuns.textColorHex, color) ? 0 : 1) }, direction)]
        }
    }
}

/// The sort a sheet remembers: the rows it covered and the columns it went by.
public struct SortState: Hashable, Sendable {
    /// The sorted rows, without their header.
    public var range: CellRange
    public var keys: [SortKey]
    /// Whether columns were sorted by rows, rather than rows by columns.
    public var isLeftToRight: Bool

    public init(range: CellRange, keys: [SortKey], isLeftToRight: Bool = false) {
        self.range = range.normalized
        self.keys = keys
        self.isLeftToRight = isLeftToRight
    }
}

public enum SortFailure: Error, Hashable, Sendable {
    /// Rows holding merged cells cannot change places.
    case mergedCells
    /// Rows holding part of an array formula's block cannot change places.
    case arrayFormula
}

extension Worksheet {
    /// Sorts the rows of `range` by one or more of its columns, the first key
    /// counting most. Cells move whole, with their style and their note, and
    /// a formula's relative references follow it to its new row. Numbers come
    /// before text before booleans before errors, and blanks always last.
    /// Rows that tie keep their order.
    public mutating func sortRows(in range: CellRange, by keys: [SortKey], hasHeader: Bool) throws(SortFailure) {
        let box = range.normalized
        let firstRow = box.start.row + (hasHeader ? 1 : 0)
        let keys = keys.filter { box.columnRange.contains($0.column) }
        guard firstRow < box.end.row, !keys.isEmpty else { return }
        let body = CellRange(start: CellAddress(row: firstRow, column: box.start.column), end: box.end)
        try sortLines(of: body, by: keys, isLeftToRight: false)
    }

    /// Sorts the columns of `range` by one or more of its rows, as
    /// `sortRows` sorts rows: each key's `column` is the sheet row to go by.
    public mutating func sortColumns(in range: CellRange, by keys: [SortKey]) throws(SortFailure) {
        let box = range.normalized
        let keys = keys.filter { box.rowRange.contains($0.column) }
        guard box.start.column < box.end.column, !keys.isEmpty else { return }
        try sortLines(of: box, by: keys, isLeftToRight: true)
    }

    private mutating func sortLines(of body: CellRange, by keys: [SortKey], isLeftToRight: Bool) throws(SortFailure) {
        guard !mergedRanges.contains(where: { $0.intersects(body) }) else { throw .mergedCells }
        guard !hasArrayFormula(reaching: body) else { throw .arrayFormula }

        // A line is a row, or a column when sorting from left to right.
        func address(line: Int, key: Int) -> CellAddress {
            isLeftToRight ? CellAddress(row: key, column: line) : CellAddress(row: line, column: key)
        }
        let filled = trimmedToContent(body)
        let lines = Array(isLeftToRight ? filled.columnRange : filled.rowRange)
        let first = lines[0]
        let order = FormulaArrays.stableSorted(
            lines.indices.map { [CellValue.number(Double($0))] },
            keys: keys.flatMap { key in key.sortKeys(for: lines.map { self[address(line: $0, key: key.column)] }) }
        ).map { entry -> Int in
            guard case .number(let index) = entry[0] else { return 0 }
            return lines[Int(index)]
        }
        let state = SortState(range: body, keys: keys, isLeftToRight: isLeftToRight)
        guard order != lines else {
            rememberSort(state)
            return
        }

        // Where each stored cell's line lands.
        var destination: [Int: Int] = [:]
        for (offset, source) in order.enumerated() { destination[source] = first + offset }
        moveLines(of: filled, to: destination, isLeftToRight: isLeftToRight)
        spills = [:]
        removeDataTables(touching: filled)
        rememberSort(state)
        // The rows a filter hides are the ones its criteria turn away, wherever
        // the sort put them.
        reapplyFilters(intersecting: body)
    }

    /// Moves the cells and notes of `body` a line at a time to where
    /// `destination` sends their row, or their column from left to right. A
    /// line it has no place for is emptied. A formula's relative references
    /// follow it.
    mutating func moveLines(of body: CellRange, to destination: [Int: Int], isLeftToRight: Bool) {
        func line(of address: CellAddress) -> Int { isLeftToRight ? address.column : address.row }
        func moved(_ address: CellAddress, to line: Int) -> CellAddress {
            isLeftToRight ? CellAddress(row: address.row, column: line) : CellAddress(row: line, column: address.column)
        }
        var movedCells: [CellAddress: Cell] = [:]
        var movedComments: [CellAddress: CellComment] = [:]
        for address in storedAddresses(in: body) {
            guard var cell = cells.removeValue(forKey: address), let target = destination[line(of: address)] else { continue }
            // A spilled value is its formula's, and is worked out again.
            guard !cell.isSpilled else { continue }
            let delta = target - line(of: address)
            if let formula = cell.formula, delta != 0 {
                cell.formula = FormulaReferenceShifter.translated(
                    formula, rowDelta: isLeftToRight ? 0 : delta, columnDelta: isLeftToRight ? delta : 0)
            }
            movedCells[moved(address, to: target)] = cell
        }
        for (address, comment) in comments where body.contains(address) {
            comments.removeValue(forKey: address)
            guard let target = destination[line(of: address)] else { continue }
            movedComments[moved(address, to: target)] = comment
        }
        var movedLinks: [CellAddress: CellHyperlink] = [:]
        for (address, link) in hyperlinks where body.contains(address) {
            hyperlinks.removeValue(forKey: address)
            guard let target = destination[line(of: address)] else { continue }
            movedLinks[moved(address, to: target)] = link
        }
        cells.merge(movedCells) { _, new in new }
        comments.merge(movedComments) { _, new in new }
        hyperlinks.merge(movedLinks) { _, new in new }
    }

    /// Whether a legacy array formula's block, wherever it starts, covers any of `range`.
    public func hasArrayFormula(reaching range: CellRange) -> Bool {
        cells.contains { address, cell in
            guard let extent = cell.arrayExtent else { return false }
            return CellRange(
                start: address,
                end: CellAddress(row: address.row + extent.rows - 1, column: address.column + extent.columns - 1)
            ).intersects(range)
        }
    }

    /// The block of filled cells around `address`: what Excel sorts when one
    /// cell is selected. It grows while a neighbouring row or column holds
    /// anything.
    public func currentRegion(around address: CellAddress) -> CellRange {
        var box = CellRange(address)
        let filled = cells.filter { !$0.value.isBlank }.map(\.key)
        guard !filled.isEmpty else { return box }
        var changed = true
        while changed {
            changed = false
            for cell in filled where !box.contains(cell) {
                guard cell.row >= box.start.row - 1, cell.row <= box.end.row + 1,
                      cell.column >= box.start.column - 1, cell.column <= box.end.column + 1 else { continue }
                box = box.union(CellRange(cell))
                changed = true
            }
        }
        return box
    }

    /// Whether the first row of `range` reads as headings: text in every
    /// filled cell, over a row that is not all text.
    public func looksLikeHeader(firstRowOf range: CellRange) -> Bool {
        let box = range.normalized
        guard box.start.row < box.end.row else { return false }
        func values(_ row: Int) -> [CellValue] {
            box.columnRange.map { self[CellAddress(row: row, column: $0)].value }.filter { !$0.isEmpty }
        }
        func isText(_ value: CellValue) -> Bool { if case .text = value { true } else { false } }
        let first = values(box.start.row)
        guard !first.isEmpty, first.allSatisfy(isText) else { return false }
        return !values(box.start.row + 1).allSatisfy(isText)
    }
}

extension Workbook {
    /// The range a sort or a new filter takes from a selection, and whether
    /// its first row is a header. One cell stands for the table, the filter
    /// or the block of data around it; anything larger is taken as given.
    public func dataRange(for selection: CellRange, onSheetAt index: Int) -> (range: CellRange, hasHeader: Bool) {
        let sheet = sheets[index]
        let box = selection.normalized
        if let table = tables.first(where: { $0.sheetID == sheet.id && $0.range.contains(box) }),
           box.isSingleCell || table.range.normalized == box {
            var range = table.range.normalized
            range.end.row -= table.totalsRowCount
            return (range, table.headerRowCount > 0)
        }
        if let filter = sheet.autoFilter, filter.range.contains(box), box.isSingleCell {
            return (filter.range, true)
        }
        let range = box.isSingleCell ? sheet.currentRegion(around: box.start) : box
        if let filter = sheet.autoFilter, filter.range == range { return (range, true) }
        return (range, sheet.looksLikeHeader(firstRowOf: range))
    }
}

// MARK: - Sort state

extension SortState {
    /// The sort a `<sortState>` element remembers, when it is a sort by
    /// values or by custom lists.
    init?(element: XMLElement) {
        guard let ref = element.attribute("ref"), let range = CellRange(a1Range: ref) else { return nil }
        let isLeftToRight = ["1", "true"].contains(element.attribute("columnSort") ?? "")
        var keys: [SortKey] = []
        for condition in element.children(named: "sortCondition") {
            guard let start = condition.attribute("ref").flatMap(CellRange.init(a1Range:))?.normalized.start,
                  condition.attribute("sortBy") == nil || condition.attribute("sortBy") == "value" else { return nil }
            let list = condition.attribute("customList").flatMap { $0.isEmpty ? nil : $0.components(separatedBy: ",") }
            keys.append(SortKey(
                column: isLeftToRight ? start.row : start.column,
                isAscending: !["1", "true"].contains(condition.attribute("descending") ?? ""),
                order: list.map { .customList($0) } ?? .value))
        }
        guard !keys.isEmpty else { return nil }
        self.init(range: range, keys: keys, isLeftToRight: isLeftToRight)
    }

    /// The `<sortState>` element, or nil for a sort the file format can only
    /// describe through a style record: one by colour.
    var xml: String? {
        var xml = "<sortState" + (isLeftToRight ? " columnSort=\"1\"" : "") + " ref=\"\(range.a1)\">"
        for key in keys {
            let line = isLeftToRight
                ? CellRange(
                    start: CellAddress(row: key.column, column: range.start.column),
                    end: CellAddress(row: key.column, column: range.end.column))
                : CellRange(
                    start: CellAddress(row: range.start.row, column: key.column),
                    end: CellAddress(row: range.end.row, column: key.column))
            xml += "<sortCondition" + (key.isAscending ? "" : " descending=\"1\"") + " ref=\"\(line.a1)\""
            switch key.order {
            case .value: break
            case .customList(let list):
                // The format separates the list's items with commas, so one holding a comma can't be written.
                guard !list.isEmpty, !list.contains(where: { $0.contains(",") }) else { return nil }
                xml += " customList=\"\(XMLLite.escape(list.joined(separator: ",")))\""
            case .cellColor, .fontColor: return nil
            }
            xml += "/>"
        }
        return xml + "</sortState>"
    }
}

extension Worksheet {
    /// The sort the sheet remembers: its filter's, or its own.
    public var sortState: SortState? {
        let xml = autoFilter?.sortStateXML ?? preservedElements.first { $0.name == "sortState" }?.xml
        guard let xml, let root = try? XMLLite.parse(Data(xml.utf8)) else { return nil }
        return SortState(element: root)
    }

    /// Records a sort so it is saved with the sheet: inside the filter when
    /// the sorted rows are the filter's, as Excel does, and on the sheet
    /// itself otherwise.
    mutating func rememberSort(_ state: SortState) {
        if let filter = filter(at: state.range.start), let rows = filter.dataRows, filter.range.columnRange == state.range.columnRange,
           rows == state.range.rowRange {
            if tableFilters[filter.range] != nil {
                tableFilters[filter.range]?.sortStateXML = state.xml
            } else {
                worksheetFilter?.sortStateXML = state.xml
            }
            return
        }
        preservedElements.removeAll { $0.name == "sortState" }
        if let xml = state.xml { preservedElements.append(PreservedElement(name: "sortState", xml: xml)) }
    }
}
