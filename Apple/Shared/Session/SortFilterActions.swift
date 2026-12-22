import Foundation
import TablesEngine

/// Sorting rows and filtering them, as the menus and panels ask for it.
extension EditorState {
    /// Whether the document keeps a filter: a workbook does, delimited text
    /// and a Numbers document do not.
    var allowsFiltering: Bool {
        guard !formatting.isEmpty else { return false }
        guard isNumbersDocument else { return true }
        guard let source = numbersSource, let id = activeSheetID ?? source.imported.sheets.first?.id else { return false }
        return source.tables[id]?.allowsQuickFilters == true
    }

    /// The range a sort or a new filter would take from the selection, and
    /// whether its first row is a header.
    func dataRange(in workbook: Workbook) -> (range: CellRange, hasHeader: Bool) {
        workbook.dataRange(for: selection, onSheetAt: activeIndex(in: workbook))
    }

    /// Sorts the rows of `range`, the first key counting most. Says why when
    /// it cannot.
    func sort(
        _ range: CellRange, by keys: [SortKey], hasHeader: Bool, isLeftToRight: Bool = false,
        in workbook: inout Workbook
    ) {
        let index = activeIndex(in: workbook)
        do {
            if isLeftToRight {
                try workbook.sheets[index].sortColumns(in: range, by: keys)
            } else {
                try workbook.sheets[index].sortRows(in: range, by: keys, hasHeader: hasHeader)
            }
        } catch {
            switch error {
            case .mergedCells: errorMessage = String(localized: "Sort.Failed.MergedCells")
            case .arrayFormula: errorMessage = String(localized: "Sort.Failed.ArrayFormula")
            }
            return
        }
        finishFilterEdit(in: &workbook)
    }

    /// Removes the rows of `range` that repeat an earlier one in `columns`,
    /// and says how many went, or why none could.
    func removeDuplicates(
        in range: CellRange, comparing columns: [Int], hasHeader: Bool, in workbook: inout Workbook
    ) -> String {
        let index = activeIndex(in: workbook)
        let removed: Int
        do {
            removed = try workbook.sheets[index].removeDuplicates(in: range, comparing: columns, hasHeader: hasHeader)
        } catch {
            switch error {
            case .mergedCells: return String(localized: "Sort.Failed.MergedCells")
            case .arrayFormula: return String(localized: "Sort.Failed.ArrayFormula")
            }
        }
        guard removed > 0 else { return String(localized: "RemoveDuplicates.None") }
        finishFilterEdit(in: &workbook)
        let remaining = range.normalized.rowRange.count - (hasHeader ? 1 : 0) - removed
        return String(format: String(localized: "RemoveDuplicates.Result"), removed, remaining)
    }

    /// Sorts the data around the selection by the selected cell's column.
    func sortSelection(ascending: Bool, in workbook: inout Workbook) {
        let (range, hasHeader) = dataRange(in: workbook)
        let column = min(max(selectedAddress.column, range.start.column), range.end.column)
        sort(range, by: [SortKey(column: column, isAscending: ascending)], hasHeader: hasHeader, in: &workbook)
    }

    /// Puts a filter on the data around the selection, or takes the sheet's
    /// filter away.
    func toggleAutoFilter(in workbook: inout Workbook) {
        guard allowsFiltering else { return }
        let index = activeIndex(in: workbook)
        let range = dataRange(in: workbook).range
        if let table = numbersSource?.tables[workbook.sheets[index].id] {
            table.toggleQuickFilter(in: &workbook.sheets[index])
        } else {
            workbook.sheets[index].toggleFilter(in: range)
        }
        if let active = workbook.sheets[index].filter(at: selectedAddress)?.range {
            filterColumn = min(max(selectedAddress.column, active.start.column), active.end.column)
        } else {
            filterColumn = nil
            if presentedPanel == .filter { presentedPanel = nil }
        }
        finishFilterEdit(in: &workbook)
    }

    func setFilter(_ criterion: AutoFilter.Criterion?, forColumn column: Int, in workbook: inout Workbook) {
        workbook.sheets[activeIndex(in: workbook)].setFilter(criterion, forColumn: column, at: selectedAddress)
        finishFilterEdit(in: &workbook)
    }

    func setColorFilter(_ color: String?, isText: Bool, forColumn column: Int, in workbook: inout Workbook) {
        workbook.setColorFilter(color, isText: isText, forColumn: column, onSheetAt: activeIndex(in: workbook), at: selectedAddress)
        finishFilterEdit(in: &workbook)
    }

    /// Shows every row again, keeping the filter's buttons.
    func clearFilters(in workbook: inout Workbook) {
        workbook.sheets[activeIndex(in: workbook)].clearFilterCriteria(at: selectedAddress)
        finishFilterEdit(in: &workbook)
    }

