import Foundation
import TablesEngine

/// The ways the Paste Special menu pastes.
enum PasteSpecialKind: String, CaseIterable, Identifiable {
    case values, formulas, formats, transposed, skippingBlanks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .values: return String(localized: "PasteSpecial.Values")
        case .formulas: return String(localized: "PasteSpecial.Formulas")
        case .formats: return String(localized: "PasteSpecial.Formats")
        case .transposed: return String(localized: "PasteSpecial.Transposed")
        case .skippingBlanks: return String(localized: "PasteSpecial.SkipBlanks")
        }
    }

    var options: PasteOptions {
        switch self {
        case .values: return PasteOptions(part: .values)
        case .formulas: return PasteOptions(part: .formulas)
        case .formats: return PasteOptions(part: .formats)
        case .transposed: return PasteOptions(transposes: true)
        case .skippingBlanks: return PasteOptions(skipsBlanks: true)
        }
    }
}
