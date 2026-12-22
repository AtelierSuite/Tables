import Foundation

/// The hidden rows and columns of a Numbers table. Numbers knows them not by
/// index but by the UUID each row and column keeps as it moves, listing the
/// state of each one hidden — by hand, by a filter, by a pivot table — on the
/// table model's `TST.HiddenStatesOwnerArchive`, sorted by UUID.
public enum NumbersHiddenStates {
    public typealias UUID = MergeOwners.UUID

    public struct Hidden: Equatable, Sendable {
        /// Hidden by hand, which can be undone.
        public var rows: Set<Int> = []
        public var columns: Set<Int> = []
        /// Hidden by a filter or a pivot table, which Numbers would only hide
        /// again.
        var filteredRows: Set<Int> = []
        var alsoHiddenByHand: Set<Int> = []
        public var lockedRows: Set<Int> = []
        public var lockedColumns: Set<Int> = []
    }

    /// Each row's and column's UUID by its index, from the table's
    /// `TST.ColumnRowUIDMapArchive`; empty where it can't be told.
    public static func identifiers(_ map: ProtobufMessage?) -> (rows: [UUID], columns: [UUID]) {
        func list(sorted: Int, uidForIndex: Int) -> [UUID] {
            guard let map else { return [] }
            let uids = map.messages(sorted).compactMap { UUID($0) }
            let forIndex = map.uints(uidForIndex).map(Int.init)
            guard uids.count == map.messages(sorted).count, forIndex.allSatisfy({ $0 < uids.count }) else { return [] }
            return forIndex.map { uids[$0] }
        }
        return (list(sorted: 4, uidForIndex: 6), list(sorted: 1, uidForIndex: 3))
    }

    public static func hidden(in model: ProtobufMessage, rows: [UUID], columns: [UUID]) -> Hidden {
        var hidden = Hidden()
        guard let states = model.message(70)?.messages(2).first else { return hidden }
        func read(_ extent: ProtobufMessage?, identifiers: [UUID], rows: Bool) {
            guard let extent, extent.has(2) else { return }
            let indices = Dictionary(identifiers.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { $1 })
            for state in extent.messages(2) {
                guard let uid = UUID(state.message(1)), let index = indices[uid] else { continue }
                if rows && state.bool(3) {
                    hidden.filteredRows.insert(index)
                    if state.bool(2) { hidden.alsoHiddenByHand.insert(index) }
                }
                if state.bool(3) || state.bool(4) {
                    if rows { hidden.lockedRows.insert(index) } else { hidden.lockedColumns.insert(index) }
                } else if state.bool(2) {
                    if rows { hidden.rows.insert(index) } else { hidden.columns.insert(index) }
                }
            }
        }
        read(states.message(3), identifiers: rows, rows: true)
        read(states.message(2), identifiers: columns, rows: false)
        return hidden
    }

    /// The table model with these rows and columns hidden by hand and no
    /// others, or nil if it keeps no hidden states to set.
    public static func model(
        _ model: ProtobufMessage, hidingRows rows: Set<Int>, columns: Set<Int>,
        rowIdentifiers: [UUID], columnIdentifiers: [UUID], filtered: Set<Int>? = nil
    ) -> ProtobufMessage? {
        guard var owner = model.message(70), var states = owner.messages(2).first,
              var columnExtent = states.message(2), var rowExtent = states.message(3) else { return nil }
        setHidden(rows, identifiers: rowIdentifiers, filtered: filtered, in: &rowExtent)
        setHidden(columns, identifiers: columnIdentifiers, in: &columnExtent)
        states.set(2, message: columnExtent)
        states.set(3, message: rowExtent)
        var allStates = owner.messages(2)
        allStates[0] = states
        owner.set(2, messages: allStates)
        var model = model
        model.set(70, message: owner)
        return model
    }

