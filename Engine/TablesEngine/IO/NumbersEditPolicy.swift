import Foundation

/// The changes to a workbook read from Numbers that can be saved back to it.
///
/// Saving patches the original document rather than writing a new one, so
/// that everything Tables doesn't read — styles, charts, images, categories —
/// comes through untouched. That only works for changes the patch can
/// express: values and formulas typed into cells, rows and columns inserted
/// and deleted where nothing Tables can't move depends on where they are,
/// rows and columns resized, sheets renamed, tables moved and named. Anything else is turned away as it's made,
/// rather than accepted and then lost when the document is saved.
public enum NumbersEditPolicy {
    public enum Violation: Error, Equatable, LocalizedError, Sendable {
        /// A formula Numbers can't be given: one using a function or a kind
        /// of reference it doesn't have.
        case formula
        case referencedSheet
        /// A change to a cell holding a formula Tables can't read, or in a
        /// pivot table.
        case protectedCell
        /// A change to sheets, tables, merged cells, hidden rows and the like.
        case structure
        /// Rows or columns inserted or deleted where something Tables can't
        /// move would be left behind.
        case movingCells
        /// A change to a table, or a sheet's name, stored as a base and
        /// collaboration's patches over it, which saving can't put together.
        case unmergedChanges

        public var errorDescription: String? {
            switch self {
            case .referencedSheet: return String(localized: "Numbers.Restriction.ReferencedSheet", bundle: .engine)
            case .formula: return String(localized: "Numbers.Restriction.Formula", bundle: .engine)
            case .protectedCell: return String(localized: "Numbers.Restriction.ProtectedCell", bundle: .engine)
            case .structure: return String(localized: "Numbers.Restriction.Structure", bundle: .engine)
            case .movingCells: return String(localized: "Numbers.Restriction.MovingCells", bundle: .engine)
            case .unmergedChanges: return String(localized: "Numbers.Restriction.UnmergedChanges", bundle: .engine)
            }
        }
    }

    /// The most a table's columns can grow to: Numbers lays a row's cells
    /// out in a table of this many columns.
    public static let maximumColumnCount = 255

