import SwiftUI
import UniformTypeIdentifiers
import TablesEngine

extension Workbook {
    /// Whether this is `other` with nothing changed but the zoom its sheets
    /// open at: kept with the document, but no step to undo.
    func differsOnlyInZoom(from other: Workbook) -> Bool {
        guard sheets.count == other.sheets.count, sheets.map(\.zoomScale) != other.sheets.map(\.zoomScale) else {
            return false
        }
        var aligned = other
        for index in aligned.sheets.indices { aligned.sheets[index].zoomScale = sheets[index].zoomScale }
        return aligned == self
    }
}

/// Every mutation the UI performs on the document, in one place so the grid,
/// the toolbars and the keyboard commands all go through the same code.
extension EditorState {

    // MARK: - Editing

    func beginEditing(_ address: CellAddress, in workbook: Workbook, replacingWith seed: String? = nil) {
        let sheet = activeSheet(in: workbook)
        guard sheet.contains(address) else { return }
        // A merged region has one editable cell: the one whose content it shows.
        let target = sheet.mergedRange(containing: address)?.normalized.start ?? address
        select(target, in: sheet)
        // A locked cell on a protected sheet says so now, not after typing.
        guard !sheet.isReadOnly(at: target) else {
            errorMessage = ProtectionPolicy.Violation.lockedCell.localizedDescription
            return
        }
        editingAddress = target
        editingText = seed ?? sheet.editableText(at: target)
        scrollTarget = target
    }

    func cancelEditing() {
        editingAddress = nil
        editingText = ""
        isFormulaBarActive = false
        pendingReferenceRange = nil
    }

    // MARK: - Building formulas by pointing

    /// Writes `range` into the formula being typed. Repeated calls replace the
    /// reference inserted last, so dragging grows one reference instead of
    /// appending a trail of them.
    func insertReference(_ range: CellRange, in workbook: Workbook) {
        guard isEnteringFormula else { return }
        let reference = range.normalized.a1

        if let previous = pendingReferenceRange {
            let previousText = previous.normalized.a1
            if editingText.hasSuffix(previousText) {
                editingText.removeLast(previousText.count)
            }
        } else if let last = editingText.last, last.isLetter || last.isNumber || last == ")" {
            // Following a completed term, join with an operator the user can replace.
            editingText.append("+")
        }
        editingText += reference
        pendingReferenceRange = range.normalized
    }

    /// Ends a pointing sequence so the next tap starts a fresh reference.
    func finishReferenceInsertion() {
        pendingReferenceRange = nil
    }

    /// Writes the in-progress text into its cell and recalculates.
    ///
    /// `keepingEditor` carries the current mode to the next cell: pressing Return
    /// or Tab while typing lands you typing in the neighbour, rather than
    /// dropping back to selection and making you re-open the editor.
    func commitEditing(
        in workbook: inout Workbook,
        then advance: MoveDirection? = .down,
        keepingEditor: Bool = false
    ) {
        guard let address = editingAddress else { return }
        let wasEditingInFormulaBar = isFormulaBarActive
        let index = activeIndex(in: workbook)
        let existing = workbook.sheets[index][address]
        let entered = CellInputParser.cell(from: editingText, replacing: existing)
        // An entry the cell's validation rule fails is not written, and the
        // selection stays on the cell for another try.
        let isRefused = entered != existing
            && refuses(entered, typedAs: editingText, at: address, in: workbook)
        if !isRefused {
            workbook.sheets[index][address] = entered
            workbook.recalculate()
        }

        editingAddress = nil
        editingText = ""
        isFormulaBarActive = false
        pendingReferenceRange = nil
        select(address)

        guard let advance, !isRefused else { return }
        move(advance, in: workbook.sheets[index])
        if keepingEditor {
            beginEditing(selectedAddress, in: workbook)
            isFormulaBarActive = wasEditingInFormulaBar
        }
    }

