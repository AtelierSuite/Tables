import Foundation
import TablesEngine
import UniformTypeIdentifiers

/// The workbook operations Shortcuts actions perform, kept free of App Intents
/// so they can be tested and reused. Every operation takes the workbook it
/// works on and validates its arguments up front, so a shortcut either does
/// all of what it was asked or reports why it could not.
enum WorkbookAutomation {
    enum Failure: Error, Equatable, LocalizedError {
        case unreadable
        case sheetNotFound(String)
        case invalidCell(String)
        case invalidRange(String)
        case invalidColumn(String)
        case lastSheet
        case outsideSheet(String)
        case noSaveLocation
        case noWorkbooks
        case unsortable(SortFailure)

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return String(localized: "Automation.Error.Unreadable")
            case .sheetNotFound(let name):
                return String(format: String(localized: "Automation.Error.SheetNotFound"), name)
            case .invalidCell(let text):
                return String(format: String(localized: "Automation.Error.InvalidCell"), text)
            case .invalidRange(let text):
                return String(format: String(localized: "Automation.Error.InvalidRange"), text)
            case .invalidColumn(let text):
                return String(format: String(localized: "Automation.Error.InvalidColumn"), text)
            case .lastSheet:
                return String(localized: "Automation.Error.LastSheet")
            case .outsideSheet(let text):
                return String(format: String(localized: "Automation.Error.OutsideSheet"), text)
            case .noSaveLocation:
                return String(localized: "Automation.Error.NoSaveLocation")
            case .noWorkbooks:
                return String(localized: "Automation.Error.NoWorkbooks")
            case .unsortable(.mergedCells):
                return String(localized: "Sort.Failed.MergedCells")
            case .unsortable(.arrayFormula):
                return String(localized: "Sort.Failed.ArrayFormula")
            }
        }
    }

    enum Format: String, CaseIterable, Sendable {
        /// `.xlsm` is chosen by a file's own extension, never offered: it is
        /// how a macro workbook saved back to its file keeps its macros.
        case xlsx, xlsm, csv, tsv

        var type: UTType {
            switch self {
            case .xlsx: return .openXMLWorkbook
            case .xlsm: return .macroEnabledWorkbook
            case .csv: return .commaSeparatedText
            case .tsv: return .tabSeparatedText
            }
        }

        var fileExtension: String { rawValue }
    }

    // MARK: - Files

    /// Reads a workbook from a file's contents: an Excel workbook, or comma or
    /// tab separated text.
    static func read(_ data: Data, filename: String) throws -> Workbook {
        let name = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension.lowercased()
        guard !data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]), !["xls", "xlsb", "ods", "numbers"].contains(ext) else { throw Failure.unreadable }
        if data.starts(with: [0x50, 0x4B]) || ext == "xlsx" || ext == "xlsm" {
            do {
                return try XLSXReader.workbook(from: data)
            } catch {
                throw Failure.unreadable
            }
        }
        guard !data.isEmpty || ext == "csv" || ext == "tsv" else { throw Failure.unreadable }
        return CSVCodec.workbook(from: data, sheetName: name.isEmpty ? Workbook.defaultSheetName(1) : name)
    }

    /// Writes a workbook out. Delimited text holds one sheet: the named one,
    /// or the first.
    static func write(_ workbook: Workbook, as format: Format, sheet: String? = nil) throws -> Data {
        switch format {
        case .xlsx: return try XLSXWriter.data(from: workbook)
        case .xlsm: return try XLSXWriter.data(from: workbook, macroEnabled: true)
        case .csv: return CSVCodec.data(from: workbook.sheets[try sheetIndex(sheet, in: workbook)])
        case .tsv: return CSVCodec.data(from: workbook.sheets[try sheetIndex(sheet, in: workbook)], delimiter: "\t")
        }
    }

    // MARK: - Addressing

    /// The sheet with a name, compared without regard to case; with no name,
    /// the first visible sheet.
    static func sheetIndex(_ name: String?, in workbook: Workbook) throws -> Int {
        let trimmed = name?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !trimmed.isEmpty else {
            return workbook.sheets.firstIndex { !$0.isHidden && !$0.isChartSheet } ?? 0
        }
        guard let index = workbook.sheets.firstIndex(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else { throw Failure.sheetNotFound(trimmed) }
        return index
    }

    static func address(_ text: String) throws -> CellAddress {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let address = CellAddress(a1: trimmed), address.row <= SheetLimits.maxRow,
              address.column <= SheetLimits.maxColumn else { throw Failure.invalidCell(trimmed) }
        return address
    }

    /// A range such as `A1:C10`, a single cell, or whole columns or rows
    /// (`B:D`, `2:5`), which reach as far as the sheet's contents.
    static func range(_ text: String, in sheet: Worksheet) throws -> CellRange {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let node = try? FormulaParser.parse(trimmed) else { throw Failure.invalidRange(trimmed) }
        let box: CellRange
        switch node {
        case .reference(nil, let address): box = CellRange(address)
        case .range(nil, let start, let end): box = CellRange(start: start, end: end).normalized
        default: throw Failure.invalidRange(trimmed)
        }
        // Whole lines stop at the sheet's edge rather than Excel's.
        let lastRow = box.end.row == SheetLimits.maxRow ? max(box.start.row, sheet.rowCount - 1) : box.end.row
        let lastColumn = box.end.column == SheetLimits.maxColumn
            ? max(box.start.column, sheet.columnCount - 1) : box.end.column
        return CellRange(start: box.start, end: CellAddress(row: lastRow, column: lastColumn))
    }

    /// A column given as letters (`C`) or a one-based number (`3`).
    static func column(_ text: String) throws -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let number = Int(trimmed), number >= 1, number - 1 <= SheetLimits.maxColumn { return number - 1 }
        guard let index = CellAddress.columnIndex(trimmed), index <= SheetLimits.maxColumn else {
            throw Failure.invalidColumn(trimmed)
        }
        return index
    }

    // MARK: - Reading

    /// A cell's value, as the grid shows it — dates as dates, currency with its
    /// symbol — so it reads the same in a shortcut as in the sheet.
    static func displayText(of cell: Cell) -> String {
        CellFormatter.displayText(for: cell)
    }

    static func cell(at address: CellAddress, sheet: Int, in workbook: Workbook) -> Cell {
        workbook.sheets[sheet][address]
    }

    /// The rows of a range, each a list of the cells' displayed text.
    static func rows(_ range: CellRange, sheet: Int, in workbook: Workbook) -> [[String]] {
        let source = workbook.sheets[sheet]
        return range.rowRange.map { row in
            range.columnRange.map { column in displayText(of: source[CellAddress(row: row, column: column)]) }
        }
    }

    /// The extent of a sheet's contents: from A1 to the last cell holding anything.
    static func usedRange(of sheet: Worksheet) -> CellRange {
        let filled = sheet.cells.filter { !$0.value.isBlank }.keys
        let lastRow = filled.map(\.row).max() ?? 0
        let lastColumn = filled.map(\.column).max() ?? 0
        return CellRange(start: CellAddress(row: 0, column: 0), end: CellAddress(row: lastRow, column: lastColumn))
    }

    /// The one-based number of the last row holding anything — a value or a
    /// formula — in `column`, or anywhere in the sheet when no column is given.
    /// Cells that only carry formatting don't count. An empty sheet or column
    /// gives 0.
    static func lastRow(in sheet: Worksheet, column: Int? = nil) -> Int {
        let rows = sheet.cells.lazy
            .filter { !$0.value.isBlank && (column == nil || $0.key.column == column) }
            .map(\.key.row)
        return rows.max().map { $0 + 1 } ?? 0
    }

    /// Rows whose cell in `column` meets a `COUNTIF`-style condition such as
    /// `>100`, `apple*` or `<>done`.
    static func findRows(where column: Int, matches condition: String, sheet: Int, in workbook: Workbook)
        -> [[String]] {
        let source = workbook.sheets[sheet]
        let used = usedRange(of: source)
        let criterion = FormulaCriterion(.text(condition))
        return used.rowRange.compactMap { row in
            guard criterion.matches(source[CellAddress(row: row, column: column)].value) else { return nil }
            return used.columnRange.map { displayText(of: source[CellAddress(row: row, column: $0)]) }
        }
    }

    /// The rows below the heading row whose cell in `column` meets a
    /// `COUNTIF`-style condition, numbered from 0.
    static func matchingRows(where column: Int, matches condition: String, in sheet: Worksheet, below heading: Int?)
        -> [Int] {
        let criterion = FormulaCriterion(.text(condition))
        return usedRange(of: sheet).rowRange.filter { row in
            row > (heading ?? -1) && criterion.matches(sheet[CellAddress(row: row, column: column)].value)
        }
    }

    /// A row written out with its number and each value's heading and
    /// column letter, so a cell in it can be addressed afterwards.
    static func described(row: Int, in sheet: Worksheet, headers: [String]) -> String {
        let used = usedRange(of: sheet)
        let pairs = used.columnRange.compactMap { column -> String? in
            let value = displayText(of: sheet[CellAddress(row: row, column: column)])
            guard !value.isEmpty else { return nil }
            let letter = CellAddress.columnName(column)
            let heading = column < headers.count ? headers[column] : ""
            return (heading.isEmpty ? letter : heading + " (" + letter + ")") + ": " + value
        }
        return String(localized: "Intent.FindInSpreadsheet.Row \(row + 1)") + " — " + pairs.joined(separator: ", ")
    }

    /// The row a sheet's headings are taken to be on: among its first few
    /// rows, the first with two or more cells all holding text and something
    /// below it, so a title above the headings is passed over; otherwise its
    /// first row holding anything. Nil for an empty sheet.
    static func headerRow(of sheet: Worksheet) -> Int? {
        var rows: [Int: [Cell]] = [:]
        for (address, cell) in sheet.cells where !cell.isBlank { rows[address.row, default: []].append(cell) }
        let ordered = rows.keys.sorted()
        let headed = ordered.prefix(10).dropLast().first { row in
            let cells = rows[row] ?? []
            return cells.count >= 2 && cells.allSatisfy {
                if case .text = $0.value { return $0.formula == nil }
                return false
            }
        }
        return headed ?? ordered.first
    }

    /// The headings of a sheet's columns, from its header row to the last
    /// column in use.
    static func headers(of sheet: Worksheet) -> [String] {
        guard let row = headerRow(of: sheet) else { return [] }
        let lastColumn = usedRange(of: sheet).end.column
        return (0...lastColumn).map { displayText(of: sheet[CellAddress(row: row, column: $0)]) }
    }

    /// Lays out a row's values under a sheet's headings. An entry written as
    /// `Heading: value` (or `Heading = value`, either in full width) goes under
    /// the column with that heading; the rest fill the remaining columns from the left, in order.
    static func rowValues(for entries: [String], headers: [String]) -> [String] {
        var placed: [Int: String] = [:]
        var loose: [String] = []
        for entry in entries {
            if let separator = entry.firstIndex(where: { ":=：＝".contains($0) }) {
                let label = String(entry[..<separator])
                if let column = heading(label, in: headers, skipping: Set(placed.keys)) {
                    placed[column] = entry[entry.index(after: separator)...].trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            loose.append(entry.trimmingCharacters(in: .whitespaces))
        }
        var row: [String] = []
        var column = 0
        var remaining = loose[...]
        while column < max(headers.count, placed.keys.max().map { $0 + 1 } ?? 0) || !remaining.isEmpty {
            if let value = placed[column] {
                row.append(value)
            } else {
                row.append(remaining.popFirst() ?? "")
            }
            column += 1
        }
        while row.last?.isEmpty == true { row.removeLast() }
        return row
    }

    /// A column given by its heading, letters or one-based number.
    static func column(_ text: String, headers: [String]) throws -> Int {
        // No prefix match here, where `AB` could equally be a column's letters.
        if let index = heading(text, in: headers, byPrefix: false) { return index }
        return try column(text.trimmingCharacters(in: .whitespaces))
    }

    /// The column whose heading a label names: the same apart from case and
    /// width, then apart from a bracketed note such as a unit, then the one
    /// heading that starts with it.
    static func heading(_ label: String, in headers: [String], skipping taken: Set<Int> = [], byPrefix: Bool = true)
        -> Int? {
        let key = headingKey(label)
        guard !key.isEmpty else { return nil }
        let open = headers.indices.filter { !taken.contains($0) }
        let keys = Dictionary(uniqueKeysWithValues: open.map { ($0, headingKey(headers[$0])) })
        if let exact = open.first(where: { keys[$0] == key }) { return exact }
        let bare = headingKey(label, droppingNotes: true)
        if let noted = open.first(where: { headingKey(headers[$0], droppingNotes: true) == bare && !bare.isEmpty }) {
            return noted
        }
        let starting = open.filter { keys[$0]?.hasPrefix(key) == true }
        return byPrefix && key.count >= 2 && starting.count == 1 ? starting[0] : nil
    }

    private static func headingKey(_ text: String, droppingNotes: Bool = false) -> String {
        var folded = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
        if droppingNotes {
            folded = folded.replacingOccurrences(of: #"\s*[(\[][^)\]]*[)\]]"#, with: "", options: .regularExpression)
        }
        return folded.trimmingCharacters(in: .whitespaces)
    }

    /// Rows written out with their headings, as `Heading: value` pairs, so
    /// they read on their own.
    static func labelled(_ rows: [[String]], headers: [String]) -> [String] {
        rows.map { line in
            line.enumerated().compactMap { column, value in
                guard !value.isEmpty else { return nil }
                let heading = column < headers.count ? headers[column] : ""
                return heading.isEmpty ? CellAddress.columnName(column) + ": " + value : heading + ": " + value
            }.joined(separator: ", ")
        }
    }

    /// Works a formula out against a workbook without changing it.
    static func evaluate(_ formula: String, sheet: Int, in workbook: Workbook) -> CellValue {
        let body = formula.hasPrefix("=") ? String(formula.dropFirst()) : formula
        return CalculationEngine.preview(formula: body, in: workbook, sheetIndex: sheet)
    }

    // MARK: - Changing

    /// Something to put in a cell: text entered as if typed, or a value as it
    /// is, which no regional setting can read differently.
    enum CellEntry: Equatable, Sendable {
        case typed(String)
        case value(CellValue)

        func cell(replacing existing: Cell) -> Cell {
            switch self {
            case .typed(let text): return CellInputParser.cell(from: text, replacing: existing)
            case .value(let value):
                var cell = Cell(value: value, formula: nil, style: existing.styleWithoutRuns)
                cell.style.hasQuotePrefix = false
                return cell
            }
        }
    }

    /// Enters a block of cells from `start` rightwards and down, leaving
    /// alone those whose entry is nil. Returns the range it covers.
    @discardableResult
    static func enter(_ rows: [[CellEntry?]], at start: CellAddress, sheet: Int, in workbook: inout Workbook) throws
        -> CellRange {
        let width = rows.map(\.count).max() ?? 0
        let end = CellAddress(row: start.row + max(rows.count, 1) - 1, column: start.column + max(width, 1) - 1)
        try grow(&workbook.sheets[sheet], toReach: end)
        for (row, line) in rows.enumerated() {
            for (column, entry) in line.enumerated() {
                guard let entry else { continue }
                let address = CellAddress(row: start.row + row, column: start.column + column)
                workbook.sheets[sheet][address] = entry.cell(replacing: workbook.sheets[sheet][address])
            }
        }
        workbook.recalculate()
        return CellRange(start: start, end: end)
    }

    /// Inserts empty rows or columns before a line, numbered from 0, with
    /// formulas and charts following the cells they point at.
    static func insertLines(_ count: Int, at line: Int, axis: FormulaReferenceShifter.Axis, sheet: Int,
                            in workbook: inout Workbook) throws {
        let source = workbook.sheets[sheet]
        let (total, limit) = axis == .row
            ? (source.rowCount, Worksheet.maximumRowCount) : (source.columnCount, Worksheet.maximumColumnCount)
        guard line <= total, total + count <= limit else { throw Failure.outsideSheet(name(of: line, axis: axis)) }
        let snapshot = workbook
        if axis == .row {
            workbook.sheets[sheet].insertRows(count, at: line)
        } else {
            workbook.sheets[sheet].insertColumns(count, at: line)
        }
        workbook.chartsFollow(.insert(index: line, count: count), axis: axis, on: source.id, before: snapshot)
        workbook.recalculate()
    }

    /// Deletes rows or columns, numbered from 0, leaving at least one.
    static func deleteLines(_ lines: ClosedRange<Int>, axis: FormulaReferenceShifter.Axis, sheet: Int,
                            in workbook: inout Workbook) throws {
        let source = workbook.sheets[sheet]
        let total = axis == .row ? source.rowCount : source.columnCount
        guard lines.upperBound < total, lines.count < total else {
            throw Failure.outsideSheet(name(of: lines.upperBound, axis: axis))
        }
        let snapshot = workbook
        if axis == .row {
            workbook.sheets[sheet].removeRows(lines)
        } else {
            workbook.sheets[sheet].removeColumns(lines)
        }
        workbook.chartsFollow(.remove(range: lines), axis: axis, on: source.id, before: snapshot)
        workbook.recalculate()
    }

    private static func name(of line: Int, axis: FormulaReferenceShifter.Axis) -> String {
        axis == .row ? String(line + 1) : CellAddress.columnName(line)
    }

    /// Enters text into a cell as if typed: numbers, dates and formulas
    /// (starting with `=`) are read as such, everything else is text.
    static func setCell(_ text: String, at address: CellAddress, sheet: Int, in workbook: inout Workbook) throws {
        try grow(&workbook.sheets[sheet], toReach: address)
        let existing = workbook.sheets[sheet][address]
        workbook.sheets[sheet][address] = CellInputParser.cell(from: text, replacing: existing)
        workbook.recalculate()
    }

    /// Adds a row below the last one holding anything, and returns its number.
    @discardableResult
    static func appendRow(_ values: [String], sheet: Int, in workbook: inout Workbook) throws -> Int {
        let source = workbook.sheets[sheet]
        let hasContent = source.cells.values.contains { !$0.isBlank }
        let row = hasContent ? usedRange(of: source).end.row + 1 : 0
        for (column, value) in values.enumerated() {
            let address = CellAddress(row: row, column: column)
            try grow(&workbook.sheets[sheet], toReach: address)
            let existing = workbook.sheets[sheet][address]
            workbook.sheets[sheet][address] = CellInputParser.cell(from: value, replacing: existing)
        }
        workbook.recalculate()
        return row + 1
    }

    /// Adds a record to a sheet's list: above its totals row when it has
    /// one, so the totals take it in, and inside a table that ends there.
    /// Columns left empty whose row above holds a formula get that formula,
    /// filled down. Returns the new row's one-based number.
    static func addRecord(_ values: [String], sheet index: Int, in workbook: inout Workbook) throws -> Int {
        let row = try addRecord(values.map { $0.isEmpty ? nil : .typed($0) }, sheet: index, in: &workbook)
        workbook.recalculate()
        return row
    }

    /// The same for entries of any kind, nil for a column left empty,
    /// without working the workbook's formulas out again.
    static func addRecord(_ values: [CellEntry?], sheet index: Int, in workbook: inout Workbook) throws -> Int {
        let source = workbook.sheets[index]
        let heading = headerRow(of: source)
        let hasContent = source.cells.values.contains { !$0.isBlank }
        let last = usedRange(of: source).end.row
        var row = hasContent ? last + 1 : 0
        if hasContent, let totals = totalsRow(in: source, last: last, below: heading) {
            let snapshot = workbook
            workbook.sheets[index].insertRows(1, at: totals)
            workbook.chartsFollow(.insert(index: totals, count: 1), axis: .row, on: source.id, before: snapshot)
            // Totals ending on the row above now end on the new one.
            for (address, _) in source.cells where address.row >= totals && address.row <= last {
                let target = CellAddress(row: address.row + 1, column: address.column)
                guard let formula = workbook.sheets[index][target].formula else { continue }
                var text = Array("=" + formula)
                for ref in Self.totalRanges(formula, above: totals, sheet: source.name).reversed() {
                    let token = String(text[ref.range])
                    let updated = token.dropLast(String(totals).count) + String(totals + 1)
                    text.replaceSubrange(ref.range, with: updated)
                }
                workbook.sheets[index].cells[target]?.formula = String(text.dropFirst())
            }
            row = totals
        } else if hasContent {
            try grow(&workbook.sheets[index], toReach: CellAddress(row: row, column: 0))
            for table in workbook.sheets[index].tableFormats.indices
            where workbook.sheets[index].tableFormats[table].range.end.row == last
                && workbook.sheets[index].tableFormats[table].totalsRowCount == 0 {
                workbook.sheets[index].tableFormats[table].range.end.row = row
            }
        }
        let width = max(values.count, usedRange(of: workbook.sheets[index]).end.column + 1)
        for column in 0..<width {
            let address = CellAddress(row: row, column: column)
            try grow(&workbook.sheets[index], toReach: address)
            let existing = workbook.sheets[index][address]
            if let entry = column < values.count ? values[column] : nil {
                workbook.sheets[index][address] = entry.cell(replacing: existing)
            } else if row - 1 > (heading ?? -1),
                      let formula = workbook.sheets[index][CellAddress(row: row - 1, column: column)].formula {
                var filled = existing
                filled.formula = FormulaReferenceShifter.translated(formula, rowDelta: 1, columnDelta: 0)
                filled.style = workbook.sheets[index][CellAddress(row: row - 1, column: column)].style
                workbook.sheets[index][address] = filled
            }
        }
        return row + 1
    }

    /// The row a list's totals sit on: a table's totals row, or a last row
    /// that sums, counts or averages a range above it.
    private static func totalRanges(_ formula: String, above row: Int, sheet: String) -> [FormulaReferenceScanner.Reference] {
        FormulaReferenceScanner.references(in: "=" + formula).filter {
            ($0.sheetName ?? sheet).caseInsensitiveCompare(sheet) == .orderedSame
                && $0.cells.end.row == row - 1 && $0.cells.start.row < row - 1
        }
    }

    private static func totalsRow(in sheet: Worksheet, last: Int, below heading: Int?) -> Int? {
        if let table = sheet.tableFormats.first(where: {
            $0.totalsRowCount > 0 && $0.range.end.row == last && $0.range.start.row <= last
        }) {
            return table.range.end.row - table.totalsRowCount + 1
        }
        // With one record, a total over it would move rather than grow.
        guard last - 2 > (heading ?? -1) else { return nil }
        let aggregates = ["SUM(", "SUBTOTAL(", "AGGREGATE(", "AVERAGE(", "COUNT(", "COUNTA(", "MIN(", "MAX("]
        let totals = sheet.cells.contains { address, cell in
            guard address.row == last, let formula = cell.formula?.uppercased(), formula.contains(":") else { return false }
            return aggregates.contains { formula.contains($0) } && !totalRanges(formula, above: last, sheet: sheet.name).isEmpty
        }
        return totals ? last : nil
    }

    /// Empties a range's cells, keeping their formatting.
    static func clear(_ range: CellRange, sheet: Int, in workbook: inout Workbook) {
        for address in workbook.sheets[sheet].storedAddresses(in: range) {
            var cell = workbook.sheets[sheet][address]
            cell.value = .empty
            cell.formula = nil
            cell.isSpilled = false
            workbook.sheets[sheet][address] = cell
        }
        workbook.recalculate()
    }

    /// Enters text into every cell of a range as if typed, each cell keeping
    /// its own formatting. A formula is entered as Excel enters one into a
    /// whole selection: as written in the range's first cell, with relative
    /// references moving along from there.
    static func fill(_ range: CellRange, with text: String, sheet: Int, in workbook: inout Workbook) throws {
        let box = range.normalized
        try grow(&workbook.sheets[sheet], toReach: box.end)
        box.forEachAddress { address in
            var cell = CellInputParser.cell(from: text, replacing: workbook.sheets[sheet][address])
            if let formula = cell.formula {
                cell.formula = FormulaReferenceShifter.translated(
                    formula, rowDelta: address.row - box.start.row, columnDelta: address.column - box.start.column)
            }
            workbook.sheets[sheet][address] = cell
        }
        workbook.recalculate()
    }

    /// Copies one cell — value, formula and formatting — into every cell of a
    /// range, its relative references moving as a fill or paste moves them.
    static func fill(_ range: CellRange, from source: CellAddress, sheet: Int, in workbook: inout Workbook) throws {
        let box = range.normalized
        try grow(&workbook.sheets[sheet], toReach: box.end)
        var original = workbook.sheets[sheet][source]
        original.isSpilled = false
        original.arrayExtent = nil
        original.savedResultInputs = nil
        box.forEachAddress { address in
            var cell = original
            if let formula = original.formula {
                cell.formula = FormulaReferenceShifter.translated(
                    formula, rowDelta: address.row - source.row, columnDelta: address.column - source.column)
            }
            workbook.sheets[sheet][address] = cell
        }
        workbook.recalculate()
    }

    /// Sorts a range's rows by one of its columns, as the app's own sort does:
    /// cells move whole, and formulas follow their rows.
    static func sort(
        _ range: CellRange, by column: Int, ascending: Bool, hasHeader: Bool, sheet: Int, in workbook: inout Workbook
    ) throws {
        guard range.columnRange.contains(column) else {
            throw Failure.invalidColumn(CellAddress.columnName(column))
        }
        do {
            try workbook.sheets[sheet].sortRows(
                in: range, by: [SortKey(column: column, isAscending: ascending)], hasHeader: hasHeader)
        } catch {
            throw Failure.unsortable(error)
        }
        workbook.recalculate()
    }

    @discardableResult
    static func addSheet(named name: String?, in workbook: inout Workbook) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespaces)
        let id = workbook.addSheet(named: trimmed?.isEmpty == false ? trimmed : nil)
        return workbook.sheets.first { $0.id == id }?.name ?? ""
    }

    @discardableResult
    static func renameSheet(_ sheet: Int, to name: String, in workbook: inout Workbook) -> String {
        workbook.renameSheet(workbook.sheets[sheet].id, to: name)
        workbook.recalculate()
        return workbook.sheets[sheet].name
    }

    static func deleteSheet(_ sheet: Int, in workbook: inout Workbook) throws {
        guard workbook.removeSheet(workbook.sheets[sheet].id) else { throw Failure.lastSheet }
        workbook.recalculate()
    }

    /// One workbook holding every sheet of the given ones, in order: the
    /// first workbook with copies of the others' sheets added after its own.
    static func combine(_ workbooks: [Workbook]) throws -> Workbook {
        guard !workbooks.isEmpty else { throw Failure.noWorkbooks }
        return Workbook.combining(workbooks)
    }

    /// Widens a sheet so an address fits, within the app's grid limits.
    private static func grow(_ sheet: inout Worksheet, toReach address: CellAddress) throws {
        guard address.row < Worksheet.maximumRowCount, address.column < Worksheet.maximumColumnCount else {
            throw Failure.outsideSheet(address.a1)
        }
        sheet.rowCount = max(sheet.rowCount, address.row + 1)
        sheet.columnCount = max(sheet.columnCount, address.column + 1)
    }
}