    /// `new` with every change from `old` that can't be saved taken back out,
    /// and the reason the first one couldn't be.
    ///
    /// Formatting Numbers can't be given — such as rotation — is the
    /// one exception: it is quietly put back as it was, so pasting keeps the
    /// values and the formatting that can be saved and leaves the rest
    /// behind.
    public static func reconcile(
        _ new: Workbook, from old: Workbook, source original: NumbersSource
    ) -> (workbook: Workbook, violation: Violation?) {
        guard old != new else { return (new, nil) }
        let source: NumbersSource
        do { source = try original.includingSheets(of: new) }
        catch { return (old, error as? Violation ?? .structure) }
        var baseline = old
        if old.sheets.contains(where: { new[$0.id] == nil }) {
            guard NumbersSheetRemoval.canRemove(Set(old.sheets.map(\.id)).subtracting(new.sheets.map(\.id)), from: old) else { return (old, .referencedSheet) }
            baseline.sheets.removeAll { new[$0.id] == nil }
        }
        for sheet in new.sheets where old[sheet.id] == nil {
            guard original.tables[sheet.id] == nil, let blank = source.imported[sheet.id] else { return (old, .structure) }
            baseline.sheets.append(blank)
        }
        if !source.matchesCanvases(of: baseline) {
            for index in baseline.sheets.indices {
                let id = baseline.sheets[index].id
                if old.canvas(containing: id) == nil, source.tables[id]?.sharesSheet == true,
                   let alias = source.imported[id]?.name {
                    baseline.sheets[index].name = alias
                }
            }
            baseline.canvases = source.imported.canvases
        }
        if let violation = structuralViolation(new, from: baseline, source: source) { return (old, violation) }

        var result = new
        for i in result.canvases.indices {
            for j in result.canvases[i].tables.indices where result.canvases[i].tables[j].name == nil {
                let id = result.canvases[i].tables[j].sheetID
                let native = source.tables[id]?.tableName ?? ""
                let renamed = original.imported[id].map { $0.name != new[id]?.name } ?? false
                result.canvases[i].tables[j].name = renamed || native.isEmpty ? new[id]?.name : native
            }
        }
        var violation: Violation?
        let sheetNames = NumbersSource.sheetNames(of: new, tables: source.tables)
        // Rows and columns moving rewrite the formulas reading them, and
        // the cells left where moved ones were aren't theirs to go back to.
        let moved = new.sheets.contains { old[$0.id] != nil && $0.origins != old[$0.id]?.origins }
        for (index, sheet) in new.sheets.enumerated() {
            guard let previous = baseline[sheet.id] else { return (old, .structure) }
            if original.tables[sheet.id] == nil && old[sheet.id] == nil {
                result.sheets[index].origins = previous.origins
                result.sheets[index].tableEdges = previous.tableEdges
            }
            guard sheet != previous, let table = source.tables[sheet.id],
                  let imported = source.imported[sheet.id] else { continue }
            for address in Set(sheet.cells.keys).union(previous.cells.keys) {
                let cell = sheet[address]
                guard cell != previous[address] else { continue }
                if let reason = problem(with: cell, was: previous[address], at: address, in: table, sheetNames: sheetNames) {
                    if moved { return (old, reason) }
                    result.sheets[index][address] = previous[address]
                    violation = violation ?? reason
                } else {
                    // The formatting a cell had where it was when the table
                    // was read, or for one in a row added since, the cell
                    // it took its formatting from.
                    let origin = fileAddress(of: address, in: sheet)
                    let formattedLike = formattingAddress(of: address, in: sheet)
                    var style = NumbersStyles.keepingWhatCanBeSaved(
                        cell.style, imported: formattedLike.map { imported[$0].style } ?? sheet.clearedStyle(at: address),
                        canFormat: table.canFormat, isRichText: origin.map { isRichText($0, in: table) } ?? false
                    )
                    if table.canWriteBorders && !table.isPivot { style.borderSides = cell.style.borderSides }
                    if origin == nil { style.showsCheckbox = cell.style.showsCheckbox }
                    if style != cell.style {
                        var coerced = cell
                        coerced.style = style
                        result.sheets[index][address] = coerced
                    }
                }
            }
        }
        // Formulas worked out from what was taken back need working out again.
        var needsRecalculation = violation != nil
        for index in result.sheets.indices {
            guard var filter = result.sheets[index].worksheetFilter, filter.numbersExclusions != nil,
                  result.sheets[index] != baseline[result.sheets[index].id] else { continue }
            let before = result.sheets[index].hiddenRows
            result.sheets[index].refreshQuickChoices(&filter)
            result.sheets[index].worksheetFilter = filter
            result.sheets[index].applyAutoFilter()
            if before != result.sheets[index].hiddenRows { needsRecalculation = true }
        }
        if needsRecalculation { result.recalculate() }
        if let conflict = NumbersWriter.pendingConflict(in: result, source: source) { return (old, conflict) }
        return (result, violation)
    }

    /// Why `workbook` can't be saved over the document it was read from, if
    /// it can't.
    public static func violation(in workbook: Workbook, source original: NumbersSource) -> Violation? {
        let source: NumbersSource
        do { source = try original.includingSheets(of: workbook) }
        catch { return error as? Violation ?? .structure }
        return contentViolation(in: workbook, source: source) ?? NumbersWriter.pendingConflict(in: workbook, source: source)
    }

