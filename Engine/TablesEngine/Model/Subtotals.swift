import Foundation

/// How a subtotal or a consolidation sums up the numbers it covers. The raw
/// values are SUBTOTAL's function numbers.
public enum SummaryFunction: Int, CaseIterable, Hashable, Sendable {
    case sum = 9
    case average = 1
    case count = 3
    case maximum = 4
    case minimum = 5

    /// The numbers summed up; nil when there are none to work on.
    public func result(of numbers: [Double]) -> Double? {
        switch self {
        case .count: return Double(numbers.count)
        case .sum: return numbers.isEmpty ? nil : numbers.reduce(0, +)
        case .average: return numbers.isEmpty ? nil : numbers.reduce(0, +) / Double(numbers.count)
        case .maximum: return numbers.max()
        case .minimum: return numbers.min()
        }
    }
}

extension Worksheet {
    /// Adds a subtotal row under each run of rows that share a value in
    /// `column`, and a grand total under them all, as Excel's Subtotal does.
    /// `range` is the data with its header row. Each total is a SUBTOTAL
    /// formula in every one of `columns`, labelled in `column` by `label`,
    /// and the rows it covers are grouped in the outline. Returns how many
    /// rows were added.
    @discardableResult
    public mutating func addSubtotals(
        in range: CellRange, atEachChangeIn column: Int, function: SummaryFunction, columns: [Int],
        label: (String) -> String, grandTotalLabel: String
    ) throws(SortFailure) -> Int {
        let box = range.normalized
        let first = box.start.row + 1
        let columns = columns.filter { box.columnRange.contains($0) && $0 != column }
        guard first <= box.end.row, box.columnRange.contains(column), !columns.isEmpty else { return 0 }
        let body = CellRange(start: CellAddress(row: first, column: box.start.column), end: box.end)
        guard !mergedRanges.contains(where: { $0.intersects(body) }) else { throw .mergedCells }
        guard !hasArrayFormula(reaching: body) else { throw .arrayFormula }

        var groups: [(rows: ClosedRange<Int>, name: String)] = []
        for row in first...box.end.row {
            let name = CellFormatter.displayText(for: self[CellAddress(row: row, column: column)])
            if let last = groups.last, last.name.lowercased() == name.lowercased() {
                groups[groups.count - 1].rows = last.rows.lowerBound...row
            } else {
                groups.append((row...row, name))
            }
        }
        guard rowCount + groups.count + 1 <= Worksheet.maximumRowCount else { return 0 }

        func total(at row: Int, over rows: ClosedRange<Int>, named name: String) {
            var title = self[CellAddress(row: row, column: column)]
            title.value = .text(name)
            title.formula = nil
            title.richText = nil
            title.style.isBold = true
            self[CellAddress(row: row, column: column)] = title
            for target in columns {
                let top = CellAddress(row: rows.lowerBound, column: target).a1
                let bottom = CellAddress(row: rows.upperBound, column: target).a1
                var cell = CellInputParser.cell(
                    from: "=SUBTOTAL(\(function.rawValue),\(top):\(bottom))",
                    inheriting: self[CellAddress(row: rows.upperBound, column: target)].styleWithoutRuns)
                cell.style.isBold = true
                self[CellAddress(row: row, column: target)] = cell
            }
        }
        // From the bottom up, so the rows above keep their places.
        for run in groups.reversed() {
            let row = run.rows.upperBound + 1
            insertRows(1, at: row)
            total(at: row, over: run.rows, named: label(run.name))
            group(run.rows, axis: .row)
        }
        let end = box.end.row + groups.count
        insertRows(1, at: end + 1)
        total(at: end + 1, over: first...end, named: grandTotalLabel)
        spills = [:]
        return groups.count + 1
    }
}