    /// Ticks a checkbox, or clears it. A checkbox showing what a formula
    /// came to is the formula's to change.
    func toggleCheckbox(at address: CellAddress, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let cell = workbook.sheets[index][address]
        guard cell.style.showsCheckbox, cell.formula == nil, case .boolean(let isOn) = cell.value else { return }
        workbook.sheets[index][address].value = .boolean(!isOn)
        workbook.recalculate()
    }

    /// Replaces the contents of every selected cell, keeping formatting.
    func clearContents(in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let targets = selectedStoredAddresses(in: workbook.sheets[index])
        guard !targets.isEmpty else { return }
        for address in targets {
            var cell = workbook.sheets[index][address]
            cell.value = .empty
            cell.formula = nil
            workbook.sheets[index][address] = cell
        }
        workbook.recalculate()
    }

    func clearFormatting(in workbook: inout Workbook) {
        guard !formatting.isEmpty else { return }
        let index = activeIndex(in: workbook)
        for address in selectedStoredAddresses(in: workbook.sheets[index]) {
            var cell = workbook.sheets[index][address]
            cell.style = workbook.sheets[index].clearedStyle(at: address)
            workbook.sheets[index][address] = cell
        }
    }

    // MARK: - Walking the selection

    /// Visits every selected address once, across all of the selected ranges.
    ///
    /// Ranges are allowed to overlap — two fingers can easily draw crossing
    /// boxes — and an address in an overlap must still be visited only once:
    /// half the edits here read the cell they are about to write, so a second
    /// visit would decrement a font size twice. Overlaps are tested against the
    /// earlier ranges rather than collected into a set, because a selection can
    /// be the whole sheet and that set would be larger than the sheet's own
    /// contents.
    func forEachSelectedAddress(_ body: (CellAddress) -> Void) {
        let ranges = selectedRanges
        for (index, range) in ranges.enumerated() {
            range.forEachAddress { address in
                guard !ranges[..<index].contains(where: { $0.contains(address) }) else { return }
                body(address)
            }
        }
    }

    /// The selected addresses the sheet actually holds a cell for, once each.
    func selectedStoredAddresses(in sheet: Worksheet) -> [CellAddress] {
        let ranges = selectedRanges
        guard ranges.count > 1 else { return sheet.storedAddresses(in: selection) }
        var result: [CellAddress] = []
        for (index, range) in ranges.enumerated() {
            for address in sheet.storedAddresses(in: range)
            where !ranges[..<index].contains(where: { $0.contains(address) }) {
                result.append(address)
            }
        }
        return result
    }

    // MARK: - Formatting

    /// The style shown in the inspector: the anchor cell's, which is what edits build on.
    func representativeStyle(in workbook: Workbook) -> CellStyle {
        activeSheet(in: workbook)[selectedAddress].style
    }

    func applyStyle(in workbook: inout Workbook, _ transform: (inout CellStyle) -> Void) {
        guard !formatting.isEmpty else { return }
        let index = activeIndex(in: workbook)

        // A cell the sheet never stored has the default style, so a change that
        // leaves the default alone — switching bold off, say — cannot show on
        // one. Skipping those keeps a whole-sheet selection from writing an
        // entry for every cell in the grid to store nothing.
        var probe = CellStyle.default
        transform(&probe)
        guard !probe.isDefault else {
            for address in selectedStoredAddresses(in: workbook.sheets[index]) {
                var cell = workbook.sheets[index][address]
                transform(&cell.style)
                workbook.sheets[index][address] = cell
            }
            return
        }

        forEachSelectedAddress { address in
            guard workbook.sheets[index].contains(address) else { return }
            var cell = workbook.sheets[index][address]
            transform(&cell.style)
            workbook.sheets[index][address] = cell
        }
    }

    func toggleBold(in workbook: inout Workbook) {
        guard formatting.contains(.styles) else { return }
        let target = !representativeStyle(in: workbook).isBold
        applyStyle(in: &workbook) { $0.isBold = target }
    }

    func toggleItalic(in workbook: inout Workbook) {
        guard formatting.contains(.styles) else { return }
        let target = !representativeStyle(in: workbook).isItalic
        applyStyle(in: &workbook) { $0.isItalic = target }
    }

