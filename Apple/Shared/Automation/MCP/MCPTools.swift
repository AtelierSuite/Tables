import Foundation
import TablesEngine

/// A workbook open in the app, as it was when it was asked for.
struct MCPWorkbook: Sendable {
    var id: ObjectIdentifier
    var name: String
    var path: String?
    var workbook: Workbook
    var activeSheetID: Worksheet.ID?
    var selection: CellRange?
    var isInFront = false
    var hasUnsavedChanges = false
}

struct MCPRecentWorkbook: Sendable {
    var name: String
    var path: String
    var sheetNames: [String]
}

/// What a change touches, for the host to refuse what the file can't keep.
enum MCPChange: Sendable {
    case cells
    case formatting(FormattingKinds, Worksheet.ID)
    case lines(Worksheet.ID)
    case sheets
}

/// The app the tools work in.
@MainActor
protocol MCPWorkbookHost: AnyObject, Sendable {
    var isReadOnly: Bool { get }
    /// The folders `open(path:)` opens workbooks from.
    var folders: [String] { get }
    func openWorkbooks() -> [MCPWorkbook]
    func recentWorkbooks() -> [MCPRecentWorkbook]
    func open(_ recent: MCPRecentWorkbook) async throws -> MCPWorkbook
    /// Opens a workbook inside one of the folders, or gives nil when the
    /// path leads anywhere else.
    func open(path: String) async throws -> MCPWorkbook?
    func create() throws -> MCPWorkbook
    /// Throws `MCPTools.StepUnfinished`, as `edit` does, while one of the person's undo steps is open.
    func save(_ id: ObjectIdentifier) async throws
    /// Makes a change as one undoable step, or throws and leaves the workbook as it was.
    func edit<T>(_ id: ObjectIdentifier, _ kind: MCPChange, _ change: (inout Workbook) throws -> T) throws -> T
    /// Gives an open undo step a moment to finish.
    func letStepFinish() async throws
}

struct MCPTools: Sendable {
    let host: any MCPWorkbookHost

    struct Failure: LocalizedError {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// The person's last change is still being finished, so nothing was done.
    struct StepUnfinished: Error {}

    static let instructions = """
        Tables is a spreadsheet app. These tools read and change the workbooks open in it, on this Mac. \
        Start with list_workbooks to see the workbooks, their sheets and column headings. \
        Changes appear in the window straight away and the person can undo each one. \
        Prefer calculate with a formula over adding numbers up yourself.
        """

    static let readLimit = 5_000
    static let writeLimit = 50_000
    static let rowLimit = 500
    static let matchLimit = 200
    static let headingLimit = 50
    static let patience = Duration.seconds(2)

    typealias Arguments = [String: JSONValue]

    /// Starts over whenever the person's change is unfinished, so what they did meanwhile is taken into account.
    func call(_ tool: Tool, _ arguments: Arguments, patience: Duration = patience) async throws -> JSONValue {
        try tool.check(arguments)
        let deadline = ContinuousClock.now + patience
        while true {
            do {
                return try await run(tool, arguments)
            } catch is StepUnfinished {
                guard ContinuousClock.now < deadline else {
                    throw Failure("The person is in the middle of a change to this workbook. Try again in a moment.")
                }
                try await host.letStepFinish()
                try Task.checkCancellation()
            }
        }
    }