extension Workbook {
    /// Sums up several ranges into one, as Excel's Consolidate does, writing
    /// the results as values from `destination` on. With labels, rows and
    /// columns are matched by the text in each source's left column and top
    /// row, in the order first met; without, by position. False when there is
    /// nothing to consolidate or no room for it.
    @discardableResult
    public mutating func consolidate(
        _ sources: [DefinedNameTarget], function: SummaryFunction, into destination: CellAddress,
        on sheetID: Worksheet.ID, usesTopRow: Bool, usesLeftColumn: Bool
    ) -> Bool {
        guard let target = index(of: sheetID), !sheets[target].isChartSheet, !sources.isEmpty else { return false }
        var rowKeys: [String] = [], columnKeys: [String] = []
        var rowTitles: [String: String] = [:], columnTitles: [String: String] = [:]
        var numbers: [String: [Double]] = [:]
        func key(_ row: String, _ column: String) -> String { row + "\u{1}" + column }

        for source in sources {
            guard let sheet = self[source.sheetID] else { return false }
            let box = sheet.trimmedToContent(source.range)
            let firstRow = box.start.row + (usesTopRow ? 1 : 0)
            let firstColumn = box.start.column + (usesLeftColumn ? 1 : 0)
            guard firstRow <= box.end.row, firstColumn <= box.end.column else { continue }
            for row in firstRow...box.end.row {
                let rowTitle = usesLeftColumn
                    ? CellFormatter.displayText(for: sheet[CellAddress(row: row, column: box.start.column)]) : ""
                let rowKey = usesLeftColumn ? rowTitle.lowercased() : String(row - firstRow)
                if rowTitles[rowKey] == nil {
                    rowTitles[rowKey] = rowTitle
                    rowKeys.append(rowKey)
                }
                for column in firstColumn...box.end.column {
                    let columnTitle = usesTopRow
                        ? CellFormatter.displayText(for: sheet[CellAddress(row: box.start.row, column: column)]) : ""
                    let columnKey = usesTopRow ? columnTitle.lowercased() : String(column - firstColumn)
                    if columnTitles[columnKey] == nil {
                        columnTitles[columnKey] = columnTitle
                        columnKeys.append(columnKey)
                    }
                    if case .number(let number) = sheet[CellAddress(row: row, column: column)].value {
                        numbers[key(rowKey, columnKey), default: []].append(number)
                    }
                }
            }
        }
        guard !rowKeys.isEmpty, !columnKeys.isEmpty else { return false }

        let height = rowKeys.count + (usesTopRow ? 1 : 0), width = columnKeys.count + (usesLeftColumn ? 1 : 0)
        let last = CellAddress(row: destination.row + height - 1, column: destination.column + width - 1)
        guard last.row < Worksheet.maximumRowCount, last.column < Worksheet.maximumColumnCount else { return false }
        let reach = CellRange(start: destination, end: last)
        guard !sheets[target].mergedRanges.contains(where: { $0.intersects(reach) }),
              !sheets[target].hasArrayFormula(reaching: reach) else { return false }
        if last.row >= sheets[target].rowCount { sheets[target].addRows(last.row + 1 - sheets[target].rowCount) }
        if last.column >= sheets[target].columnCount {
            sheets[target].addColumns(last.column + 1 - sheets[target].columnCount)
        }

        func put(_ value: CellValue, row: Int, column: Int) {
            let address = CellAddress(row: destination.row + row, column: destination.column + column)
            var cell = sheets[target][address]
            cell.value = value
            cell.formula = nil
            cell.richText = nil
            cell.arrayExtent = nil
            sheets[target][address] = cell
        }
        let rowOffset = usesTopRow ? 1 : 0, columnOffset = usesLeftColumn ? 1 : 0
        if usesTopRow {
            if usesLeftColumn { put(.empty, row: 0, column: 0) }
            for (offset, columnKey) in columnKeys.enumerated() {
                put(.text(columnTitles[columnKey] ?? ""), row: 0, column: offset + columnOffset)
            }
        }
        for (row, rowKey) in rowKeys.enumerated() {
            if usesLeftColumn { put(.text(rowTitles[rowKey] ?? ""), row: row + rowOffset, column: 0) }
            for (column, columnKey) in columnKeys.enumerated() {
                let result = function.result(of: numbers[key(rowKey, columnKey)] ?? [])
                put(result.map(CellValue.number) ?? .empty, row: row + rowOffset, column: column + columnOffset)
            }
        }
        sheets[target].spills = [:]
        recalculate()
        return true
    }
}
