import Foundation
import TablesEngine

extension EditorState {
    /// The cells Goal Seek starts with: the selected cell as the one to set
    /// when it holds a formula, as the one to change otherwise.
    func goalSeekDefaults(in workbook: Workbook) -> (formula: String, input: String) {
        let hasFormula = activeSheet(in: workbook)[selectedAddress].formula != nil
        return hasFormula ? (selectedAddress.a1, "") : ("", selectedAddress.a1)
    }

    /// Runs Goal Seek on the active sheet from what was typed into its
    /// panel, and says how it went.
    func goalSeek(
        setting formula: String, to target: String, changing input: String, in workbook: inout Workbook
    ) -> (isFound: Bool, message: String) {
        func address(_ text: String) -> CellAddress? {
            CellAddress(a1: text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "").uppercased())
        }
        let index = activeIndex(in: workbook)
        guard let formula = address(formula), let input = address(input),
              workbook.sheets[index].contains(formula), workbook.sheets[index].contains(input),
              case .number(let target) = CellInputParser.cell(from: target, inheriting: .default).value else {
            return (false, String(localized: "GoalSeek.Failed.BadReference"))
        }
        do {
            let result = try workbook.goalSeek(formula: formula, target: target, changing: input, onSheetAt: index)
            if result.isFound {
                let shown = CellFormatter.displayText(for: workbook.sheets[index][input])
                return (true, String(format: String(localized: "GoalSeek.Found"), input.a1, shown))
            }
            let closest = CellFormatter.displayText(for: workbook.sheets[index][formula])
            return (false, String(format: String(localized: "GoalSeek.NotFound"), closest))
        } catch {
            switch error {
            case .notAFormula: return (false, String(localized: "GoalSeek.Failed.NotAFormula"))
            case .notAnInput: return (false, String(localized: "GoalSeek.Failed.NotAnInput"))
            case .noEffect: return (false, String(localized: "GoalSeek.Failed.NoEffect"))
            }
        }
    }
}