    private func run(_ tool: Tool, _ arguments: Arguments) async throws -> JSONValue {
        if tool.changesWorkbooks, await host.isReadOnly {
            throw Failure("Tables is in read-only mode, so \(tool.rawValue) isn't available. "
                + "The person can turn Read-Only Mode off in Tables > Settings > MCP.")
        }
        switch tool {
        case .listWorkbooks: return await listWorkbooks()
        case .openWorkbook: return try await openWorkbook(arguments)
        case .createWorkbook: return Self.summary(of: try await host.create())
        case .saveWorkbook: return try await saveWorkbook(arguments)
        case .readRange: return try await readRange(arguments)
        case .findRows: return try await findRows(arguments)
        case .calculate: return try await calculate(arguments)
        case .writeCells: return try await writeCells(arguments)
        case .appendRows: return try await appendRows(arguments)
        case .fillRange: return try await fillRange(arguments)
        case .clearRange: return try await clearRange(arguments)
        case .sortRange: return try await sortRange(arguments)
        case .formatCells: return try await formatCells(arguments)
        case .insertLines, .deleteLines: return try await changeLines(arguments, inserting: tool == .insertLines)
        case .addSheet, .renameSheet, .deleteSheet: return try await changeSheets(tool, arguments)
        }
    }

    // MARK: - Choosing a workbook and sheet

    @MainActor
    private func target(_ arguments: Arguments) throws -> MCPWorkbook {
        let open = host.openWorkbooks()
        guard let wanted = arguments["workbook"]?.string, !wanted.isEmpty else {
            guard let first = open.first else {
                throw Failure("No workbook is open in Tables. Use open_workbook or create_workbook.")
            }
            guard open.count == 1 else {
                throw Failure("Several workbooks are open. Pass workbook as one of: \(Self.names(of: open)).")
            }
            return first
        }
        let matches = open.filter { Self.matches(wanted, name: $0.name, path: $0.path) }
        guard let match = matches.first else {
            throw Failure("“\(wanted)” isn't open in Tables. Open workbooks: \(Self.names(of: open)). "
                + "list_workbooks shows recent ones that open_workbook can open.")
        }
        guard matches.count == 1 else {
            throw Failure("Several open workbooks are called “\(wanted)”. Pass a path: \(Self.names(of: matches)).")
        }
        return match
    }

    private static func names(of workbooks: [MCPWorkbook]) -> String {
        workbooks.isEmpty ? "none" : workbooks.map { $0.path ?? $0.name }.joined(separator: ", ")
    }

