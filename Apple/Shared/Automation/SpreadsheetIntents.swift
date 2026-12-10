import AppIntents
import Foundation
import TablesEngine

// Actions on a spreadsheet file, for Siri and Spotlight: each reads the file,
// saves any change straight back to it, and works on the spreadsheet on
// screen when none is named.

struct AddSpreadsheetRowIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.AddRow.Title"
    static let description = IntentDescription("Intent.AddRow.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Intent.Parameter.Spreadsheet", description: "Intent.Parameter.Spreadsheet.Description")
    var spreadsheet: SpreadsheetEntity?

    @Parameter(title: "Intent.Parameter.Values", description: "Intent.Parameter.Entries.Description")
    var entries: [String]

    @Parameter(title: "Intent.Parameter.Sheet", description: "Intent.Parameter.Sheet.Description")
    var sheet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.AddRow.Summary \(\.$entries) \(\.$spreadsheet)") {
            \.$sheet
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let target = try SpreadsheetLibrary.target(spreadsheet, else: $spreadsheet.needsValueError("Intent.Spreadsheet.Which"))
        let (row, line) = try SpreadsheetLibrary.change(target, sheet: sheet) { book -> (Int, String) in
            let index = try WorkbookAutomation.sheetIndex(SpreadsheetLibrary.sheet(sheet, in: target, of: book), in: book)
            let headers = WorkbookAutomation.headers(of: book.sheets[index])
            let values = WorkbookAutomation.rowValues(for: entries, headers: headers)
            let row = try WorkbookAutomation.addRecord(values, sheet: index, in: &book)
            return (row, WorkbookAutomation.labelled([values], headers: headers).first ?? "")
        }
        return .result(value: line, dialog: "Intent.AddRow.Done \(row) \(target.name)")
    }
}

struct FindSpreadsheetRowsIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.FindInSpreadsheet.Title"
    static let description = IntentDescription("Intent.FindInSpreadsheet.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Spreadsheet", description: "Intent.Parameter.Spreadsheet.Description")
    var spreadsheet: SpreadsheetEntity?

    @Parameter(title: "Intent.Parameter.Column", description: "Intent.Parameter.HeadingColumn.Description")
    var column: String

    @Parameter(title: "Intent.Parameter.Condition", description: "Intent.Parameter.Condition.Description")
    var condition: String

    @Parameter(title: "Intent.Parameter.Sheet", description: "Intent.Parameter.Sheet.Description")
    var sheet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.FindInSpreadsheet.Summary \(\.$column) \(\.$condition) \(\.$spreadsheet)") {
            \.$sheet
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let target = try SpreadsheetLibrary.target(spreadsheet, else: $spreadsheet.needsValueError("Intent.Spreadsheet.Which"))
        let book = try SpreadsheetLibrary.open(target).workbook
        let index = try WorkbookAutomation.sheetIndex(SpreadsheetLibrary.sheet(sheet, in: target, of: book), in: book)
        let source = book.sheets[index]
        let headers = WorkbookAutomation.headers(of: source)
        let rows = WorkbookAutomation.matchingRows(
            where: try WorkbookAutomation.column(column, headers: headers), matches: condition, in: source,
            below: WorkbookAutomation.headerRow(of: source))
        return .result(value: rows.map { WorkbookAutomation.described(row: $0, in: source, headers: headers) })
    }
}