    static func contentViolation(in workbook: Workbook, source: NumbersSource) -> Violation? {
        if let violation = structuralViolation(workbook, from: source.imported, source: source) { return violation }
        let sheetNames = NumbersSource.sheetNames(of: workbook, tables: source.tables)
        for sheet in workbook.sheets {
            guard let table = source.tables[sheet.id], let imported = source.imported[sheet.id] else { continue }
            for address in Set(sheet.cells.keys).union(imported.cells.keys) {
                if let reason = problem(with: sheet[address], was: imported[address], at: address, in: table, sheetNames: sheetNames) {
                    return reason
                }
            }
        }
        return nil
    }

    /// Why a cell can't be saved as it is now, if it can't. A formula's
    /// result changing is no change of its own.
    private static func problem(
        with cell: Cell, was original: Cell, at address: CellAddress, in table: NumbersSource.Table,
        sheetNames: [MergeOwners.UUID: String]
    ) -> Violation? {
        let edited = cell.formula != original.formula
            || cell.formula == nil && cell.value != original.value
            || cell.style.numberFormat != original.style.numberFormat
            || NumbersStyles.TextFormat(cell.style) != NumbersStyles.TextFormat(original.style)
            || NumbersStyles.CellFormat(cell.style) != NumbersStyles.CellFormat(original.style)
        if table.isPivot && cell.style.borderSides != original.style.borderSides { return .protectedCell }
        // Border layers are independent of the cell storage, including opaque formulas.
        guard edited else { return nil }
        if table.isPivot || table.protectedCells.contains(address) { return .protectedCell }
        if let formula = cell.formula, formula != original.formula {
            let context = NumbersFormula.Context(host: address, hostTable: table.uuid, sheetNames: sheetNames)
            if NumbersFormula.nodes(for: formula, context: context) == nil { return .formula }
        }
        return nil
    }

    /// Where the cell at `address` was when its table was read, or nil for
    /// one in a row or column inserted since.
    private static func fileAddress(of address: CellAddress, in sheet: Worksheet) -> CellAddress? {
        let origins = sheet.origins ?? SheetOrigins()
        guard let row = origins.row(address.row), let column = origins.column(address.column) else { return nil }
        return CellAddress(row: row, column: column)
    }

    private static func formattingAddress(of address: CellAddress, in sheet: Worksheet) -> CellAddress? {
        let origins = sheet.origins ?? SheetOrigins()
        guard let row = origins.formatRow(address.row), let column = origins.column(address.column) else { return nil }
        return CellAddress(row: row, column: column)
    }

    private static func isRichText(_ address: CellAddress, in table: NumbersSource.Table) -> Bool {
        table.storage[address].flatMap(NumbersCellStorage.init)?.type == NumbersCellStorage.CellType.richText
    }

