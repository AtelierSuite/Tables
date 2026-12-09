import Foundation
import TablesEngine

extension EditorState {
    /// Starts editing the PivotTable the selection is in, making one of the
    /// cells around it when it is in none, and shows it.
    func beginEditingPivotTable(in workbook: inout Workbook) {
        guard let sheetID = activeSheetID ?? workbook.sheets.first?.id else { return }
        do {
            let id = try workbook.pivotTableToEdit(at: selection, on: sheetID)
            if let pivot = workbook.pivotTable(id), pivot.sheetID != sheetID {
                selectSheet(pivot.sheetID, in: workbook)
                select(pivot.location.start, in: activeSheet(in: workbook))
            }
            editingPivotTable = id
        } catch {
            errorMessage = (error as? PivotRefreshError)?.message ?? error.localizedDescription
        }
    }

    /// Carries out what the PivotTable's panel was closed with.
    func finishEditingPivotTable(_ outcome: PivotTablePanel.Outcome?, in workbook: inout Workbook) {
        defer { editingPivotTable = nil }
        guard let outcome, let id = editingPivotTable else { return }
        do {
            switch outcome {
            case .apply(let pivot, let slicers, let newSlicers):
                try workbook.applyPivotTable(pivot, slicers: slicers, newSlicerFields: newSlicers)
            case .refresh: try workbook.refreshPivotTable(id)
            }
        } catch {
            errorMessage = (error as? PivotRefreshError)?.message ?? error.localizedDescription
        }
        refreshMetrics(in: workbook)
    }
}