    private static func setHidden(_ indices: Set<Int>, identifiers: [UUID], filtered: Set<Int>? = nil, in extent: inout ProtobufMessage) {
        let wanted = Set(indices.compactMap { $0 < identifiers.count ? identifiers[$0] : nil })
        var states: [UUID: ProtobufMessage] = [:]
        for state in extent.messages(2) {
            if let uid = UUID(state.message(1)) { states[uid] = state }
        }
        let excluded = filtered.map { rows in Set(rows.compactMap { identifiers.indices.contains($0) ? identifiers[$0] : nil }) }
        for uid in Set(states.keys).union(wanted).union(excluded ?? []) {
            var state = states[uid] ?? {
                var identifier = ProtobufMessage()
                identifier.set(1, uint: uid.lower)
                identifier.set(2, uint: uid.upper)
                var state = ProtobufMessage()
                state.set(1, message: identifier)
                return state
            }()
            if state.bool(4) || (state.bool(3) && excluded == nil) { continue }
            if let excluded {
                if excluded.contains(uid) { state.set(3, bool: true) }
                else { state.set(3, []) }
            }
            if wanted.contains(uid) {
                state.set(2, bool: true)
            } else {
                state.set(2, [])
            }
            // A row or column shown again is dropped from the list, as
            // Numbers drops it, unless it is hidden some other way too.
            states[uid] = state.bool(3) || state.bool(4) || state.bool(2) ? state : nil
        }
        let sorted = states.keys.sorted { ($0.upper, $0.lower) < ($1.upper, $1.lower) }
        extent.set(2, messages: sorted.map { states[$0]! })
    }
}

extension NumbersSource.Table {
    public var allowsQuickFilters: Bool { quickFilterID != nil }

    private var quickFilter: AutoFilter {
        let start = CellAddress(row: max(0, headerRows - 1), column: 0)
        let end = CellAddress(row: rowCount - footerRows - 1, column: columnCount - 1)
        var filter = AutoFilter(range: CellRange(start: start, end: end))
        filter.numbersExclusions = [:]
        if headerRows == 0 {
            filter.includesFirstRow = true
            filter.hiddenButtons = Set(0..<columnCount)
        }
        return filter
    }

    public func toggleQuickFilter(in sheet: inout Worksheet) {
        guard acceptsQuickFilter(sheet) else { return }
        if sheet.worksheetFilter != nil { sheet.clearWorksheetFilter(remove: true) }
        else { sheet.worksheetFilter = quickFilter }
    }

    func readQuickFilter(in sheet: inout Worksheet, model: ProtobufMessage, archive: IWAArchive) -> UInt64? {
        guard !isPivot, !hasUnmergedChanges, !hasPendingParts, let uuid, rowCount == sheet.rowCount, columnCount == sheet.columnCount,
              columnCount > 0, headerRows >= 0, footerRows >= 0, headerRows < rowCount, footerRows < rowCount - headerRows,
              rowIdentifiers.count == rowCount, Set(rowIdentifiers).count == rowCount,
              let owner = model.message(70), owner.messages(2).count == 1,
              let extent = owner.message(2)?.message(3), !extent.has(7), !extent.has(10),
              !extent.messages(2).contains(where: { $0.bool(4) }),
              let id = extent.message(8)?.uint(1), !archive.patchedObjects.contains(id),
              id != model.message(38)?.uint(1), id != owner.message(2)?.message(2)?.message(8)?.uint(1),
              let object = archive[id], object.type == NumbersReader.ObjectType.filterSet else { return nil }
        let set = object.message
        let rules = set.messages(7)
        guard set.uint(1) == 0, !set.has(3), !set.bool(4), !set.has(6),
              set.uints(5) == (0...rules.count).map(UInt64.init),
              rules.isEmpty || set.bool(2) else { return nil }
        var filter = quickFilter
        for rule in rules {
            guard let predicate = rule.message(1), predicate.uint(1) == 54, !predicate.bool(8),
                  let ref = predicate.message(4)?.message(4), ref.bool(6), !ref.bool(7),
                  MergeOwners.UUID(ref.message(3)) == uuid, let column = ref.int(2),
                  filter.range.columnRange.contains(column), filter.numbersExclusions?[column] == nil,
                  let list = predicate.message(5), list.uint(1) == 11 else { return nil }
            let entries = list.messages(10)
            let excluded = entries.compactMap(QuickFilterRule.value)
            guard !excluded.isEmpty, excluded.count == entries.count else { return nil }
            filter.numbersExclusions?[column] = Set(excluded)
        }
        sheet.refreshQuickChoices(&filter)
        filter.filteredRows = sheet.rowsFilteredOut(by: filter)
        guard filter.filteredRows == hidden.filteredRows,
              filter.filteredRows.count == (extent.messages(2).filter { $0.bool(3) }).count else { return nil }
        filter.rowsHiddenByHand = hidden.alsoHiddenByHand
        sheet.nativeFilteredRows = []
        if set.bool(2) { sheet.worksheetFilter = filter }
        return id
    }