    /// Why the change from `old` to `new` touches more than cells, sizes, and
    /// rows and columns that can be moved, if it does.
    private static func structuralViolation(_ new: Workbook, from old: Workbook, source: NumbersSource) -> Violation? {
        let ids = new.sheets.map(\.id)
        guard new.definedNames == old.definedNames else { return .structure }
        if ids != old.sheets.map(\.id) || ids != source.imported.sheets.map(\.id) {
            guard ids.count == old.sheets.count, Set(ids) == Set(old.sheets.map(\.id)) else { return .structure }
            guard !source.archive.patchedObjects.contains(NumbersReader.documentIdentifier) else { return .unmergedChanges }
            if let sidebar = source.sheetSidebar, source.archive.patchedObjects.contains(sidebar) { return .unmergedChanges }
            var groups: [UInt64: [Worksheet.ID]] = [:]
            for sheet in source.imported.sheets {
                guard let id = source.tables[sheet.id]?.sheetIdentifier else { return .structure }
                groups[id, default: []].append(sheet.id)
            }
            var remaining = ids[...]
            while let first = remaining.first {
                guard let id = source.tables[first]?.sheetIdentifier, let group = groups[id],
                      remaining.starts(with: group) else { return .structure }
                remaining = remaining.dropFirst(group.count)
            }
        }
        if let violation = canvasViolation(new, from: old, source: source) { return violation }
        for sheet in new.sheets {
            guard let previous = old[sheet.id], sheet != previous else { continue }
            // A sheet takes its name from Numbers' sheet when it has the
            // sheet to itself; one of several tables is named after both.
            if sheet.name != previous.name, source.tables[sheet.id].map({ $0.sharesSheet || $0.sheetIdentifier == nil }) ?? true {
                return .structure
            }
            guard sheet.isHidden == previous.isHidden, sheet.kind == previous.kind,
                  sheet.tabColorHex == previous.tabColorHex,
                  sheet.charts == previous.charts,
                  NumbersChart.accepts(sheet.numbersCharts, from: previous.numbersCharts),
                  sheet.formControls == previous.formControls else { return .structure }
            if sheet.columnCount > previous.columnCount, sheet.columnCount > maximumColumnCount { return .structure }
            guard let table = source.tables[sheet.id], let imported = source.imported[sheet.id] else { continue }
            if let violation = unmergedViolation(sheet, from: previous, table: table, source: source) { return violation }
            if table.hasPendingParts, sheet.rowCount != previous.rowCount || sheet.columnCount != previous.columnCount
                || sheet.mergedRanges != previous.mergedRanges || sheet.worksheetFilter != previous.worksheetFilter {
                return .unmergedChanges
            }

            if sheet.comments != previous.comments {
                guard source.allowsComments(in: sheet.id) else { return .structure }
                for (address, comment) in sheet.comments where previous.comments[address] != comment {
                    guard sheet.contains(address), comment.kind == .thread, !comment.isResolved, !comment.isAlwaysVisible,
                          !comment.entries.isEmpty else { return .structure }
                    if let file = fileAddress(of: address, in: sheet), let bytes = table.storage[file] {
                        guard let cell = NumbersCellStorage(bytes),
                              cell.key(of: NumbersComments.field) == nil || imported.comments[file] != nil
                        else { return .protectedCell }
                    }
                }
            }
            if sheet.worksheetFilter != previous.worksheetFilter || sheet.worksheetFilter != nil {
                guard table.acceptsQuickFilter(sheet) else { return .structure }
            }
            let moved = sheet.origins?.hasMoved ?? false
            if sheet.dataValidations != imported.dataValidations || moved && !imported.dataValidations.isEmpty {
                guard source.allowsMenus(in: sheet.id),
                      let before = try? NumbersMenu.cells(in: imported), let after = try? NumbersMenu.cells(in: sheet)
                else { return .structure }
                for address in after.keys {
                    let file = fileAddress(of: address, in: sheet)
                    let previousMenu = file.flatMap { before[$0] }
                    if previousMenu == after[address] { continue }
                    guard sheet[address].formula == nil, sheet.mergedRange(containing: address) == nil,
                          !table.protectedCells.contains(address) else { return .protectedCell }
                    if let file, let bytes = table.storage[file] {
                        guard let cell = NumbersCellStorage(bytes),
                              cell.key(of: NumbersCellStorage.Field.control) == nil || previousMenu != nil
                        else { return .protectedCell }
                    }
                }
            }
            if moved || previous.origins?.hasMoved ?? false {
                if !canMoveCells(in: table, imported: imported, source: source) { return .movingCells }
                if !keepsEdges(sheet, table: table) { return .movingCells }
            } else {
                guard sheet.rowCount >= previous.rowCount, sheet.columnCount >= previous.columnCount else { return .structure }
                // Nothing writes these into a Numbers document, so a change to them would be lost on save.
                guard sheet.hyperlinks == previous.hyperlinks,
                      sheet.rowOutline == previous.rowOutline, sheet.columnOutline == previous.columnOutline
                else { return .structure }
            }
            if sheet.frozenRows != previous.frozenRows || sheet.frozenColumns != previous.frozenColumns {
                guard sheet.frozenRows == 0 || sheet.frozenRows == table.headerRows,
                      sheet.frozenColumns == 0 || sheet.frozenColumns == table.headerColumns else { return .structure }
            }
            if sheet.mergedRanges != previous.mergedRanges {
                guard !table.isPivot, !moved else { return .structure }
                let removed = table.trackedMerges.subtracting(sheet.mergedRanges)
                if !removed.isEmpty {
                    do {
                        _ = try NumbersUnmerge(removing: removed, table: table, archive: source.archive) { source.archive[$0]?.message }
                    } catch { return error as? Violation ?? .structure }
                }
                let footer = sheet.rowCount - min(sheet.rowCount, table.footerRows)
                for box in sheet.mergedRanges where !previous.mergedRanges.contains(box) {
                    guard box == box.normalized, !box.isSingleCell, sheet.contains(box.start), sheet.contains(box.end),
                          box.start.row <= 65535, box.rowRange.count <= 65535,
                          box.start.column <= 65535, box.columnRange.count <= 65535,
                          (box.start.row < table.headerRows) == (box.end.row < table.headerRows),
                          (box.start.column < table.headerColumns) == (box.end.column < table.headerColumns),
                          (box.start.row < footer) == (box.end.row < footer),
                          !sheet.mergedRanges.contains(where: { $0 != box && $0.intersects(box) }),
                          !table.protectedCells.contains(where: box.contains),
                          !sheet.storedAddresses(in: box).contains(where: { $0 != box.start && !sheet[$0].isBlank })
                    else { return .structure }
                }
            }
            if sheet.hiddenRows != previous.hiddenRows || sheet.hiddenColumns != previous.hiddenColumns {
                if moved { return .movingCells }
                if !canHide(sheet, table: table, imported: imported) { return .structure }
            }
            if table.isPivot, sheet.rowCount != previous.rowCount || sheet.columnCount != previous.columnCount {
                return .structure
            }
        }
        return nil
    }

