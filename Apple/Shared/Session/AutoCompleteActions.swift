import Foundation
import TablesEngine

/// Finishing what is typed from the column's entries, and filling a column after its examples.
extension EditorState {
    static let autoCompleteKey = "autoCompleteDisabled"

    static var isAutoCompleteEnabled: Bool {
        get { !UserDefaults.standard.bool(forKey: autoCompleteKey) }
        set { UserDefaults.standard.set(!newValue, forKey: autoCompleteKey) }
    }

    /// The rest of the column entry that `typed` starts, while a cell is being edited.
    func completionSuffix(for typed: String, in workbook: Workbook) -> String? {
        guard Self.isAutoCompleteEnabled, let address = editingAddress else { return nil }
        return activeSheet(in: workbook).completionSuffix(for: typed, at: address)
    }

    /// Fills the blanks of the selected cell's column after the examples in it.
    func flashFill(in workbook: inout Workbook) {
        let (range, hasHeader) = dataRange(in: workbook)
        let index = activeIndex(in: workbook)
        let column = selectedAddress.column
        guard range.normalized.columnRange.contains(column),
              let filled = workbook.sheets[index].flashFill(column: column, in: range, hasHeader: hasHeader),
              filled > 0 else {
            errorMessage = String(localized: "FlashFill.None")
            return
        }
        workbook.recalculate()
        refreshMetrics(in: workbook)
    }
}