struct ReadSpreadsheetIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.ReadSpreadsheet.Title"
    static let description = IntentDescription("Intent.ReadSpreadsheet.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    static let rowLimit = 500

    @Parameter(title: "Intent.Parameter.Spreadsheet", description: "Intent.Parameter.Spreadsheet.Description")
    var spreadsheet: SpreadsheetEntity?

    @Parameter(title: "Intent.Parameter.Sheet", description: "Intent.Parameter.Sheet.Description")
    var sheet: String?

    @Parameter(title: "Intent.Parameter.Range", description: "Intent.Parameter.Range.Description")
    var range: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.ReadSpreadsheet.Summary \(\.$spreadsheet)") {
            \.$sheet
            \.$range
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let target = try SpreadsheetLibrary.target(spreadsheet, else: $spreadsheet.needsValueError("Intent.Spreadsheet.Which"))
        let book = try SpreadsheetLibrary.open(target).workbook
        let index = try WorkbookAutomation.sheetIndex(SpreadsheetLibrary.sheet(sheet, in: target, of: book), in: book)
        let source = book.sheets[index]
        let trimmed = range?.trimmingCharacters(in: .whitespaces) ?? ""
        var box = trimmed.isEmpty ? WorkbookAutomation.usedRange(of: source)
            : try WorkbookAutomation.range(trimmed, in: source)
        box.end.row = min(box.end.row, box.start.row + Self.rowLimit - 1)
        var lines = WorkbookAutomation.rows(box, sheet: index, in: book)
        // A range below the headings still starts with them.
        if let heading = WorkbookAutomation.headerRow(of: source), heading < box.start.row {
            var headings = box
            headings.start.row = heading
            headings.end.row = heading
            lines.insert(contentsOf: WorkbookAutomation.rows(headings, sheet: index, in: book), at: 0)
        }
        var copy = Worksheet(name: source.name)
        for (row, line) in lines.enumerated() {
            for (column, text) in line.enumerated() where !text.isEmpty {
                copy[CellAddress(row: row, column: column)] = Cell(value: .text(text))
            }
        }
        copy.rowCount = lines.count
        copy.columnCount = box.columnRange.count
        return .result(value: CSVCodec.text(of: CSVCodec.data(from: copy)))
    }
}

struct SetSpreadsheetCellIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.SetSpreadsheetCell.Title"
    static let description = IntentDescription("Intent.SetSpreadsheetCell.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Intent.Parameter.Spreadsheet", description: "Intent.Parameter.Spreadsheet.Description")
    var spreadsheet: SpreadsheetEntity?

    @Parameter(title: "Intent.Parameter.Cell", description: "Intent.Parameter.Cell.Description")
    var cell: String

    @Parameter(title: "Intent.Parameter.Value", description: "Intent.Parameter.Value.Description")
    var value: String

    @Parameter(title: "Intent.Parameter.Sheet", description: "Intent.Parameter.Sheet.Description")
    var sheet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.SetSpreadsheetCell.Summary \(\.$cell) \(\.$value) \(\.$spreadsheet)") {
            \.$sheet
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let target = try SpreadsheetLibrary.target(spreadsheet, else: $spreadsheet.needsValueError("Intent.Spreadsheet.Which"))
        let address = try WorkbookAutomation.address(cell)
        let current = try SpreadsheetLibrary.open(target).workbook
        let existing = current.sheets[
            try WorkbookAutomation.sheetIndex(SpreadsheetLibrary.sheet(sheet, in: target, of: current), in: current)][address]
        if !existing.isBlank {
            let before = existing.formula.map { "=" + $0 } ?? WorkbookAutomation.displayText(of: existing)
            try await requestConfirmation(
                actionName: .set, dialog: "Intent.SetSpreadsheetCell.Confirm \(address.a1) \(before) \(value)")
        }
        let shown = try SpreadsheetLibrary.change(target, sheet: sheet) { book -> String in
            let index = try WorkbookAutomation.sheetIndex(SpreadsheetLibrary.sheet(sheet, in: target, of: book), in: book)
            try WorkbookAutomation.setCell(value, at: address, sheet: index, in: &book)
            return WorkbookAutomation.displayText(of: WorkbookAutomation.cell(at: address, sheet: index, in: book))
        }
        return .result(value: shown)
    }
}

struct CalculateInSpreadsheetIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.CalculateInSpreadsheet.Title"
    static let description = IntentDescription("Intent.CalculateInSpreadsheet.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Formula", description: "Intent.Parameter.Formula.Description")
    var formula: String

    @Parameter(title: "Intent.Parameter.Spreadsheet", description: "Intent.Parameter.Spreadsheet.Description")
    var spreadsheet: SpreadsheetEntity?

    @Parameter(title: "Intent.Parameter.Sheet", description: "Intent.Parameter.Sheet.Description")
    var sheet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.CalculateInSpreadsheet.Summary \(\.$formula) \(\.$spreadsheet)") {
            \.$sheet
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let target = try SpreadsheetLibrary.target(spreadsheet, else: $spreadsheet.needsValueError("Intent.Spreadsheet.Which"))
        let book = try SpreadsheetLibrary.open(target).workbook
        let index = try WorkbookAutomation.sheetIndex(SpreadsheetLibrary.sheet(sheet, in: target, of: book), in: book)
        return .result(value: WorkbookAutomation.evaluate(formula, sheet: index, in: book).stringValue)
    }
}

struct ExportSpreadsheetIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.ExportSpreadsheet.Title"
    static let description = IntentDescription("Intent.ExportSpreadsheet.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Spreadsheet", description: "Intent.Parameter.Spreadsheet.Description")
    var spreadsheet: SpreadsheetEntity?

    @Parameter(title: "Intent.Parameter.Format", description: "Intent.Parameter.Format.Description", default: .csv)
    var format: WorkbookFileFormat

    @Parameter(title: "Intent.Parameter.Sheet", description: "Intent.Parameter.Sheet.Description")
    var sheet: String?

    @Parameter(title: "Intent.Parameter.Range", description: "Intent.Parameter.Range.Description")
    var range: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.ExportSpreadsheet.Summary \(\.$spreadsheet) \(\.$format)") {
            \.$sheet
            \.$range
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let target = try SpreadsheetLibrary.target(spreadsheet, else: $spreadsheet.needsValueError("Intent.Spreadsheet.Which"))
        var book = try SpreadsheetLibrary.open(target).workbook
        let index = try WorkbookAutomation.sheetIndex(SpreadsheetLibrary.sheet(sheet, in: target, of: book), in: book)
        let trimmed = range?.trimmingCharacters(in: .whitespaces) ?? ""
        var name = target.name
        if !trimmed.isEmpty {
            // Just the range, as a sheet of its own, with formulas as their
            // values since what they refer to is left behind.
            let source = book.sheets[index]
            let box = try WorkbookAutomation.range(trimmed, in: source)
            var copy = Worksheet(name: source.name)
            for row in box.rowRange {
                for column in box.columnRange {
                    var cell = source[CellAddress(row: row, column: column)]
                    cell.formula = nil
                    copy[CellAddress(row: row - box.start.row, column: column - box.start.column)] = cell
                }
            }
            copy.rowCount = box.rowRange.count
            copy.columnCount = box.columnRange.count
            book = Workbook(sheets: [copy])
            name += " " + box.a1.replacingOccurrences(of: ":", with: "-")
        }
        let sheetName = trimmed.isEmpty ? book.sheets[index].name : nil
        let data = try WorkbookAutomation.write(book, as: format.format, sheet: sheetName)
        return .result(value: IntentFile(data: data, filename: name + "." + format.format.fileExtension,
                                         type: format.format.type))
    }
}

struct OpenSpreadsheetIntent: OpenIntent {
    static let title: LocalizedStringResource = "Intent.OpenSpreadsheet.Title"
    static let description = IntentDescription("Intent.OpenSpreadsheet.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Spreadsheet", description: "Intent.Parameter.Spreadsheet.Description")
    var target: SpreadsheetEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let url = target.url else { throw SpreadsheetLibrary.Failure.unreachable(target.name) }
        try await WorkbookOpener.open(url)
        return .result()
    }
}

// What `@AppIntent(.tool)` expands to. The macro itself needs iOS 27.3 on the
// whole type, which would take these actions away from Shortcuts on earlier
// systems, so the conformance it adds is written out under that availability.
@available(iOS 27.3, macOS 27.3, *) extension AddSpreadsheetRowIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension FindSpreadsheetRowsIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension ReadSpreadsheetIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension SetSpreadsheetCellIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension CalculateInSpreadsheetIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension ExportSpreadsheetIntent: ToolIntent {}
@available(iOS 27.3, macOS 27.3, *) extension OpenSpreadsheetIntent: ToolIntent {}