    private static func canvasViolation(_ new: Workbook, from old: Workbook, source: NumbersSource) -> Violation? {
        guard new.canvases.map(\.id) == old.canvases.map(\.id) else { return .structure }
        for (canvas, previous) in zip(new.canvases, old.canvases) where canvas != previous {
            guard canvas.tables.map(\.sheetID) == previous.tables.map(\.sheetID) else { return .structure }
            if canvas.name != previous.name {
                guard !canvas.name.isEmpty else { return .structure }
                if let first = canvas.tables.first, let id = source.tables[first.sheetID]?.sheetIdentifier,
                   source.archive.patchedObjects.contains(id) { return .unmergedChanges }
            }
            for (table, before) in zip(canvas.tables, previous.tables) where table != before {
                guard let read = source.tables[table.sheetID] else { return .structure }
                // A table placed nowhere in the file has no position to move.
                if table.x != before.x || table.y != before.y, read.canvasOrigin == nil || read.infoIdentifier == nil {
                    return .structure
                }
                if table.name != before.name, table.name?.isEmpty == true { return .structure }
                var rewrites: [UInt64] = []
                if table.name != before.name || table.showsName != before.showsName { rewrites.append(read.modelIdentifier) }
                if table.x != before.x || table.y != before.y, let id = read.infoIdentifier { rewrites.append(id) }
                if table.name != before.name { rewrites += source.pivotOwners(for: read) }
                if rewrites.contains(where: source.archive.patchedObjects.contains) { return .unmergedChanges }
            }
        }
        return nil
    }

    /// Why a change to a table can't be saved for collaboration's changes
    /// to what saving it rewrites, if it can't: the table's own objects, or
    /// for a new name, the sheet's.
    private static func unmergedViolation(
        _ sheet: Worksheet, from previous: Worksheet, table: NumbersSource.Table, source: NumbersSource
    ) -> Violation? {
        if sheet.name != previous.name,
           table.hasUnmergedChanges || table.sheetIdentifier.map(source.archive.patchedObjects.contains) ?? false {
            return .unmergedChanges
        }
        guard table.hasUnmergedChanges else { return nil }
        var renamedBack = sheet
        renamedBack.name = previous.name
        return renamedBack == previous ? nil : .unmergedChanges
    }

