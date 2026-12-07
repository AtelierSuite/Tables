import Foundation

/// A What-If data table: a block of results, each the value a formula takes
/// with one or two input cells set to the values along the block's edges.
public struct WhatIfTable: Hashable, Sendable {
    /// The results, without the values and formulas around them.
    public var results: CellRange
    /// The cell the values in the row above the results are put into.
    public var rowInput: CellAddress?
    /// The cell the values in the column left of the results are put into.
    public var columnInput: CellAddress?

    init?(attributes: [String: String]) {
        guard let range = attributes["ref"].flatMap(CellRange.init(a1Range:)),
              let first = attributes["r1"].flatMap(CellAddress.init(a1:)) else { return nil }
        results = range.normalized
        let isOn: (String) -> Bool = { ["1", "true"].contains(attributes[$0] ?? "") }
        if isOn("dt2D") {
            guard let second = attributes["r2"].flatMap(CellAddress.init(a1:)) else { return nil }
            rowInput = first
            columnInput = second
        } else if isOn("dtr") {
            rowInput = first
        } else {
            columnInput = first
        }
        guard results.start.row > 0, results.start.column > 0 else { return nil }
    }

    var attributes: [String: String] {
        var attributes = ["ref": results.a1]
        if let rowInput, let columnInput {
            attributes["dt2D"] = "1"
            attributes["dtr"] = "1"
            attributes["r1"] = rowInput.a1
            attributes["r2"] = columnInput.a1
        } else if let rowInput {
            attributes["dtr"] = "1"
            attributes["r1"] = rowInput.a1
        } else if let columnInput {
            attributes["r1"] = columnInput.a1
        }
        return attributes
    }
}

extension WhatIfTable {
    /// The results with the row and column of values and formulas heading them.
    var block: CellRange {
        CellRange(start: CellAddress(row: results.start.row - 1, column: results.start.column - 1), end: results.end)
    }
}

extension Worksheet {
    /// Forgets the data tables with any cell in `range`, which an edit there has rearranged.
    mutating func removeDataTables(touching range: CellRange) {
        guard !dataTables.isEmpty else { return }
        for table in whatIfTables where table.block.intersects(range) {
            dataTables.removeValue(forKey: table.results.start)
        }
    }

    /// The sheet's data tables, by the first cell of their results.
    public var whatIfTables: [WhatIfTable] {
        dataTables.keys.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
            .compactMap { dataTables[$0].flatMap(WhatIfTable.init(attributes:)) }
    }
}

extension Workbook {
    /// Makes `range` a data table, as Excel's Data Table does: its first row
    /// and column hold the values to try and the formulas to work out, and
    /// the rest fills with results. With only `columnInput`, the values run
    /// down the first column and the formulas across the first row; with only
    /// `rowInput`, the other way round; with both, the one formula is in the
    /// corner. False when the block is too small or part of it is in the way.
    @discardableResult
    public mutating func addDataTable(
        over range: CellRange, rowInput: CellAddress?, columnInput: CellAddress?, on sheetID: Worksheet.ID
    ) -> Bool {
        let box = range.normalized
        guard let index = index(of: sheetID), rowInput != nil || columnInput != nil,
              box.start.row < box.end.row, box.start.column < box.end.column,
              sheets[index].contains(box.end) else { return false }
        let results = CellRange(
            start: CellAddress(row: box.start.row + 1, column: box.start.column + 1), end: box.end)
        guard ![rowInput, columnInput].compactMap({ $0 }).contains(where: results.contains),
              !sheets[index].mergedRanges.contains(where: { $0.intersects(results) }),
              !sheets[index].hasArrayFormula(reaching: results),
              !sheets[index].whatIfTables.contains(where: { $0.results.intersects(results) }) else { return false }
        for address in sheets[index].storedAddresses(in: results) {
            sheets[index][address].formula = nil
            sheets[index][address].value = .empty
            sheets[index][address].richText = nil
        }
        var table = WhatIfTable(attributes: ["ref": results.a1, "r1": "A1"])
        table?.rowInput = rowInput
        table?.columnInput = columnInput
        guard let table else { return false }
        sheets[index].dataTables[results.start] = table.attributes
        recalculate()
        return true
    }