    func acceptsQuickFilter(_ sheet: Worksheet) -> Bool {
        guard allowsQuickFilters, sheet.rowCount == rowCount, sheet.columnCount == columnCount,
              sheet.origins?.hasMoved != true else { return false }
        guard let filter = sheet.worksheetFilter else { return true }
        guard let exclusions = filter.numbersExclusions, filter.range == quickFilter.range,
              filter.includesFirstRow == quickFilter.includesFirstRow, filter.hiddenButtons == quickFilter.hiddenButtons,
              Set(exclusions.keys) == Set(filter.columns.keys), filter.filteredRows.isSubset(of: sheet.hiddenRows)
        else { return false }
        return exclusions.allSatisfy { column, values in
            filter.range.columnRange.contains(column) && !values.isEmpty && values.allSatisfy { QuickFilterRule.entry($0) != nil }
        }
    }

    func writeQuickFilter(_ filter: AutoFilter?, into set: inout ProtobufMessage) throws {
        guard let uuid else { throw NumbersEditPolicy.Violation.structure }
        let rules = try (filter?.numbersExclusions ?? [:]).sorted { $0.key < $1.key }.map {
            try QuickFilterRule.rule(column: $0.key, excluded: $0.value, table: uuid)
        }
        set.set(2, bool: filter != nil)
        set.set(5, (0...rules.count).map { .varint(UInt64($0)) })
        set.set(7, messages: rules)
    }
}

extension Worksheet {
    func setQuickFilter(_ criterion: AutoFilter.Criterion?, offset: Int, filter: inout AutoFilter) -> Bool {
        guard let criterion else {
            filter.numbersExclusions?[offset] = nil
            filter.columns[offset] = nil
            return true
        }
        guard case .values(let values, let blanks, let dates) = criterion, dates.isEmpty, let rows = filter.dataRows else { return false }
        let allowed = Set(values.map { $0.lowercased() })
        var excluded: Set<NumbersFilterValue> = []
        for row in rows {
            let cell = self[CellAddress(row: row, column: offset)]
            let text = AutoFilter.text(of: cell)
            if text.isEmpty ? !blanks : !allowed.contains(text.lowercased()) {
                let value = NumbersFilterValue(cell)
                guard QuickFilterRule.entry(value) != nil else { return false }
                excluded.insert(value)
            }
        }
        filter.numbersExclusions?[offset] = excluded.isEmpty ? nil : excluded
        filter.columns[offset] = excluded.isEmpty ? nil : criterion
        return true
    }

    func refreshQuickChoices(_ filter: inout AutoFilter) {
        guard let exclusions = filter.numbersExclusions, let rows = filter.dataRows else { return }
        for (column, excluded) in exclusions {
            var shown: Set<String> = []
            var blanks = false
            for row in rows {
                let cell = self[CellAddress(row: row, column: column)]
                guard !excluded.contains(NumbersFilterValue(cell)) else { continue }
                let text = AutoFilter.text(of: cell)
                if text.isEmpty { blanks = true } else { shown.insert(text) }
            }
            filter.columns[column] = .values(shown, includesBlanks: blanks)
        }
    }
}

enum NumbersFilterValue: Hashable, Sendable {
    case scalar(CellValue), date(Double), duration(Double)