    /// Whether rows and columns can be inserted into and deleted from a
    /// table: only where everything that follows cells by where they are is
    /// something Tables moves along with them.
    public static func canMoveCells(in table: NumbersSource.Table, imported: Worksheet, source: NumbersSource) -> Bool {
        !source.hasLinkedContent && !table.isPivot && !table.hasUnmergedChanges && !table.hasPendingParts
            && table.rowHeaderBuckets <= 1
            && imported.mergedRanges.isEmpty && imported.hiddenRows.isEmpty && imported.hiddenColumns.isEmpty
            // A formula Tables can't read can't be told where its cells went:
            // neither the cells it refers to nor its own.
            && source.tables.values.allSatisfy { other in
                other.protectedCells.isEmpty
                    || other.modelIdentifier != table.modelIdentifier && !refers(to: table, from: other)
            }
    }

    /// Whether the formulas Tables can't read in `other` may refer to
    /// `table`'s cells.
    private static func refers(to table: NumbersSource.Table, from other: NumbersSource.Table) -> Bool {
        guard let references = other.protectedReferences else { return true }
        guard !references.isEmpty else { return false }
        return table.uuid.map(references.contains) ?? true
    }

    /// The formatting a table keeps: number formats, and the styles
    /// `NumbersStyles` can write where the table has a list of styles to keep
    /// them in. A pivot table is Numbers' own to format, and one
    /// collaboration left unmerged takes no changes at all.
    public static func formatting(in table: NumbersSource.Table) -> FormattingKinds {
        if table.isPivot || table.hasUnmergedChanges { return [] }
        var kinds: FormattingKinds = table.canFormat ? [.numberFormats, .styles, .fonts, .indents] : .numberFormats
        if !table.hasPendingParts { kinds.insert(.merging) }
        if table.canWriteBorders { kinds.insert(.borders) }
        return kinds
    }

    /// Whether the rows and columns shown or hidden since the table was read
    /// can be: those Numbers knows by a UUID, and hidden by hand rather than
    /// by a filter or a pivot table.
    private static func canHide(_ sheet: Worksheet, table: NumbersSource.Table, imported: Worksheet) -> Bool {
        let rows = sheet.hiddenRows.symmetricDifference(imported.hiddenRows)
        let locked = table.allowsQuickFilters ? table.hidden.lockedRows.subtracting(table.hidden.filteredRows) : table.hidden.lockedRows
        let columns = sheet.hiddenColumns.symmetricDifference(imported.hiddenColumns)
        return table.hasHiddenStates && !table.isPivot
            && rows.allSatisfy { $0 < min(table.rowCount, table.rowIdentifiers.count) && !locked.contains($0) }
            && columns.allSatisfy {
                $0 < min(table.columnCount, table.columnIdentifiers.count) && !table.hidden.lockedColumns.contains($0)
            }
    }

    /// Whether the header rows and columns and the footer rows are still the
    /// ones the table had, in their places.
    private static func keepsEdges(_ sheet: Worksheet, table: NumbersSource.Table) -> Bool {
        let origins = sheet.origins ?? SheetOrigins()
        let headerRows = (0..<table.headerRows).allSatisfy { origins.row($0) == $0 }
        let headerColumns = (0..<table.headerColumns).allSatisfy { origins.column($0) == $0 }
        let footers = (0..<table.footerRows).allSatisfy { offset in
            origins.row(sheet.rowCount - 1 - offset) == table.rowCount - 1 - offset
        }
        return headerRows && headerColumns && footers && sheet.rowCount > table.headerRows + table.footerRows
    }
}
