import Foundation
import TablesEngine

/// What a selection of several cells adds up to, for the status area.
struct SelectionSummary: Hashable {
    enum Kind: String, CaseIterable {
        case sum, average, count
    }

    /// How many of the cells hold anything.
    var count: Int
    /// How many of those hold a number.
    var numbers: Int
    var sum: Double

    /// The kinds worth showing: a sum and average need numbers to work on.
    var kinds: [Kind] { numbers > 0 ? Kind.allCases : [.count] }

    func text(_ kind: Kind) -> String {
        func shown(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...4))) }
        switch kind {
        case .sum: return String(format: String(localized: "Status.Sum"), shown(sum))
        case .average: return String(format: String(localized: "Status.Average"), shown(numbers > 0 ? sum / Double(numbers) : 0))
        case .count: return String(format: String(localized: "Status.Count"), shown(Double(count)))
        }
    }
}

extension EditorState {
    /// The selection summed up, or nil when fewer than two of its cells hold anything.
    func selectionSummary(in workbook: Workbook) -> SelectionSummary? {
        let sheet = activeSheet(in: workbook)
        guard !sheet.isChartSheet, !selectedRanges.allSatisfy(\.isSingleCell) || selectedRanges.count > 1 else { return nil }
        var summary = SelectionSummary(count: 0, numbers: 0, sum: 0)
        var seen = Set<CellAddress>()
        for range in selectedRanges {
            for address in sheet.storedAddresses(in: range) where !sheet.hiddenRows.contains(address.row) {
                guard seen.count < 200_000 else { break }
                guard seen.insert(address).inserted else { continue }
                let value = sheet[address].value
                guard !value.isEmpty else { continue }
                summary.count += 1
                if case .number(let number) = value {
                    summary.numbers += 1
                    summary.sum += number
                }
            }
        }
        return summary.count > 1 ? summary : nil
    }
}