    /// Opens the filter panel on a column of the filter: the given one, or
    /// the selected cell's.
    func showFilter(forColumn column: Int? = nil, in workbook: Workbook) {
        guard allowsFiltering else { return }
        if let range = activeSheet(in: workbook).filter(at: selectedAddress)?.range {
            let wanted = column ?? selectedAddress.column
            filterColumn = min(max(wanted, range.start.column), range.end.column)
        }
        presentedPanel = .filter
    }

    /// `SUBTOTAL` answers for the rows now showing, and the grid is measured
    /// without the ones now hidden.
    private func finishFilterEdit(in workbook: inout Workbook) {
        workbook.recalculate()
        clampSelection(to: activeSheet(in: workbook))
        refreshMetrics(in: workbook)
    }
}

/// What a level of the sort panel orders by.
enum SortOnKind: String, CaseIterable, Identifiable {
    case values, cellColor, fontColor, customList

    var id: String { rawValue }

    var title: String {
        switch self {
        case .values: return String(localized: "Sort.SortOn.Values")
        case .cellColor: return String(localized: "Sort.SortOn.CellColor")
        case .fontColor: return String(localized: "Sort.SortOn.FontColor")
        case .customList: return String(localized: "Sort.SortOn.CustomList")
        }
    }

    init(_ order: SortKey.Order) {
        switch order {
        case .value: self = .values
        case .cellColor: self = .cellColor
        case .fontColor: self = .fontColor
        case .customList: self = .customList
        }
    }

    /// The order a level starts with on changing to this kind: the first of
    /// the line's colours, or an empty list.
    func order(colors: [String?]) -> SortKey.Order {
        switch self {
        case .values: return .value
        case .cellColor: return .cellColor(colors.first ?? nil)
        case .fontColor: return .fontColor(colors.first ?? nil)
        case .customList: return .customList([])
        }
    }
}

