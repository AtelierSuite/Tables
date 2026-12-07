import Foundation
import TablesEngine

/// An arrow from the cells a formula reads to the formula.
struct TraceArrow: Hashable {
    var sheetID: Worksheet.ID
    var from: CellRange
    var to: CellAddress
}

/// Seeing what a formula reads, what reads a cell, and which cells look wrong.
extension EditorState {
    func tracePrecedents(in workbook: Workbook) {
        let sheet = activeSheet(in: workbook)
        let found = sheet.precedents(of: selectedAddress).map { TraceArrow(sheetID: sheet.id, from: $0, to: selectedAddress) }
        guard !found.isEmpty else {
            errorMessage = String(localized: "Audit.NoPrecedents")
            return
        }
        addArrows(found)
    }

    func traceDependents(in workbook: Workbook) {
        let sheet = activeSheet(in: workbook)
        let found = sheet.dependents(of: selectedAddress, limit: 100)
            .map { TraceArrow(sheetID: sheet.id, from: CellRange(selectedAddress), to: $0) }
        guard !found.isEmpty else {
            errorMessage = String(localized: "Audit.NoDependents")
            return
        }
        addArrows(found)
    }

    private func addArrows(_ arrows: [TraceArrow]) {
        for arrow in arrows where !traceArrows.contains(arrow) { traceArrows.append(arrow) }
    }

    func clearTraceArrows() {
        traceArrows = []
    }

    func arrows(on sheet: Worksheet) -> [TraceArrow] {
        traceArrows.filter { $0.sheetID == sheet.id && sheet.contains($0.to) && sheet.contains($0.from.normalized.end) }
    }

    /// Looks the active sheet over for likely mistakes, leaving out the ones set aside.
    func checkForProblems(in workbook: Workbook) {
        let sheet = activeSheet(in: workbook)
        let whole = CellRange(
            start: CellAddress(row: 0, column: 0),
            end: CellAddress(row: max(0, sheet.rowCount - 1), column: max(0, sheet.columnCount - 1)))
        let ignored = ignoredProblems[sheet.id] ?? []
        auditedSheetID = sheet.id
        auditProblems = sheet.formulaProblems(in: whole, limit: 200 + ignored.count).filter { !ignored.contains($0) }
    }

    func problems(on sheet: Worksheet) -> [FormulaProblem] {
        auditedSheetID == sheet.id ? auditProblems : []
    }

    func fix(_ problem: FormulaProblem, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        guard workbook.sheets[index].fix(problem) else { return checkForProblems(in: workbook) }
        workbook.recalculate()
        checkForProblems(in: workbook)
    }

    func ignore(_ problem: FormulaProblem, in workbook: Workbook) {
        ignoredProblems[activeSheet(in: workbook).id, default: []].insert(problem)
        checkForProblems(in: workbook)
    }

    func stopCheckingForProblems() {
        auditProblems = []
        auditedSheetID = nil
    }

    /// The selected cell's formula as it is worked out, a piece at a time.
    func evaluationSteps(in workbook: Workbook) -> [String]? {
        guard let formula = activeSheet(in: workbook)[selectedAddress].formula else { return nil }
        return FormulaSteps.steps(for: "=" + formula, in: workbook, sheetIndex: activeIndex(in: workbook), at: selectedAddress)
    }
}

extension FormulaProblem.Kind {
    var title: String {
        switch self {
        case .numberStoredAsText: return String(localized: "Audit.Problem.NumberAsText")
        case .inconsistentFormula: return String(localized: "Audit.Problem.Inconsistent")
        case .omitsAdjacentCells: return String(localized: "Audit.Problem.OmitsCells")
        }
    }

    var fixTitle: String {
        switch self {
        case .numberStoredAsText: return String(localized: "Audit.Fix.ConvertToNumber")
        case .inconsistentFormula: return String(localized: "Audit.Fix.CopyFormula")
        case .omitsAdjacentCells: return String(localized: "Audit.Fix.IncludeCells")
        }
    }
}