    /// Works out every data table again. Each result takes a recalculation of
    /// the workbook, so one that would take too long keeps the values it has.
    /// True when any result changed.
    mutating func recalculateDataTables() -> Bool {
        let formulas = sheets.reduce(0) { $0 + $1.cells.values.count(where: { $0.formula != nil }) }
        var changed = false
        for index in sheets.indices {
            for table in sheets[index].whatIfTables {
                let results = table.results
                let passes = table.rowInput != nil && table.columnInput != nil
                    ? Int64(results.rowRange.count) * Int64(results.columnRange.count)
                    : Int64(table.columnInput != nil ? results.rowRange.count : results.columnRange.count)
                guard passes <= 2_000_000, passes * Int64(max(formulas, 1)) <= 2_000_000 else { continue }
                var trial = self
                for sheet in trial.sheets.indices { trial.sheets[sheet].dataTables = [:] }
                let sheet = sheets[index]
                func value(row: Int, column: Int) -> CellValue {
                    sheet[CellAddress(row: row, column: column)].value
                }
                func put(_ value: CellValue, at input: CellAddress) {
                    var cell = trial.sheets[index][input]
                    cell.formula = nil
                    cell.value = value
                    trial.sheets[index][input] = cell
                }
                func keep(_ value: CellValue, at address: CellAddress) {
                    guard heads.contains(address.row) || heads.contains(-address.column - 1) else { return }
                    guard sheets[index][address].value != value || sheets[index][address].formula != nil else { return }
                    sheets[index][address].value = value
                    sheets[index][address].formula = nil
                    changed = true
                }
                let top = results.start.row - 1, left = results.start.column - 1
                // Results with nothing heading them keep what the file came with.
                var heads = Set<Int>()
                if table.rowInput != nil, table.columnInput != nil {
                    if !sheet[CellAddress(row: top, column: left)].isBlank {
                        heads.formUnion(results.rowRange)
                    }
                } else if table.columnInput != nil {
                    for column in results.columnRange where !sheet[CellAddress(row: top, column: column)].isBlank {
                        heads.insert(-column - 1)
                    }
                } else {
                    for row in results.rowRange where !sheet[CellAddress(row: row, column: left)].isBlank {
                        heads.insert(row)
                    }
                }
                guard !heads.isEmpty else { continue }
                if let rowInput = table.rowInput, let columnInput = table.columnInput {
                    for row in results.rowRange {
                        for column in results.columnRange {
                            put(value(row: top, column: column), at: rowInput)
                            put(value(row: row, column: left), at: columnInput)
                            let solved = CalculationEngine.recalculated(trial)
                            keep(solved.sheets[index][CellAddress(row: top, column: left)].value,
                                 at: CellAddress(row: row, column: column))
                        }
                    }
                } else if let columnInput = table.columnInput {
                    for row in results.rowRange {
                        put(value(row: row, column: left), at: columnInput)
                        let solved = CalculationEngine.recalculated(trial)
                        for column in results.columnRange {
                            keep(solved.sheets[index][CellAddress(row: top, column: column)].value,
                                 at: CellAddress(row: row, column: column))
                        }
                    }
                } else if let rowInput = table.rowInput {
                    for column in results.columnRange {
                        put(value(row: top, column: column), at: rowInput)
                        let solved = CalculationEngine.recalculated(trial)
                        for row in results.rowRange {
                            keep(solved.sheets[index][CellAddress(row: row, column: left)].value,
                                 at: CellAddress(row: row, column: column))
                        }
                    }
                }
            }
        }
        return changed
    }
}
