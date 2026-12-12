import SwiftUI
import TablesEngine

/// The PivotTable panel, as a live half-sheet over the workbook.
struct PivotTableEditor: ViewModifier {
    @Binding var workbook: Workbook
    let state: EditorState

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { state.editingPivotTable != nil }, set: { if !$0 { state.editingPivotTable = nil } }
        )) {
            if let pivot = state.editingPivotTable.flatMap(workbook.pivotTable) {
                NavigationStack {
                    PivotTablePanel(
                        workbook: workbook,
                        pivot: pivot,
                        onLiveApply: { outcome in
                            state.applyPivotTableEdit(outcome, in: &workbook)
                        },
                        onDismiss: {
                            state.editingPivotTable = nil
                        }
                    )
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationBackground(.regularMaterial)
            }
        }
    }
}
