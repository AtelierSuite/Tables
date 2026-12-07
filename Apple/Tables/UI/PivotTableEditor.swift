import SwiftUI
import TablesEngine

/// The PivotTable fields panel, as a sheet over the workbook.
struct PivotTableEditor: ViewModifier {
    @Binding var workbook: Workbook
    let state: EditorState

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { state.editingPivotTable != nil }, set: { if !$0 { state.editingPivotTable = nil } }
        )) {
            if let pivot = state.editingPivotTable.flatMap(workbook.pivotTable) {
                NavigationStack {
                    PivotTablePanel(workbook: workbook, pivot: pivot) { outcome in
                        state.finishEditingPivotTable(outcome, in: &workbook)
                    }
                }
                .presentationContentInteraction(.scrolls)
            }
        }
    }
}