    private static func matches(_ wanted: String, name: String, path: String?) -> Bool {
        if wanted == path { return true }
        return [name, (name as NSString).deletingPathExtension, path.map { ($0 as NSString).lastPathComponent }]
            .contains { $0?.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// The sheet to read: the one named, or the one showing.
    private static func sheetToRead(_ arguments: Arguments, in target: MCPWorkbook) throws -> Int {
        let name = arguments["sheet"]?.string ?? ""
        if name.isEmpty, let index = target.workbook.sheets.firstIndex(where: { $0.id == target.activeSheetID }),
           !target.workbook.sheets[index].isChartSheet { return index }
        return try checked(try WorkbookAutomation.sheetIndex(name, in: target.workbook), in: target.workbook)
    }

    /// The sheet to change, which has to be named when there are several:
    /// the one showing may have changed since the assistant last looked.
    private static func sheetToChange(_ arguments: Arguments, in workbook: Workbook) throws -> Int {
        let name = arguments["sheet"]?.string ?? ""
        guard !name.isEmpty || workbook.sheets.count == 1 else {
            throw Failure("The workbook has several sheets. Pass sheet as one of: "
                + workbook.sheets.map(\.name).joined(separator: ", ") + ".")
        }
        return try checked(try WorkbookAutomation.sheetIndex(name, in: workbook), in: workbook)
    }

    private static func checked(_ index: Int, in workbook: Workbook) throws -> Int {
        guard !workbook.sheets[index].isChartSheet else {
            throw Failure("“\(workbook.sheets[index].name)” is a chart sheet and has no cells.")
        }
        return index
    }

    /// The formula parser takes row and column numbers of any size, so they are held to the sheet's limits here.
    private static func range(_ text: String, in sheet: Worksheet) throws -> CellRange {
        let range = try WorkbookAutomation.range(text, in: sheet)
        guard range.end.row < Worksheet.maximumRowCount, range.end.column < Worksheet.maximumColumnCount else {
            throw WorkbookAutomation.Failure.outsideSheet(text)
        }
        return range
    }

    /// Runs a change to one sheet, all on the main actor, so nothing the
    /// person does can come between choosing the sheet and changing it.
    @MainActor
    private func change(_ arguments: Arguments, _ kind: (Worksheet.ID) -> MCPChange = { _ in .cells },
                        _ body: (Int, inout Workbook) throws -> [String: JSONValue]) throws -> JSONValue {
        let target = try target(arguments)
        let index = try Self.sheetToChange(arguments, in: target.workbook)
        var result = try host.edit(target.id, kind(target.workbook.sheets[index].id)) { try body(index, &$0) }
        result["workbook"] = .string(target.name)
        result["sheet"] = .string(target.workbook.sheets[index].name)
        return .object(result)
    }

    // MARK: - Workbooks

    private func listWorkbooks() async -> JSONValue {
        let open = await host.openWorkbooks()
        let paths = Set(open.compactMap(\.path))
        let recent = await host.recentWorkbooks().filter { !paths.contains($0.path) }
        return [
            "open": .array(open.map(Self.summary)),
            "recent": .array(recent.map {
                ["name": .string($0.name), "path": .string($0.path), "sheets": JSONValue($0.sheetNames)]
            }),
            "folders": JSONValue(await host.folders), "read_only": .bool(await host.isReadOnly),
        ]
    }

    private static func summary(of target: MCPWorkbook) -> JSONValue {
        var summary: [String: JSONValue] = [
            "name": .string(target.name), "in_front": .bool(target.isInFront),
            "unsaved_changes": .bool(target.hasUnsavedChanges),
            "sheets": .array(target.workbook.sheets.map { sheet in
                var entry: [String: JSONValue] = ["name": .string(sheet.name)]
                if sheet.isHidden { entry["hidden"] = true }
                if sheet.isChartSheet {
                    entry["chart_sheet"] = true
                    return .object(entry)
                }
                if sheet.isProtected { entry["protected"] = true }
                if let heading = WorkbookAutomation.headerRow(of: sheet) {
                    entry["used_range"] = .string(WorkbookAutomation.usedRange(of: sheet).a1)
                    entry["heading_row"] = .number(Double(heading + 1))
                    entry["headings"] = headings(of: sheet)
                }
                return .object(entry)
            }),
        ]
        summary["path"] = target.path.map(JSONValue.string)
        if let sheet = target.workbook.sheets.first(where: { $0.id == target.activeSheetID }) {
            summary["showing_sheet"] = .string(sheet.name)
            summary["selection"] = target.selection.map { .string($0.a1) }
        }
        return .object(summary)
    }

    private static func headings(of sheet: Worksheet) -> JSONValue {
        let headings = WorkbookAutomation.headers(of: sheet).prefix(headingLimit).enumerated().filter { !$0.element.isEmpty }
        return .object(Dictionary(uniqueKeysWithValues: headings.map {
            (CellAddress.columnName($0.offset), .string($0.element))
        }))
    }

    private func openWorkbook(_ arguments: Arguments) async throws -> JSONValue {
        let wanted = arguments["workbook"]?.string ?? ""
        let recent = await host.recentWorkbooks().filter { Self.matches(wanted, name: $0.name, path: $0.path) }
        guard let match = recent.first else {
            if MCPFolder.isPath(wanted), let opened = try await host.open(path: wanted) { return Self.summary(of: opened) }
            throw Failure("“\(wanted)” isn't among the workbooks opened recently in Tables, or a file in one of the "
                + "folders it allows. The person can open it in Tables themselves, or add its folder in "
                + "Tables > Settings > MCP.")
        }
        guard recent.count == 1 else {
            throw Failure("Several recent workbooks are called “\(wanted)”. Pass a path: "
                + recent.map(\.path).joined(separator: ", ") + ".")
        }
        return Self.summary(of: try await host.open(match))
    }

    private func saveWorkbook(_ arguments: Arguments) async throws -> JSONValue {
        let target = try await target(arguments)
        try await host.save(target.id)
        return ["saved": true, "workbook": .string(target.name)]
    }

    // MARK: - Reading

    private func readRange(_ arguments: Arguments) async throws -> JSONValue {
        let target = try await target(arguments)
        let index = try Self.sheetToRead(arguments, in: target)
        let sheet = target.workbook.sheets[index]
        let text = arguments["range"]?.string ?? ""
        let whole = try text.isEmpty ? WorkbookAutomation.usedRange(of: sheet) : Self.range(text, in: sheet)
        guard whole.columnRange.count <= Self.readLimit else { throw Failure("The range has too many columns to read at once.") }
        var box = whole
        box.end.row = min(whole.end.row, whole.start.row + Self.readLimit / whole.columnRange.count - 1)
        let showsFormulas = arguments["content"]?.string == "formulas"
        let rows = box.rowRange.map { row in
            JSONValue.array(box.columnRange.map { column in
                let address = CellAddress(row: row, column: column)
                return showsFormulas ? Self.content(at: address, in: sheet)
                    : .string(WorkbookAutomation.displayText(of: sheet[address]))
            })
        }
        var result: [String: JSONValue] = [
            "workbook": .string(target.name), "sheet": .string(sheet.name), "range": .string(box.a1), "rows": .array(rows),
        ]
        if box.end.row < whole.end.row {
            result["next_range"] = .string(CellRange(
                start: CellAddress(row: box.end.row + 1, column: whole.start.column), end: whole.end).a1)
        }
        return .object(result)
    }

    /// A cell's formula, or its value unrounded.
    private static func content(at address: CellAddress, in sheet: Worksheet) -> JSONValue {
        let cell = sheet[address]
        guard !sheet.hidesFormula(at: address) else { return .string(WorkbookAutomation.displayText(of: cell)) }
        switch cell.value {
        case .number(let number) where cell.formula == nil && number.isFinite
            && !CellFormatter.isDateFormat(cell.style.numberFormat): return .number(number)
        case .boolean(let flag) where cell.formula == nil: return .bool(flag)
        default: return .string(cell.editableText)
        }
    }

    private func findRows(_ arguments: Arguments) async throws -> JSONValue {
        let target = try await target(arguments)
        let sheet = target.workbook.sheets[try Self.sheetToRead(arguments, in: target)]
        let column = try WorkbookAutomation.column(
            arguments["column"]?.string ?? "", headers: WorkbookAutomation.headers(of: sheet))
        let rows = WorkbookAutomation.matchingRows(
            where: column, matches: arguments["condition"]?.string ?? "", in: sheet,
            below: WorkbookAutomation.headerRow(of: sheet))
        let columns = WorkbookAutomation.usedRange(of: sheet).columnRange
        return [
            "workbook": .string(target.name), "sheet": .string(sheet.name), "headings": Self.headings(of: sheet),
            "matches": .number(Double(rows.count)),
            "rows": .array(rows.prefix(Self.matchLimit).map { row in
                let cells = columns.compactMap { column -> (String, JSONValue)? in
                    let text = WorkbookAutomation.displayText(of: sheet[CellAddress(row: row, column: column)])
                    return text.isEmpty ? nil : (CellAddress.columnName(column), .string(text))
                }
                return ["row": .number(Double(row + 1)), "cells": .object(Dictionary(uniqueKeysWithValues: cells))]
            }),
        ]
    }

    private func calculate(_ arguments: Arguments) async throws -> JSONValue {
        let target = try await target(arguments)
        let index = try Self.sheetToRead(arguments, in: target)
        let value = WorkbookAutomation.evaluate(arguments["formula"]?.string ?? "", sheet: index, in: target.workbook)
        var result: [String: JSONValue] = [
            "workbook": .string(target.name), "sheet": .string(target.workbook.sheets[index].name),
        ]
        switch value {
        case .number(let number) where number.isFinite: result["value"] = .number(number)
        case .boolean(let flag): result["value"] = .bool(flag)
        default: result["value"] = .string(value.stringValue)
        }
        return .object(result)
    }

    // MARK: - Changing cells

    private static func entry(_ value: JSONValue) throws -> WorkbookAutomation.CellEntry? {
        switch value {
        case .null: return nil
        case .bool(let flag): return .value(.boolean(flag))
        case .number(let number): return .value(.number(number))
        case .string(let text): return .typed(text)
        case .array, .object: throw Failure("A cell takes a string, number, true, false or null.")
        }
    }

    /// Where a change left errors showing, so they can be put right.
    private static func errors(in range: CellRange, of sheet: Worksheet) -> JSONValue? {
        let errors = sheet.storedAddresses(in: range).compactMap { address -> (CellAddress, String)? in
            guard case .error(let error) = sheet[address].value else { return nil }
            return (address, error.rawValue)
        }.sorted { ($0.0.row, $0.0.column) < ($1.0.row, $1.0.column) }
        guard !errors.isEmpty else { return nil }
        return .array(errors.prefix(20).map { ["cell": .string($0.0.a1), "error": .string($0.1)] })
    }

    private static func checkSize(_ range: CellRange) throws {
        guard range.rowRange.count * range.columnRange.count <= writeLimit else {
            throw Failure("\(range.a1) is too large. Change at most \(writeLimit) cells at a time.")
        }
    }

    @MainActor
    private func writeCells(_ arguments: Arguments) throws -> JSONValue {
        let start = try WorkbookAutomation.address(arguments["start"]?.string ?? "")
        let rows = try (arguments["rows"]?.array ?? []).map { row in
            guard let cells = row.array else { throw Failure("rows takes a list of rows, each a list of cells.") }
            return try cells.map(Self.entry)
        }
        guard rows.contains(where: { !$0.isEmpty }) else { throw Failure("rows is empty.") }
        guard rows.reduce(0, { $0 + $1.count }) <= Self.writeLimit else {
            throw Failure("Write at most \(Self.writeLimit) cells at a time.")
        }
        return try change(arguments) { index, book in
            let range = try WorkbookAutomation.enter(rows, at: start, sheet: index, in: &book)
            var result: [String: JSONValue] = ["range": .string(range.a1)]
            result["errors"] = Self.errors(in: range, of: book.sheets[index])
            return result
        }
    }

    @MainActor
    private func appendRows(_ arguments: Arguments) throws -> JSONValue {
        let records = try (arguments["rows"]?.array ?? []).map { row in
            guard let record = row.object, !record.isEmpty else {
                throw Failure("rows takes a list of objects, each with column headings as its keys.")
            }
            return try record.mapValues(Self.entry)
        }
        guard !records.isEmpty else { throw Failure("rows is empty.") }
        guard records.count <= Self.rowLimit else { throw Failure("Add at most \(Self.rowLimit) rows at a time.") }
        return try change(arguments) { index, book in
            let headers = WorkbookAutomation.headers(of: book.sheets[index])
            var added: [Int] = []
            for record in records {
                var values: [WorkbookAutomation.CellEntry?] = []
                var taken = Set<Int>()
                for (key, entry) in record {
                    guard let column = try? WorkbookAutomation.column(key, headers: headers) else {
                        throw Failure("“\(key)” isn't a heading or column letter in this sheet. Headings: "
                            + headers.filter { !$0.isEmpty }.joined(separator: ", ") + ".")
                    }
                    guard taken.insert(column).inserted else {
                        throw Failure("Two keys in one row name column \(CellAddress.columnName(column)).")
                    }
                    if values.count <= column { values += Array(repeating: nil, count: column + 1 - values.count) }
                    values[column] = entry
                }
                added.append(try WorkbookAutomation.addRecord(values, sheet: index, in: &book))
            }
            book.recalculate()
            return ["rows": .array(added.map { .number(Double($0)) })]
        }
    }

    @MainActor
    private func fillRange(_ arguments: Arguments) throws -> JSONValue {
        guard let entry = try Self.entry(arguments["content"] ?? .null) else { throw Failure("content is empty.") }
        return try change(arguments) { index, book in
            let range = try Self.range(arguments["range"]?.string ?? "", in: book.sheets[index])
            try Self.checkSize(range)
            if case .typed(let text) = entry {
                try WorkbookAutomation.fill(range, with: text, sheet: index, in: &book)
            } else {
                let row = Array(repeating: Optional(entry), count: range.columnRange.count)
                try WorkbookAutomation.enter(
                    Array(repeating: row, count: range.rowRange.count), at: range.start, sheet: index, in: &book)
            }
            var result: [String: JSONValue] = ["range": .string(range.a1)]
            result["errors"] = Self.errors(in: range, of: book.sheets[index])
            return result
        }
    }

    @MainActor
    private func clearRange(_ arguments: Arguments) throws -> JSONValue {
        try change(arguments) { index, book in
            let range = try Self.range(arguments["range"]?.string ?? "", in: book.sheets[index])
            WorkbookAutomation.clear(range, sheet: index, in: &book)
            return ["range": .string(range.a1)]
        }
    }

    @MainActor
    private func sortRange(_ arguments: Arguments) throws -> JSONValue {
        try change(arguments) { index, book in
            let range = try Self.range(arguments["range"]?.string ?? "", in: book.sheets[index])
            try Self.checkSize(range)
            let hasHeader = arguments["has_heading_row"]?.bool ?? true
            let headers = hasHeader ? (0...range.end.column).map {
                WorkbookAutomation.displayText(of: book.sheets[index][CellAddress(row: range.start.row, column: $0)])
            } : []
            try WorkbookAutomation.sort(
                range, by: try WorkbookAutomation.column(arguments["column"]?.string ?? "", headers: headers),
                ascending: arguments["order"]?.string != "descending", hasHeader: hasHeader, sheet: index, in: &book)
            return ["range": .string(range.a1)]
        }
    }

    // MARK: - Formatting

    private static func color(_ value: JSONValue, _ key: String) throws -> String? {
        if value == .null { return nil }
        guard let text = value.string, text.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil else {
            throw Failure("\(key) takes a colour such as \"#FFCC00\", or null for none.")
        }
        return "FF" + text.dropFirst().uppercased()
    }

    @MainActor
    private func formatCells(_ arguments: Arguments) throws -> JSONValue {
        var kinds: FormattingKinds = []
        var steps: [(inout CellStyle) -> Void] = []
        func set(_ kind: FormattingKinds, _ step: @escaping (inout CellStyle) -> Void) {
            kinds.insert(kind)
            steps.append(step)
        }
        if let code = arguments["number_format"]?.string { set(.numberFormats) { $0.numberFormat = code } }
        if let flag = arguments["bold"]?.bool { set(.styles) { $0.isBold = flag } }
        if let flag = arguments["italic"]?.bool { set(.styles) { $0.isItalic = flag } }
        if let flag = arguments["underline"]?.bool { set(.styles) { $0.isUnderlined = flag } }
        if let flag = arguments["strikethrough"]?.bool { set(.styles) { $0.isStruckThrough = flag } }
        if let flag = arguments["wrap_text"]?.bool { set(.styles) { $0.wrapsText = flag } }
        if let size = arguments["font_size"]?.number { set(.styles) { $0.fontSize = min(max(size, 4), 400) } }
        if let value = arguments["text_color"] {
            let hex = try Self.color(value, "text_color")
            set(.styles) { $0.textColorHex = hex }
        }
        if let value = arguments["fill_color"] {
            let hex = try Self.color(value, "fill_color")
            set(.styles) { $0.setSolidFill(hex) }
        }
        if let name = arguments["horizontal_alignment"]?.string {
            let alignment: HorizontalTextAlignment = switch name {
            case "left": .leading
            case "center": .center
            case "right": .trailing
            default: .automatic
            }
            set(.styles) { $0.horizontalAlignment = alignment }
        }
        guard !steps.isEmpty else { throw Failure("Pass at least one kind of formatting to change.") }
        return try change(arguments, { .formatting(kinds, $0) }) { index, book in
            let range = try Self.range(arguments["range"]?.string ?? "", in: book.sheets[index])
            try Self.checkSize(range)
            guard book.sheets[index].contains(range.end) else { throw WorkbookAutomation.Failure.outsideSheet(range.a1) }
            range.forEachAddress { address in
                var cell = book.sheets[index][address]
                for step in steps { step(&cell.style) }
                book.sheets[index][address] = cell
            }
            return ["range": .string(range.a1)]
        }
    }

    // MARK: - Rows, columns and sheets

    @MainActor
    private func changeLines(_ arguments: Arguments, inserting: Bool) throws -> JSONValue {
        let axis: FormulaReferenceShifter.Axis = arguments["axis"]?.string == "columns" ? .column : .row
        let at = arguments["at"]?.string ?? ""
        let line: Int
        if axis == .column {
            line = try WorkbookAutomation.column(at)
        } else {
            guard let number = Int(at), (1...Worksheet.maximumRowCount).contains(number) else {
                throw Failure("at takes a row number from 1 to \(Worksheet.maximumRowCount), such as \"5\".")
            }
            line = number - 1
        }
        guard let count = Int(exactly: arguments["count"]?.number ?? 1), (1...10_000).contains(count) else {
            throw Failure("count takes a whole number from 1 to 10000.")
        }
        return try change(arguments, MCPChange.lines) { index, book in
            if inserting {
                try WorkbookAutomation.insertLines(count, at: line, axis: axis, sheet: index, in: &book)
            } else {
                try WorkbookAutomation.deleteLines(line...(line + count - 1), axis: axis, sheet: index, in: &book)
            }
            return [
                inserting ? "inserted" : "deleted": .number(Double(count)),
                "used_range": .string(WorkbookAutomation.usedRange(of: book.sheets[index]).a1),
            ]
        }
    }

    @MainActor
    private func changeSheets(_ tool: Tool, _ arguments: Arguments) throws -> JSONValue {
        let target = try target(arguments)
        guard tool == .addSheet || arguments["sheet"]?.string?.trimmingCharacters(in: .whitespaces).isEmpty == false else {
            throw Failure("sheet is empty.")
        }
        let names = try host.edit(target.id, .sheets) { book in
            switch tool {
            case .addSheet:
                WorkbookAutomation.addSheet(named: try Self.sheetName(arguments["name"]?.string), in: &book)
            case .renameSheet:
                let index = try WorkbookAutomation.sheetIndex(arguments["sheet"]?.string, in: book)
                WorkbookAutomation.renameSheet(index, to: try Self.sheetName(arguments["name"]?.string) ?? "", in: &book)
            default:
                try WorkbookAutomation.deleteSheet(
                    try WorkbookAutomation.sheetIndex(arguments["sheet"]?.string, in: book), in: &book)
            }
            return book.sheets.map(\.name)
        }
        return ["workbook": .string(target.name), "sheets": JSONValue(names)]
    }

    private static func sheetName(_ name: String?) throws -> String? {
        guard let name else { return nil }
        let sanitized = Worksheet.sanitizedName(name)
        guard !sanitized.isEmpty else { throw Failure("“\(name)” can't be a sheet's name.") }
        return sanitized
    }
}