extension SortKey {
    /// A custom list as it is typed: its items between commas.
    static func listItems(from text: String) -> [String] {
        text.split(whereSeparator: { ",、，".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The lists the panel offers ready-made: the days of the week and the
    /// months of the year, short and in full.
    static var presetLists: [[String]] {
        let calendar = Calendar.current
        return [calendar.shortWeekdaySymbols, calendar.weekdaySymbols, calendar.shortMonthSymbols, calendar.monthSymbols]
    }
}

extension Worksheet {
    /// The fill or text colours of the cells a sort level goes by, each
    /// once, in the order they first appear; nil is no colour of its own.
    func sortColors(ofLine line: Int, in range: CellRange, isLeftToRight: Bool, text: Bool) -> [String?] {
        let box = range.normalized
        var seen = Set<String?>()
        var colors: [String?] = []
        for address in storedAddresses(in: isLeftToRight
            ? CellRange(start: CellAddress(row: line, column: box.start.column), end: CellAddress(row: line, column: box.end.column))
            : CellRange(start: CellAddress(row: box.start.row, column: line), end: CellAddress(row: box.end.row, column: line)))
            .sorted(by: { ($0.row, $0.column) < ($1.row, $1.column) }) {
            let style = self[address].styleWithoutRuns
            let color = (text ? style.textColorHex : style.fillColorHex)?.uppercased()
            if seen.insert(color).inserted { colors.append(color) }
        }
        if seen.insert(nil).inserted { colors.append(nil) }
        return colors
    }
}

/// The conditions the filter panel offers for one column.
enum FilterConditionKind: String, CaseIterable, Identifiable {
    case equals, doesNotEqual, greaterThan, greaterThanOrEqual, lessThan, lessThanOrEqual
    case contains, doesNotContain, beginsWith, endsWith, top, bottom
    case aboveAverage, belowAverage
    case today, yesterday, tomorrow, thisWeek, lastWeek, nextWeek, thisMonth, lastMonth, nextMonth
    case thisQuarter, lastQuarter, nextQuarter, thisYear, lastYear, nextYear, yearToDate

    var id: String { rawValue }

    var canCombine: Bool { dynamicFilter == nil && self != .top && self != .bottom }

    /// The filter that needs no value typed: one measured against the
    /// column's average, or against today.
    var dynamicFilter: DynamicFilter? { DynamicFilter(rawValue: rawValue) }

    var title: String {
        switch self {
        case .equals: return String(localized: "Filter.Condition.Equals")
        case .doesNotEqual: return String(localized: "Filter.Condition.DoesNotEqual")
        case .greaterThan: return String(localized: "Filter.Condition.GreaterThan")
        case .greaterThanOrEqual: return String(localized: "Filter.Condition.GreaterThanOrEqual")
        case .lessThan: return String(localized: "Filter.Condition.LessThan")
        case .lessThanOrEqual: return String(localized: "Filter.Condition.LessThanOrEqual")
        case .contains: return String(localized: "Filter.Condition.Contains")
        case .doesNotContain: return String(localized: "Filter.Condition.DoesNotContain")
        case .beginsWith: return String(localized: "Filter.Condition.BeginsWith")
        case .endsWith: return String(localized: "Filter.Condition.EndsWith")
        case .top: return String(localized: "Filter.Condition.Top")
        case .bottom: return String(localized: "Filter.Condition.Bottom")
        case .aboveAverage: return String(localized: "Filter.Condition.AboveAverage")
        case .belowAverage: return String(localized: "Filter.Condition.BelowAverage")
        case .today: return String(localized: "Filter.Condition.Today")
        case .yesterday: return String(localized: "Filter.Condition.Yesterday")
        case .tomorrow: return String(localized: "Filter.Condition.Tomorrow")
        case .thisWeek: return String(localized: "Filter.Condition.ThisWeek")
        case .lastWeek: return String(localized: "Filter.Condition.LastWeek")
        case .nextWeek: return String(localized: "Filter.Condition.NextWeek")
        case .thisMonth: return String(localized: "Filter.Condition.ThisMonth")
        case .lastMonth: return String(localized: "Filter.Condition.LastMonth")
        case .nextMonth: return String(localized: "Filter.Condition.NextMonth")
        case .thisQuarter: return String(localized: "Filter.Condition.ThisQuarter")
        case .lastQuarter: return String(localized: "Filter.Condition.LastQuarter")
        case .nextQuarter: return String(localized: "Filter.Condition.NextQuarter")
        case .thisYear: return String(localized: "Filter.Condition.ThisYear")
        case .lastYear: return String(localized: "Filter.Condition.LastYear")
        case .nextYear: return String(localized: "Filter.Condition.NextYear")
        case .yearToDate: return String(localized: "Filter.Condition.YearToDate")
        }
    }

    /// Text taken literally inside a wildcard pattern.
    private static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if "*?~".contains(character) { result.append("~") }
            result.append(character)
        }
        return result
    }

    private static func unescaped(_ text: String) -> String? {
        var result = ""
        var isEscaping = false
        for character in text {
            if isEscaping {
                result.append(character)
                isEscaping = false
            } else if character == "~" {
                isEscaping = true
            } else if character == "*" || character == "?" {
                return nil
            } else {
                result.append(character)
            }
        }
        return isEscaping ? nil : result
    }

    /// The criterion this condition and the typed value stand for, or nil
    /// when the value does not suit it.
    func criterion(for value: String) -> AutoFilter.Criterion? {
        if let dynamicFilter { return .dynamic(dynamicFilter) }
        let value = value.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        switch self {
        case .equals: return .conditions(.init(.equal, value))
        case .doesNotEqual: return .conditions(.init(.notEqual, value))
        case .greaterThan: return .conditions(.init(.greaterThan, value))
        case .greaterThanOrEqual: return .conditions(.init(.greaterThanOrEqual, value))
        case .lessThan: return .conditions(.init(.lessThan, value))
        case .lessThanOrEqual: return .conditions(.init(.lessThanOrEqual, value))
        case .contains: return .conditions(.init(.equal, "*" + Self.escaped(value) + "*"))
        case .doesNotContain: return .conditions(.init(.notEqual, "*" + Self.escaped(value) + "*"))
        case .beginsWith: return .conditions(.init(.equal, Self.escaped(value) + "*"))
        case .endsWith: return .conditions(.init(.equal, "*" + Self.escaped(value)))
        case .top, .bottom:
            guard let count = Double(value), count >= 1 else { return nil }
            return .top(count: count.rounded(.down), isBottom: self == .bottom)
        default:
            return nil
        }
    }

    /// The condition and value the panel shows for a criterion, when it is
    /// one the panel can offer: a single condition, or so many items.
    static func described(_ criterion: AutoFilter.Criterion?) -> (kind: FilterConditionKind, value: String)? {
        switch criterion {
        case .conditions(let condition, nil, _):
            let value = condition.value
            switch condition.comparison {
            case .greaterThan: return (.greaterThan, value)
            case .greaterThanOrEqual: return (.greaterThanOrEqual, value)
            case .lessThan: return (.lessThan, value)
            case .lessThanOrEqual: return (.lessThanOrEqual, value)
            case .equal, .notEqual:
                let isEqual = condition.comparison == .equal
                if let plain = unescaped(value) { return (isEqual ? .equals : .doesNotEqual, plain) }
                if value.hasPrefix("*"), value.hasSuffix("*"), value.count > 2,
                   let inner = unescaped(String(value.dropFirst().dropLast())) {
                    return (isEqual ? .contains : .doesNotContain, inner)
                }
                if isEqual, value.hasSuffix("*"), let inner = unescaped(String(value.dropLast())) {
                    return (.beginsWith, inner)
                }
                if isEqual, value.hasPrefix("*"), let inner = unescaped(String(value.dropFirst())) {
                    return (.endsWith, inner)
                }
                return (isEqual ? .equals : .doesNotEqual, value)
            }
        case .top(let count, false, let isBottom):
            return (isBottom ? .bottom : .top, CellValue.plainNumberString(count))
        case .dynamic(let filter):
            return FilterConditionKind(rawValue: filter.rawValue).map { ($0, "") }
        default:
            return nil
        }
    }
}