    func toggleUnderline(in workbook: inout Workbook) {
        guard formatting.contains(.styles) else { return }
        let target = !representativeStyle(in: workbook).isUnderlined
        applyStyle(in: &workbook) { $0.isUnderlined = target }
    }

    func toggleStrikethrough(in workbook: inout Workbook) {
        guard formatting.contains(.styles) else { return }
        let target = !representativeStyle(in: workbook).isStruckThrough
        applyStyle(in: &workbook) { $0.isStruckThrough = target }
    }

    // MARK: - Structure

    private func selectedRowRange(in sheet: Worksheet) -> ClosedRange<Int> {
        let box = selection.normalized
        return box.start.row...min(box.end.row, max(0, sheet.rowCount - 1))
    }

    private func selectedColumnRange(in sheet: Worksheet) -> ClosedRange<Int> {
        let box = selection.normalized
        return box.start.column...min(box.end.column, max(0, sheet.columnCount - 1))
    }

    func addRows(_ count: Int = 1, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].addRows(count)
        finishStructuralEdit(in: workbook)
    }

    func addColumns(_ count: Int = 1, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].addColumns(count)
        finishStructuralEdit(in: workbook)
    }

    /// Whether rows and columns can be inserted and deleted, saying why not
    /// when they can't.
    private func allowsInsertingOrDeleting() -> Bool {
        guard allowsInsertingAndDeleting else {
            errorMessage = NumbersEditPolicy.Violation.movingCells.localizedDescription
            return false
        }
        return true
    }

    /// Inserts blank cells at the selection, or deletes the selected cells,
    /// moving their neighbours along. Says why when it cannot.
    func shiftCells(_ direction: CellShiftDirection, inserting: Bool, in workbook: inout Workbook) {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex(in: workbook)
        let id = workbook.sheets[index].id
        let range = selection.normalized
        let isDone = !hasMultipleSelections && (inserting
            ? workbook.insertCells(at: range, on: id, shifting: direction)
            : workbook.deleteCells(in: range, on: id, shifting: direction))
        guard isDone else {
            errorMessage = String(localized: "CellMenu.ShiftFailed")
            return
        }
        finishStructuralEdit(in: workbook)
    }

    func insertRows(above: Bool, in workbook: inout Workbook) {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex(in: workbook)
        let range = selectedRowRange(in: workbook.sheets[index])
        let target = above ? range.lowerBound : range.upperBound + 1
        let snapshot = workbook
        workbook.sheets[index].insertRows(range.count, at: target)
        workbook.chartsFollow(
            .insert(index: target, count: range.count), axis: .row, on: workbook.sheets[index].id, before: snapshot
        )
        workbook.recalculate()
        finishStructuralEdit(in: workbook)
    }

    func insertColumns(before: Bool, in workbook: inout Workbook) {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex(in: workbook)
        let range = selectedColumnRange(in: workbook.sheets[index])
        let target = before ? range.lowerBound : range.upperBound + 1
        let snapshot = workbook
        workbook.sheets[index].insertColumns(range.count, at: target)
        workbook.chartsFollow(
            .insert(index: target, count: range.count), axis: .column, on: workbook.sheets[index].id, before: snapshot
        )
        workbook.recalculate()
        finishStructuralEdit(in: workbook)
    }

    func movableLineBounds(isColumn: Bool, in sheet: Worksheet) -> Range<Int> {
        let total = isColumn ? sheet.columnCount : sheet.rowCount
        guard let edges = sheet.tableEdges else { return 0..<total }
        if isColumn { return min(edges.headerColumns, total)..<total }
        let start = min(edges.headerRows, total)
        return start..<max(start, total - edges.footerRows)
    }

    @discardableResult
    func moveRows(_ range: ClosedRange<Int>, to destination: Int, in workbook: inout Workbook) -> Bool {
        guard allowsInsertingOrDeleting() else { return false }
        let index = activeIndex(in: workbook)
        let id = workbook.sheets[index].id
        guard workbook.moveRows(range, on: id, to: destination) else { return false }
        let start = destination > range.upperBound ? destination - range.count : destination
        let moved = start...(start + range.count - 1)
        selectEntireRows(moved, in: workbook.sheets[index])
        anchor = CellAddress(row: moved.lowerBound, column: 0)
        finishStructuralEdit(in: workbook)
        return true
    }

    @discardableResult
    func moveColumns(_ range: ClosedRange<Int>, to destination: Int, in workbook: inout Workbook) -> Bool {
        guard allowsInsertingOrDeleting() else { return false }
        let index = activeIndex(in: workbook)
        let id = workbook.sheets[index].id
        guard workbook.moveColumns(range, on: id, to: destination) else { return false }
        let start = destination > range.upperBound ? destination - range.count : destination
        let moved = start...(start + range.count - 1)
        selectEntireColumns(moved, in: workbook.sheets[index])
        anchor = CellAddress(row: 0, column: moved.lowerBound)
        finishStructuralEdit(in: workbook)
        return true
    }

    func deleteSelectedRows(in workbook: inout Workbook) {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex(in: workbook)
        let snapshot = workbook
        let rows = selectedRowRange(in: workbook.sheets[index])
        workbook.sheets[index].removeRows(rows)
        workbook.chartsFollow(
            .remove(range: rows), axis: .row, on: workbook.sheets[index].id, before: snapshot
        )
        workbook.recalculate()
        finishStructuralEdit(in: workbook)
    }

    func deleteSelectedColumns(in workbook: inout Workbook) {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex(in: workbook)
        let snapshot = workbook
        let columns = selectedColumnRange(in: workbook.sheets[index])
        workbook.sheets[index].removeColumns(columns)
        workbook.chartsFollow(
            .remove(range: columns), axis: .column, on: workbook.sheets[index].id, before: snapshot
        )
        workbook.recalculate()
        finishStructuralEdit(in: workbook)
    }

    func setSelectedRows(hidden: Bool, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].setRows(selectedRowRange(in: workbook.sheets[index]), hidden: hidden)
        finishStructuralEdit(in: workbook)
    }

    func setSelectedColumns(hidden: Bool, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].setColumns(selectedColumnRange(in: workbook.sheets[index]), hidden: hidden)
        finishStructuralEdit(in: workbook)
    }

    /// Whether any row the selection runs through is hidden, or any column.
    func selectionHasHiddenLines(columns: Bool, in workbook: Workbook) -> Bool {
        let sheet = activeSheet(in: workbook)
        return columns ? sheet.hiddenColumns.contains(where: selectedColumnRange(in: sheet).contains)
            : sheet.hiddenRows.contains(where: selectedRowRange(in: sheet).contains)
    }

    func unhideEverything(in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].unhideAll()
        finishStructuralEdit(in: workbook)
    }

    // MARK: - Outlines

    /// Groups the selected rows or columns one level deeper.
    func groupSelection(_ axis: OutlineAxis, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let sheet = workbook.sheets[index]
        workbook.sheets[index].group(axis == .row ? selectedRowRange(in: sheet) : selectedColumnRange(in: sheet), axis: axis)
        finishStructuralEdit(in: workbook)
    }

    func ungroupSelection(_ axis: OutlineAxis, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let sheet = workbook.sheets[index]
        workbook.sheets[index].ungroup(axis == .row ? selectedRowRange(in: sheet) : selectedColumnRange(in: sheet), axis: axis)
        finishStructuralEdit(in: workbook)
    }

    /// Whether any selected line is grouped, so there is something to ungroup.
    func canUngroupSelection(_ axis: OutlineAxis, in workbook: Workbook) -> Bool {
        let sheet = activeSheet(in: workbook)
        let lines = axis == .row ? selectedRowRange(in: sheet) : selectedColumnRange(in: sheet)
        return sheet.outline(axis).levels.keys.contains(where: lines.contains)
    }

    /// Collapses an outline group when it is open and expands it when not:
    /// what its button does.
    func toggleOutlineGroup(_ group: LineOutline.Group, axis: OutlineAxis, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        if workbook.sheets[index].isCollapsed(group, axis: axis) {
            workbook.sheets[index].expand(group, axis: axis)
        } else {
            workbook.sheets[index].collapse(group, axis: axis)
        }
        finishStructuralEdit(in: workbook)
    }

    /// Shows only the first `level` levels of an outline.
    func showOutlineLevels(_ level: Int, axis: OutlineAxis, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].showOutlineLevels(level, axis: axis)
        finishStructuralEdit(in: workbook)
    }

    func resizeColumn(_ column: Int, to width: Double, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].columnWidths[column] = max(Worksheet.minimumColumnWidth, width)
        finishStructuralEdit(in: workbook)
    }

    func resizeRow(_ row: Int, to height: Double, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].rowHeights[row] = max(Worksheet.minimumRowHeight, height)
        workbook.sheets[index].fittedRows.remove(row)
        finishStructuralEdit(in: workbook)
    }

    /// Sizes a column to its widest visible entry.
    func fitColumn(_ column: Int, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let sheet = workbook.sheets[index]
        var widest = Worksheet.minimumColumnWidth
        // Walking the column's stored cells rather than its rows: an empty cell
        // measures nothing, and a sheet is thousands of rows long before it is
        // thousands of cells deep in any one column.
        for (address, cell) in sheet.cells
        where address.column == column && !sheet.hiddenRows.contains(address.row) {
            let text = CellFormatter.displayText(for: cell)
            guard !text.isEmpty else { continue }
            let estimate = Double(text.count) * cell.style.fontSize * 0.62 + 20
            widest = max(widest, estimate)
        }
        workbook.sheets[index].columnWidths[column] = min(420, widest)
        finishStructuralEdit(in: workbook)
    }

    /// Sizes the selection's rows to their contents.
    func fitSelectedRows(in workbook: inout Workbook) {
        workbook.sheets[activeIndex(in: workbook)].fitRows(selection.normalized.rowRange)
        finishStructuralEdit(in: workbook)
    }

    private func finishStructuralEdit(in workbook: Workbook) {
        clampSelection(to: activeSheet(in: workbook))
        refreshMetrics(in: workbook)
    }

    // MARK: - Merged cells

    /// True when the selection describes a region worth merging: more than one
    /// cell, and not already exactly one merge.
    func canMergeSelection(in workbook: Workbook) -> Bool {
        let sheet = activeSheet(in: workbook)
        let box = sheet.expandedToMerges(selection)
        return !box.isSingleCell && !sheet.mergedRanges.contains(box)
    }

    func canUnmergeSelection(in workbook: Workbook) -> Bool {
        let sheet = activeSheet(in: workbook)
        return sheet.mergedRanges.contains { $0.intersects(selection.normalized) }
    }

    /// Merges the selection into one cell. As in Excel, the top-left cell's
    /// content survives and everything else in the region is discarded, and
    /// its borders become the merge's.
    func mergeSelection(in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let box = workbook.sheets[index].expandedToMerges(selection)
        guard !box.isSingleCell else { return }
        guard workbook.sheets[index].mergeKeepingFirstCell(box) else {
            errorMessage = String(localized: "Error.Merge.CrossesExistingMerge")
            return
        }
        // Formulas elsewhere may have pointed at what was just discarded.
        workbook.recalculate()
        anchor = box.start
        selection = box
        additionalSelections = []
    }

    /// Splits every merged region the selection touches back into single cells.
    func unmergeSelection(in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        workbook.sheets[index].unmerge(selection.normalized)
    }

    // MARK: - Clipboard

    func copySelection(in workbook: Workbook) {
        let sheet = activeSheet(in: workbook)
        let box = selection.normalized
        clipboard = box.rowRange.map { row in
            box.columnRange.map { column in sheet[CellAddress(row: row, column: column)] }
        }
        clipboardComments = box.rowRange.map { row in
            box.columnRange.map { column in sheet.comments[CellAddress(row: row, column: column)] }
        }
        clipboardOrigin = box.start
        let text = plainText(for: box, in: sheet)
        let html = ClipboardHTML.html(for: box, in: sheet)
        #if canImport(UIKit)
        var item: [String: Any] = [UTType.utf8PlainText.identifier: text]
        if let html { item[UTType.html.identifier] = html }
        UIPasteboard.general.setItems([item])
        clipboardChangeCount = UIPasteboard.general.changeCount
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if let html { NSPasteboard.general.setString(html, forType: .html) }
        clipboardChangeCount = NSPasteboard.general.changeCount
        #endif
    }

    /// Keeps the selection's formatting to brush onto other cells.
    func copyFormatting(in workbook: Workbook) {
        let sheet = activeSheet(in: workbook)
        let box = selection.normalized
        copiedFormats = box.rowRange.map { row in
            box.columnRange.map { column in sheet[CellAddress(row: row, column: column)].styleWithoutRuns }
        }
    }

    /// Brushes the kept formatting over the selection; over one cell, over as many as were copied.
    func pasteFormatting(in workbook: inout Workbook) {
        guard let copiedFormats, !copiedFormats.isEmpty else { return }
        let index = activeIndex(in: workbook)
        let box = selection.normalized
        workbook.sheets[index].paintFormats(copiedFormats, over: box)
        if box.start == box.end {
            let end = CellAddress(
                row: min(box.start.row + copiedFormats.count - 1, workbook.sheets[index].rowCount - 1),
                column: min(box.start.column + (copiedFormats.first?.count ?? 1) - 1, workbook.sheets[index].columnCount - 1))
            selection = CellRange(start: box.start, end: end)
            additionalSelections = []
        }
    }

    /// Whether the cells last copied here are still what the pasteboard holds.
    var hasCurrentClipboard: Bool {
        guard let clipboard, !clipboard.isEmpty else { return false }
        #if canImport(UIKit)
        return clipboardChangeCount == UIPasteboard.general.changeCount
        #else
        return clipboardChangeCount == NSPasteboard.general.changeCount
        #endif
    }

    /// Text copied from another app as rows of fields. A copy from a
    /// spreadsheet ends in a line break, which is not one more row.
    static func pastedRows(from text: String) -> [[String]] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        return lines.map { line in line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    }

    /// Cutting takes the comments too; they come back wherever the cells are pasted.
    func cutSelection(in workbook: inout Workbook) {
        copySelection(in: workbook)
        additionalSelections = []
        clearContents(in: &workbook)
        let index = activeIndex(in: workbook)
        let box = selection.normalized
        workbook.sheets[index].comments = workbook.sheets[index].comments.filter { !box.contains($0.key) }
    }

    func paste(_ options: PasteOptions = PasteOptions(), in workbook: inout Workbook) {
        if hasCurrentClipboard, let clipboard {
            paste(cells: clipboard, comments: clipboardComments, from: clipboardOrigin, options: options, in: &workbook)
            return
        }
        let sheet = workbook.sheets[activeIndex(in: workbook)]
        let origin = selection.normalized.start
        let inherited: (Int, Int) -> CellStyle = { rowOffset, columnOffset in
            let (row, column) = options.transposes ? (columnOffset, rowOffset) : (rowOffset, columnOffset)
            return sheet[CellAddress(row: origin.row + row, column: origin.column + column)].styleWithoutRuns
        }
        #if canImport(UIKit)
        let html = UIPasteboard.general.data(forPasteboardType: UTType.html.identifier).flatMap { String(data: $0, encoding: .utf8) }
        let text = UIPasteboard.general.string
        #else
        let html = NSPasteboard.general.string(forType: .html)
        let text = NSPasteboard.general.string(forType: .string)
        #endif
        if let html, let cells = ClipboardHTML.cells(from: html, inheriting: inherited) {
            paste(cells: cells, options: options, in: &workbook)
            return
        }
        guard let text, !text.isEmpty else { return }
        let cells = Self.pastedRows(from: text).enumerated().map { rowOffset, row in
            row.enumerated().map { columnOffset, field in
                CellInputParser.cell(from: field, inheriting: inherited(rowOffset, columnOffset))
            }
        }
        paste(cells: cells, options: options, in: &workbook)
    }

    /// Pastes cells at the selection, as Excel's paste does: relative
    /// references in formulas move by the distance pasted, comments come
    /// along, and what was a spilled value lands as a value of its own.
    private func paste(
        cells: [[Cell]], comments: [[CellComment?]] = [], from source: CellAddress? = nil,
        options: PasteOptions = PasteOptions(), in workbook: inout Workbook
    ) {
        let index = activeIndex(in: workbook)
        let origin = selection.normalized.start
        let pasted = workbook.sheets[index].paste(cells, comments: comments, from: source, at: origin, options: options)
        workbook.recalculate()
        anchor = origin
        selection = pasted
        additionalSelections = []
    }

    // MARK: - Frozen panes

    /// Keeps the first `rows` rows and `columns` columns in view while the
    /// rest scrolls; zero for both lets go.
    func freezePanes(rows: Int, columns: Int, in workbook: inout Workbook) {
        guard allowsHeaderFreeze else { return }
        let index = activeIndex(in: workbook)
        let sheet = workbook.sheets[index]
        workbook.sheets[index].frozenRows = min(max(0, rows), max(0, sheet.rowCount - 1))
        workbook.sheets[index].frozenColumns = min(max(0, columns), max(0, sheet.columnCount - 1))
    }

    /// Freezes the rows above and the columns before the selection, as
    /// Excel's Freeze Panes does.
    func freezePanesAtSelection(in workbook: inout Workbook) {
        let start = selection.normalized.start
        freezePanes(rows: start.row, columns: start.column, in: &workbook)
    }

    // MARK: - View options

    /// Turns one of the active sheet's view options — gridlines, headings
    /// and the like — on or off. Kept where frozen panes are, so a document
    /// with nowhere to keep those has nowhere to keep these.
    func setViewOption(_ option: WritableKeyPath<Worksheet, Bool>, to isOn: Bool, in workbook: inout Workbook) {
        guard allowsFreezingPanes else { return }
        let index = activeIndex(in: workbook)
        guard workbook.sheets[index][keyPath: option] != isOn else { return }
        workbook.sheets[index][keyPath: option] = isOn
        refreshMetrics(in: workbook)
    }

    // MARK: - Zoom

    /// Shows the active sheet at the zoom it was saved at, as it comes into
    /// view as a grid of its own. A table on a canvas is shown at the
    /// canvas's zoom, which picking another table leaves alone.
    func adoptSavedZoom(in workbook: Workbook) {
        guard activeCanvas(in: workbook) == nil else { return }
        let saved = Double(activeSheet(in: workbook).zoomScale) / 100
        zoom = min(max(saved, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    /// Keeps the zoom the active sheet is shown at with the sheet, so it
    /// opens at that zoom again: after a pinch, or a step of the menus'.
    func keepZoom(in workbook: inout Workbook) {
        guard allowsFreezingPanes, activeCanvas(in: workbook) == nil else { return }
        let index = activeIndex(in: workbook)
        let percent = Int((zoom * 100).rounded())
        guard workbook.sheets[index].zoomScale != percent else { return }
        workbook.sheets[index].zoomScale = percent
    }

    // MARK: - Fill and move

    /// Fills `target` from the selection, as letting go of the fill handle
    /// does, and selects what was filled.
    func fillSelection(to target: CellRange, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let source = selection.normalized
        guard !hasMultipleSelections, workbook.sheets[index].autoFill(from: source, to: target) else { return }
        workbook.recalculate()
        anchor = target.normalized.start
        selection = target.normalized
    }

    /// Moves the selected cells so their top-left lands on `destination`, or
    /// copies them there, as dropping a dragged selection does.
    func moveSelection(to destination: CellAddress, copying: Bool, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let source = selection.normalized
        guard !hasMultipleSelections,
              workbook.moveCells(source, on: workbook.sheets[index].id, to: destination, copying: copying) else { return }
        anchor = destination
        selection = CellRange(
            start: destination,
            end: CellAddress(
                row: destination.row + source.end.row - source.start.row,
                column: destination.column + source.end.column - source.start.column))
    }

    private func plainText(for range: CellRange, in sheet: Worksheet) -> String {
        range.rowRange.map { row in
            range.columnRange
                .map { CellFormatter.displayText(for: sheet[CellAddress(row: row, column: $0)]) }
                .joined(separator: "\t")
        }
        .joined(separator: "\n")
    }

    // MARK: - Sheets

    func addSheet(in workbook: inout Workbook) {
        guard allowsChangingSheets(in: workbook) else { return }
        commitEditing(in: &workbook, then: nil)
        let id = workbook.addSheet()
        selectSheet(id, in: workbook)
    }

    func duplicateActiveSheet(in workbook: inout Workbook) {
        guard allowsChangingSheets(in: workbook) else { return }
        commitEditing(in: &workbook, then: nil)
        guard let id = workbook.duplicateSheet(activeSheet(in: workbook).id) else { return }
        selectSheet(id, in: workbook)
    }

    func deleteSheet(_ id: Worksheet.ID, in workbook: inout Workbook) {
        guard allowsChangingSheets(in: workbook) else { return }
        commitEditing(in: &workbook, then: nil)
        guard workbook.sheets.count > 1 else {
            errorMessage = String(localized: "Error.Workbook.NeedsOneSheet")
            return
        }
        let wasActive = activeSheet(in: workbook).id == id
        if let numbersSource {
            var proposed = workbook
            guard proposed.removeSheet(id) else { return }
            let checked = NumbersEditPolicy.reconcile(proposed, from: workbook, source: numbersSource)
            if let violation = checked.violation {
                errorMessage = violation.localizedDescription
                return
            }
            workbook = checked.workbook
        } else {
            workbook.removeSheet(id)
        }
        if wasActive, let first = workbook.visibleSheets.first {
            selectSheet(first.id, in: workbook)
        }
    }

    /// Hides or reveals a sheet, leaving at least one on the tab strip.
    func setSheet(_ id: Worksheet.ID, hidden: Bool, in workbook: inout Workbook) {
        guard allowsChangingSheets(in: workbook) else { return }
        commitEditing(in: &workbook, then: nil)
        guard workbook.setSheet(id, hidden: hidden) else {
            errorMessage = String(localized: "Error.Workbook.NeedsOneVisibleSheet")
            return
        }
        if hidden {
            // The sheet just left the strip; don't leave the grid showing it.
            guard activeSheet(in: workbook).id == id,
                  let replacement = workbook.visibleSheets.first else { return }
            selectSheet(replacement.id, in: workbook)
        } else {
            selectSheet(id, in: workbook)
        }
    }

    // MARK: - Quick insert

    /// Wraps the selected range in a function and writes it just past the range.
    func insertAggregate(_ function: String, in workbook: inout Workbook) {
        let index = activeIndex(in: workbook)
        let sheet = workbook.sheets[index]
        let box = selection.normalized

        let target: CellAddress
        let reference: String
        if box.isSingleCell {
            // Nothing to summarize yet — just start the formula for the user.
            beginEditing(box.start, in: workbook, replacingWith: "=\(function)(")
            return
        } else if box.end.row + 1 < sheet.rowCount {
            target = CellAddress(row: box.end.row + 1, column: box.start.column)
            reference = CellRange(
                start: box.start,
                end: CellAddress(row: box.end.row, column: box.start.column)
            ).a1
        } else {
            target = CellAddress(row: box.start.row, column: min(box.end.column + 1, sheet.columnCount - 1))
            reference = CellRange(
                start: box.start,
                end: CellAddress(row: box.start.row, column: box.end.column)
            ).a1
        }

        var cell = workbook.sheets[index][target]
        cell.formula = "\(function)(\(reference))"
        cell.value = .empty
        workbook.sheets[index][target] = cell
        workbook.recalculate()
        select(target)
        scrollTarget = target
    }
}