    init(_ cell: Cell) {
        guard case .number(let value) = cell.value else { self = .scalar(cell.value); return }
        let format = cell.style.numberFormat
        if format == NumbersCellStorage.durationFormat { self = .duration(value) }
        else if CellFormatter.isDateFormat(format) { self = .date(value) }
        else { self = .scalar(cell.value) }
    }
}

private enum QuickFilterRule {
    static func value(_ message: ProtobufMessage) -> NumbersFilterValue? {
        if let text = message.string(4) { return .scalar(.text(text)) }
        if let number = message.double(1), number.isFinite { return .scalar(.number(number)) }
        if let seconds = message.double(5), seconds.isFinite {
            return .date(NumbersCellStorage.epochSerial + seconds / NumbersCellStorage.secondsPerDay)
        }
        if let seconds = message.double(6), seconds.isFinite, !message.has(7) {
            return .duration(seconds / NumbersCellStorage.secondsPerDay)
        }
        if message.has(8) { return .scalar(.boolean(message.bool(8))) }
        return message.fields.isEmpty ? .scalar(.empty) : nil
    }

    static func entry(_ value: NumbersFilterValue) -> ProtobufMessage? {
        var message = ProtobufMessage()
        switch value {
        case .date(let serial):
            message.set(5, [.fixed64(((serial - NumbersCellStorage.epochSerial) * NumbersCellStorage.secondsPerDay).bitPattern)])
        case .duration(let days):
            message.set(6, [.fixed64((days * NumbersCellStorage.secondsPerDay).bitPattern)])
        case .scalar(.text(let text)): message.set(4, bytes: Array(text.utf8))
        case .scalar(.number(let number)) where number.isFinite:
            message.set(1, [.fixed64(number.bitPattern)])
            let decimal = NumbersCellStorage.decimal128(number)
            for offset in [0, 8] {
                let bits = decimal[offset..<(offset + 8)].reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                message.set(2 + offset / 8, uint: bits)
            }
        case .scalar(.boolean(let flag)): message.set(8, bool: flag)
        case .scalar(.empty): break
        default: return nil
        }
        return message
    }

    static func rule(column: Int, excluded: Set<NumbersFilterValue>, table: MergeOwners.UUID) throws -> ProtobufMessage {
        func fields(_ pairs: (Int, UInt64)...) -> ProtobufMessage {
            var message = ProtobufMessage()
            for (field, value) in pairs { message.set(field, uint: value) }
            return message
        }
        var ref = fields((2, UInt64(column)), (4, 0), (5, 0), (6, 1), (7, 0))
        ref.set(3, message: fields((1, table.lower), (2, table.upper)))
        var subject = fields((1, 4), (8, 0), (9, 0))
        subject.set(4, message: ref)
        var list = fields((1, 11))
        let entries = excluded.compactMap(entry).map { ($0.encoded(), $0) }
            .sorted { $0.0.lexicographicallyPrecedes($1.0) }.map { $0.1 }
        guard entries.count == excluded.count else { throw NumbersEditPolicy.Violation.structure }
        list.set(10, messages: entries)
        var predicate = fields((1, 54), (2, 0), (3, 0), (8, 0))
        predicate.set(4, message: subject)
        predicate.set(5, message: list)
        predicate.set(6, message: fields((1, 0)))
        var cross = ProtobufMessage()
        cross.set(1, message: fields((2, table.lower & 0xffffffff), (3, table.lower >> 32),
                                     (4, table.upper & 0xffffffff), (5, table.upper >> 32)))
        var cell = fields((1, 36))
        cell.set(26, message: fields((1, UInt64(column) << 1), (2, 0)))
        cell.set(28, message: cross)
        var nodes = ProtobufMessage(), formula = ProtobufMessage(), rule = ProtobufMessage()
        nodes.set(1, messages: [cell, fields((1, 16), (2, 168), (3, 1))])
        formula.set(1, message: nodes)
        predicate.set(7, message: formula)
        rule.set(1, message: predicate)
        return rule
    }
}
