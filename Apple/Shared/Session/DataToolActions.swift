import Foundation
import TablesEngine

extension SummaryFunction {
    var title: String {
        switch self {
        case .sum: String(localized: "Summary.Sum")
        case .average: String(localized: "Summary.Average")
        case .count: String(localized: "Summary.Count")
        case .maximum: String(localized: "Summary.Maximum")
        case .minimum: String(localized: "Summary.Minimum")
        }
    }
}

/// Text to Columns, Subtotals and Consolidate, each saying what it did.
extension EditorState {
    private func message(for failure: SortFailure) -> String {
        switch failure {
        case .mergedCells: String(localized: "Sort.Failed.MergedCells")
        case .arrayFormula: String(localized: "Sort.Failed.ArrayFormula")
        }
    }

    private func finishDataEdit(in workbook: inout Workbook) {
        workbook.recalculate()
        clampSelection(to: activeSheet(in: workbook))
        refreshMetrics(in: workbook)
    }

    /// Splits the text in the selection's first column at `delimiter`.
    func splitTextToColumns(
        by delimiter: TextSplitDelimiter, mergingRepeats: Bool, in workbook: inout Workbook
    ) -> String {
        let index = activeIndex(in: workbook)
        let count: Int
        do {
            count = try workbook.sheets[index].splitTextToColumns(
                in: selection, by: delimiter, mergingRepeats: mergingRepeats)
        } catch {
            return message(for: error)
        }
        guard count > 0 else { return String(localized: "TextToColumns.None") }
        finishDataEdit(in: &workbook)
        return String(format: String(localized: "TextToColumns.Result"), count)
    }

    /// Adds subtotals to the data in `range`, its first row the header.
    func addSubtotals(
        in range: CellRange, atEachChangeIn column: Int, function: SummaryFunction, columns: [Int],
        in workbook: inout Workbook
    ) -> String {
        let index = activeIndex(in: workbook)
        let added: Int
        do {
            added = try workbook.addSubtotals(
                in: range, on: workbook.sheets[index].id, atEachChangeIn: column, function: function, columns: columns,
                label: { String(format: String(localized: "Subtotals.Total"), $0) },
                grandTotalLabel: String(localized: "Subtotals.GrandTotal"))
        } catch {
            return message(for: error)
        }
        guard added > 0 else { return String(localized: "Subtotals.None") }
        finishDataEdit(in: &workbook)
        return String(format: String(localized: "Subtotals.Result"), added)
    }

    /// Consolidates the ranges named in `sources`, one to a line or
    /// separated by commas, into the cells from `destination` on.
    func consolidate(
        _ sources: String, function: SummaryFunction, into destination: String,
        usesTopRow: Bool, usesLeftColumn: Bool, in workbook: inout Workbook
    ) -> String {
        let sheet = activeSheet(in: workbook)
        var targets: [DefinedNameTarget] = []
        let names = sources.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for name in names {
            guard let place = workbook.destination(ofLocation: name, from: sheet.id) else {
                return String(format: String(localized: "Consolidate.BadReference"), name)
            }
            targets.append(DefinedNameTarget(sheetID: place.sheet, range: place.range))
        }
        let trimmed = destination.trimmingCharacters(in: .whitespaces)
        guard let place = workbook.destination(ofLocation: trimmed, from: sheet.id) else {
            return String(format: String(localized: "Consolidate.BadReference"), trimmed)
        }
        guard workbook.consolidate(
            targets, function: function, into: place.range.normalized.start, on: place.sheet,
            usesTopRow: usesTopRow, usesLeftColumn: usesLeftColumn) else {
            return String(localized: "Consolidate.Failed")
        }
        finishDataEdit(in: &workbook)
        return String(format: String(localized: "Consolidate.Done"), targets.count)
    }

    /// The selection as it is written in a reference to it from any sheet.
    func selectionReference(in workbook: Workbook) -> String {
        ChartReference.quotedSheetName(activeSheet(in: workbook).name) + "!" + selection.normalized.a1
    }
}

/// What-If data tables and scenarios.
extension EditorState {
    /// Makes the selection a data table. Either input may be left empty, not both.
    func addDataTable(rowInput: String, columnInput: String, in workbook: inout Workbook) -> Bool {
        func address(_ text: String) -> CellAddress?? {
            let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")
            if trimmed.isEmpty { return .some(nil) }
            return CellAddress(a1: trimmed.uppercased()).map { .some($0) }
        }
        guard let row = address(rowInput), let column = address(columnInput),
              workbook.addDataTable(
                  over: selection, rowInput: row, columnInput: column, on: activeSheet(in: workbook).id) else { return false }
        refreshMetrics(in: workbook)
        return true
    }

    func saveScenario(named name: String, in workbook: inout Workbook) -> Bool {
        workbook.sheets[activeIndex(in: workbook)].saveScenario(named: name, from: selection)
    }

    func showScenario(named name: String, in workbook: inout Workbook) {
        guard workbook.showScenario(named: name, on: activeSheet(in: workbook).id) else { return }
        refreshMetrics(in: workbook)
    }
}
