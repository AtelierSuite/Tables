import Foundation
import TablesEngine

/// The editing session behind one browser window: the document, the selection
/// and undo. A port of the Apple apps' `EditorState` and `EditorActions`
/// without SwiftUI, calling the same engine functions so editing behaves the
/// same everywhere. Text being typed lives in the page until it is committed.
final class WebSession {
    let id = UUID().uuidString
    enum MoveDirection: String { case up, down, left, right }
    var metricsCache = MetricsCache()

    struct Snapshot {
        var workbook: Workbook
        var activeSheetID: Worksheet.ID?
        var selection: CellRange
        var anchor: CellAddress
    }

    var document: WebDocument
    var activeSheetID: Worksheet.ID?
    var selection = CellRange(CellAddress(row: 0, column: 0))
    var additionalSelections: [CellRange] = []
    var anchor = CellAddress(row: 0, column: 0)

    var clipboard: [[Cell]]?
    var clipboardComments: [[CellComment?]] = []
    var clipboardOrigin: CellAddress?
    /// The text the last copy put on the system clipboard, so a paste of that
    /// same text can use the cells themselves, formulas and formatting included.
    var clipboardText: String?
    var copiedFormats: [[CellStyle]]?

    private(set) var undoStack: [Snapshot] = []
    private(set) var redoStack: [Snapshot] = []
    private static let undoLimit = 200

    /// Bumped whenever the document changes, so the page knows to redraw.
    private(set) var contentVersion = 0
    /// Bumped whenever row and column geometry, or the active sheet, changes.
    private(set) var layoutVersion = 0
    /// Changes since the last save.
    private(set) var isDirty = false
    /// A message for the user from the last action, such as why it couldn't happen.
    var message: String?

    var workbook: Workbook {
        get { document.workbook }
        set { document.workbook = newValue }
    }

    init(document: WebDocument) {
        self.document = document
        activeSheetID = document.workbook.visibleSheets.first?.id ?? document.workbook.sheets.first?.id
    }

    // MARK: - Sheet resolution

    var activeIndex: Int {
        if let activeSheetID, let index = workbook.index(of: activeSheetID) { return index }
        return 0
    }

    var activeSheet: Worksheet { workbook.sheets[activeIndex] }

    var formatting: FormattingKinds { document.formatting(in: activeSheet.id) }
    var allowsComments: Bool {
        document.numbersEditingSource?.allowsComments(in: activeSheet.id) ?? !document.isPlainText
    }
    var allowsFreezingPanes: Bool {
        guard let source = document.numbersEditingSource else { return !document.isPlainText }
        guard let table = source.tables[activeSheet.id] else { return false }
        return !table.hasUnmergedChanges && (table.headerRows > 0 || table.headerColumns > 0)
    }
    var allowsInsertingAndDeleting: Bool { document.allowsMovingCells(in: activeSheet.id) }
    /// Moving and naming the tables on a canvas, which Numbers documents keep
    /// too; delimited text has no tables to lay out.
    var allowsLayingOutTables: Bool { !document.isPlainText }
    var allowsArrangingCanvases: Bool {
        !document.isPlainText && (document.numbersSource?.allowsArrangingCanvases ?? true)
    }

    func selectSheet(_ id: Worksheet.ID) {
        guard workbook[id] != nil else { return }
        activeSheetID = id
        selection = CellRange(CellAddress(row: 0, column: 0))
        additionalSelections = []
        anchor = CellAddress(row: 0, column: 0)
        layoutVersion += 1
    }

    // MARK: - Changes and undo

    /// Runs a change to the document as one undoable step.
    func change(layout: Bool = false, _ body: () -> Void) {
        let before = snapshot()
        let previous = workbook
        body()
        guard workbook != previous else { return }
        // Whatever a protected sheet or workbook doesn't allow is taken back out.
        let (allowed, refusal) = ProtectionPolicy.reconcile(workbook, from: previous)
        if let refusal {
            message = refusal.localizedDescription
            workbook = allowed
            guard workbook != previous else { return }
        }
        if let source = document.numbersSource {
            let result = NumbersEditPolicy.reconcile(workbook, from: previous, source: source)
            if let violation = result.violation { message = violation.localizedDescription }
            workbook = result.workbook
            guard workbook != previous else { return }
        }
        do { try workbook.refreshChangedPivotSources(from: previous) }
        catch { message = (error as? PivotRefreshError)?.message ?? error.localizedDescription }
        undoStack.append(before)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
        markChanged(layout: layout || previous.sheets.map(\.hiddenRows) != workbook.sheets.map(\.hiddenRows))
    }

    func markChanged(layout: Bool) {
        contentVersion += 1
        if layout { layoutVersion += 1 }
        isDirty = true
    }

    func markSaved() {
        isDirty = false
    }

    private func snapshot() -> Snapshot {
        Snapshot(workbook: workbook, activeSheetID: activeSheetID, selection: selection, anchor: anchor)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        restore(next)
    }

    /// Brings the sheet that changed into view and lets go of anything the
    /// change took away, as the Apple apps' `showRestored` does.
    private func restore(_ snapshot: Snapshot) {
        let previous = workbook
        workbook = snapshot.workbook
        if let changed = workbook.changedSheetID(from: previous), changed != activeSheetID {
            activeSheetID = changed
        } else if activeSheetID.flatMap({ workbook[$0] }) == nil {
            activeSheetID = snapshot.activeSheetID
        }
        if activeSheetID == snapshot.activeSheetID {
            selection = snapshot.selection
            anchor = snapshot.anchor
        }
        additionalSelections = []
        clampSelection()
        markChanged(layout: true)
    }

    // MARK: - Selection

    var selectedAddress: CellAddress { selection.normalized.start }
    var selectedRanges: [CellRange] { additionalSelections + [selection] }
    var hasMultipleSelections: Bool { !additionalSelections.isEmpty }

    /// Keeps the selection inside the sheet after rows or columns disappear.
    func clampSelection() {
        let sheet = activeSheet
        func clamp(_ address: CellAddress) -> CellAddress {
            CellAddress(
                row: min(max(0, address.row), max(0, sheet.rowCount - 1)),
                column: min(max(0, address.column), max(0, sheet.columnCount - 1))
            )
        }
        selection = sheet.expandedToMerges(CellRange(start: clamp(selection.start), end: clamp(selection.end)))
        additionalSelections = additionalSelections.map {
            sheet.expandedToMerges(CellRange(start: clamp($0.start), end: clamp($0.end)))
        }
        anchor = clamp(anchor)
    }

    /// Selects a cell, growing the range to cover any merged region it falls
    /// inside so that clicking anywhere in a merge selects the whole of it.
    func select(_ address: CellAddress, extending: Bool = false) {
        let sheet = activeSheet
        if extending {
            let raw = CellRange(start: anchor, end: address)
            let expanded = sheet.expandedToMerges(raw)
            selection = expanded == raw.normalized ? raw : expanded
        } else {
            let merge = sheet.mergedRange(containing: address)
            anchor = merge?.normalized.start ?? address
            selection = merge ?? CellRange(address)
            additionalSelections = []
        }
    }

    /// Starts another range beside the ones already selected (Command-click).
    func addRange(startingAt address: CellAddress) {
        let sheet = activeSheet
        let completed = selection.normalized
        if !additionalSelections.contains(completed) { additionalSelections.append(completed) }
        let merge = sheet.mergedRange(containing: address)
        anchor = merge?.normalized.start ?? address
        selection = merge ?? CellRange(address)
    }

    func selectEntireRows(_ range: ClosedRange<Int>) {
        let sheet = activeSheet
        additionalSelections = []
        anchor = CellAddress(row: range.lowerBound, column: 0)
        selection = CellRange(start: anchor, end: CellAddress(row: range.upperBound, column: max(0, sheet.columnCount - 1)))
    }

    func selectEntireColumns(_ range: ClosedRange<Int>) {
        let sheet = activeSheet
        additionalSelections = []
        anchor = CellAddress(row: 0, column: range.lowerBound)
        selection = CellRange(start: anchor, end: CellAddress(row: max(0, sheet.rowCount - 1), column: range.upperBound))
    }

    func selectAll() {
        let sheet = activeSheet
        additionalSelections = []
        anchor = CellAddress(row: 0, column: 0)
        selection = CellRange(
            start: anchor, end: CellAddress(row: max(0, sheet.rowCount - 1), column: max(0, sheet.columnCount - 1)))
    }

    func move(_ direction: MoveDirection, extending: Bool = false) {
        let sheet = activeSheet
        let origin = extending ? selection.end : stepOrigin(for: direction)
        var row = origin.row
        var column = origin.column
        switch direction {
        case .up: row -= 1
        case .down: row += 1
        case .left: column -= 1
        case .right: column += 1
        }
        // Skip over hidden lines so arrow keys never land somewhere invisible.
        while row >= 0, row < sheet.rowCount, sheet.hiddenRows.contains(row) {
            row += (direction == .up) ? -1 : (direction == .down ? 1 : 0)
            if direction != .up && direction != .down { break }
        }
        while column >= 0, column < sheet.columnCount, sheet.hiddenColumns.contains(column) {
            column += (direction == .left) ? -1 : (direction == .right ? 1 : 0)
            if direction != .left && direction != .right { break }
        }
        guard row >= 0, row < sheet.rowCount, column >= 0, column < sheet.columnCount else { return }
        var target = CellAddress(
            row: min(max(0, row), max(0, sheet.rowCount - 1)),
            column: min(max(0, column), max(0, sheet.columnCount - 1))
        )
        if !extending, let merge = sheet.mergedRange(containing: target) {
            target = merge.normalized.start
        }
        select(target, extending: extending)
    }

    /// Jumps to the edge of the data in a direction, as Command-arrow does: to
    /// the last filled cell of a run, or the next filled cell past a gap.
    func moveToEdge(_ direction: MoveDirection, extending: Bool = false) {
        let sheet = activeSheet
        let origin = extending ? selection.end : selectedAddress
        let step: (Int, Int)
        switch direction {
        case .up: step = (-1, 0)
        case .down: step = (1, 0)
        case .left: step = (0, -1)
        case .right: step = (0, 1)
        }
        let target = sheet.dataEdge(from: origin, rowStep: step.0, columnStep: step.1)
        guard target != origin else { return }
        select(target, extending: extending)
    }

    private func stepOrigin(for direction: MoveDirection) -> CellAddress {
        guard let merge = activeSheet.mergedRange(containing: selectedAddress)?.normalized else { return selectedAddress }
        switch direction {
        case .down, .right: return merge.end
        case .up, .left: return merge.start
        }
    }

    func forEachSelectedAddress(_ body: (CellAddress) -> Void) {
        let ranges = selectedRanges
        for (index, range) in ranges.enumerated() {
            range.forEachAddress { address in
                guard !ranges[..<index].contains(where: { $0.contains(address) }) else { return }
                body(address)
            }
        }
    }

    func selectedStoredAddresses() -> [CellAddress] {
        let sheet = activeSheet
        let ranges = selectedRanges
        guard ranges.count > 1 else { return sheet.storedAddresses(in: selection) }
        var result: [CellAddress] = []
        for (index, range) in ranges.enumerated() {
            for address in sheet.storedAddresses(in: range) where !ranges[..<index].contains(where: { $0.contains(address) }) {
                result.append(address)
            }
        }
        return result
    }

    // MARK: - Editing

    /// The text the cell editor opens with: a formula with its `=`, or the value as typed.
    var editableText: String {
        let sheet = activeSheet
        let target = sheet.mergedRange(containing: selectedAddress)?.normalized.start ?? selectedAddress
        return sheet.editableText(at: target)
    }

    /// Writes typed text into the selected cell and recalculates, then moves on.
    func commit(_ text: String, at address: CellAddress, then advance: MoveDirection?) {
        let index = activeIndex
        let sheet = workbook.sheets[index]
        guard sheet.contains(address) else { return }
        let target = sheet.mergedRange(containing: address)?.normalized.start ?? address
        let entry = CellInputParser.cell(from: text, replacing: sheet[target])
        if !document.isPlainText, let rule = workbook.dataValidationFailure(entering: entry, at: target, sheetIndex: index) {
            let custom = rule.errorMessage ?? ""
            message = custom.isEmpty ? String(localized: "Web.Validation.DefaultMessage", bundle: nil) : custom
            // A stop turns the entry away; a warning or a note only says so.
            if rule.alertStyle == .stop {
                select(target)
                return
            }
        }
        change {
            workbook.sheets[index][target] = entry
            workbook.recalculate()
        }
        select(target)
        if let advance { move(advance) }
    }

    /// Ticks a checkbox, or clears it. A checkbox showing what a formula came to is the formula's to change.
    func toggleCheckbox(at address: CellAddress) {
        let index = activeIndex
        let cell = workbook.sheets[index][address]
        guard cell.style.showsCheckbox, cell.formula == nil, case .boolean(let isOn) = cell.value else { return }
        change {
            workbook.sheets[index][address].value = .boolean(!isOn)
            workbook.recalculate()
        }
    }

    func clearContents() {
        let index = activeIndex
        let targets = selectedStoredAddresses()
        guard !targets.isEmpty else { return }
        change {
            for address in targets {
                var cell = workbook.sheets[index][address]
                cell.value = .empty
                cell.formula = nil
                workbook.sheets[index][address] = cell
            }
            workbook.recalculate()
        }
    }

    func clearFormatting() {
        guard !formatting.isEmpty else { return }
        let index = activeIndex
        change {
            for address in selectedStoredAddresses() {
                var cell = workbook.sheets[index][address]
                cell.style = workbook.sheets[index].clearedStyle(at: address)
                workbook.sheets[index][address] = cell
            }
        }
    }

    // MARK: - Formatting

    var representativeStyle: CellStyle { activeSheet[selectedAddress].style }

    func applyStyle(_ transform: (inout CellStyle) -> Void) {
        guard !formatting.isEmpty else { return }
        let index = activeIndex
        change {
            // A change that leaves the default alone cannot show on a cell the
            // sheet never stored, so only stored cells are touched for it.
            var probe = CellStyle.default
            transform(&probe)
            guard !probe.isDefault else {
                for address in selectedStoredAddresses() {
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
    }

    // MARK: - Structure

    private var selectedRowRange: ClosedRange<Int> {
        let box = selection.normalized
        return box.start.row...min(box.end.row, max(0, activeSheet.rowCount - 1))
    }

    private var selectedColumnRange: ClosedRange<Int> {
        let box = selection.normalized
        return box.start.column...min(box.end.column, max(0, activeSheet.columnCount - 1))
    }

    private func allowsInsertingOrDeleting() -> Bool {
        guard allowsInsertingAndDeleting else {
            message = NumbersEditPolicy.Violation.movingCells.localizedDescription
            return false
        }
        return true
    }

    func addRows(_ count: Int = 1) {
        let index = activeIndex
        change(layout: true) { workbook.sheets[index].addRows(count) }
    }

    func addColumns(_ count: Int = 1) {
        let index = activeIndex
        change(layout: true) { workbook.sheets[index].addColumns(count) }
    }

    func insertRows(above: Bool) {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex
        let range = selectedRowRange
        let target = above ? range.lowerBound : range.upperBound + 1
        change(layout: true) {
            let snapshot = workbook
            workbook.sheets[index].insertRows(range.count, at: target)
            workbook.chartsFollow(.insert(index: target, count: range.count), axis: .row, on: workbook.sheets[index].id, before: snapshot)
            workbook.recalculate()
        }
        clampSelection()
    }

    func insertColumns(before: Bool) {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex
        let range = selectedColumnRange
        let target = before ? range.lowerBound : range.upperBound + 1
        change(layout: true) {
            let snapshot = workbook
            workbook.sheets[index].insertColumns(range.count, at: target)
            workbook.chartsFollow(.insert(index: target, count: range.count), axis: .column, on: workbook.sheets[index].id, before: snapshot)
            workbook.recalculate()
        }
        clampSelection()
    }

    func deleteSelectedRows() {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex
        let rows = selectedRowRange
        change(layout: true) {
            let snapshot = workbook
            workbook.sheets[index].removeRows(rows)
            workbook.chartsFollow(.remove(range: rows), axis: .row, on: workbook.sheets[index].id, before: snapshot)
            workbook.recalculate()
        }
        clampSelection()
    }

    func deleteSelectedColumns() {
        guard allowsInsertingOrDeleting() else { return }
        let index = activeIndex
        let columns = selectedColumnRange
        change(layout: true) {
            let snapshot = workbook
            workbook.sheets[index].removeColumns(columns)
            workbook.chartsFollow(.remove(range: columns), axis: .column, on: workbook.sheets[index].id, before: snapshot)
            workbook.recalculate()
        }
        clampSelection()
    }

    func setSelectedRows(hidden: Bool) {
        let index = activeIndex
        let rows = selectedRowRange
        change(layout: true) { workbook.sheets[index].setRows(rows, hidden: hidden) }
    }

    func setSelectedColumns(hidden: Bool) {
        let index = activeIndex
        let columns = selectedColumnRange
        change(layout: true) { workbook.sheets[index].setColumns(columns, hidden: hidden) }
    }

    /// Inserts blank cells at the selection, or deletes the selected cells,
    /// moving their neighbours along. Says why when something is in the way.
    func shiftCells(_ direction: CellShiftDirection, inserting: Bool) {
        guard allowsInsertingOrDeleting() else { return }
        guard additionalSelections.isEmpty else {
            message = String(localized: "CellMenu.ShiftFailed", bundle: nil)
            return
        }
        let id = workbook.sheets[activeIndex].id
        let range = selection.normalized
        change(layout: true) {
            let isDone = inserting ? workbook.insertCells(at: range, on: id, shifting: direction)
                : workbook.deleteCells(in: range, on: id, shifting: direction)
            if !isDone { message = String(localized: "CellMenu.ShiftFailed", bundle: nil) }
        }
    }

    func unhideEverything() {
        let index = activeIndex
        change(layout: true) { workbook.sheets[index].unhideAll() }
    }

    func resizeColumn(_ column: Int, to width: Double) {
        let index = activeIndex
        change(layout: true) { workbook.sheets[index].columnWidths[column] = max(Worksheet.minimumColumnWidth, width) }
    }

    func resizeRow(_ row: Int, to height: Double) {
        let index = activeIndex
        change(layout: true) {
            workbook.sheets[index].rowHeights[row] = max(Worksheet.minimumRowHeight, height)
            workbook.sheets[index].fittedRows.remove(row)
        }
    }

    func fitSelectedRows() {
        let index = activeIndex
        let rows = selection.normalized.rowRange
        change(layout: true) { workbook.sheets[index].fitRows(rows) }
    }

    /// Sizes a column to its widest visible entry, from measured widths the page supplies when it can.
    func fitColumn(_ column: Int, measuredWidth: Double?) {
        let index = activeIndex
        let sheet = workbook.sheets[index]
        var widest = Worksheet.minimumColumnWidth
        if let measuredWidth {
            widest = max(widest, measuredWidth + 14)
        } else {
            for (address, cell) in sheet.cells where address.column == column && !sheet.hiddenRows.contains(address.row) {
                let text = CellFormatter.displayText(for: cell)
                guard !text.isEmpty else { continue }
                widest = max(widest, Double(text.count) * cell.style.fontSize * 0.62 + 20)
            }
        }
        change(layout: true) { workbook.sheets[index].columnWidths[column] = min(420, widest) }
    }

    // MARK: - Merged cells

    var canMergeSelection: Bool {
        let sheet = activeSheet
        let box = sheet.expandedToMerges(selection)
        return formatting.contains(.merging) && !box.isSingleCell && !sheet.mergedRanges.contains(box)
    }

    var canUnmergeSelection: Bool {
        formatting.contains(.merging) && activeSheet.mergedRanges.contains { $0.intersects(selection.normalized) }
    }

    func mergeSelection() {
        let index = activeIndex
        let box = workbook.sheets[index].expandedToMerges(selection)
        guard !box.isSingleCell else { return }
        var merged = true
        change(layout: true) {
            guard workbook.sheets[index].mergeKeepingFirstCell(box) else {
                merged = false
                return
            }
            workbook.recalculate()
        }
        guard merged else {
            message = String(localized: "Error.Merge.CrossesExistingMerge", bundle: nil)
            return
        }
        anchor = box.start
        selection = box
        additionalSelections = []
    }

    func unmergeSelection() {
        let index = activeIndex
        let box = selection.normalized
        change(layout: true) { workbook.sheets[index].unmerge(box) }
    }

    // MARK: - Clipboard

    /// Copies the selection and returns it as tab-separated text for the system clipboard.
    func copySelection() -> String {
        let sheet = activeSheet
        let box = selection.normalized
        clipboard = box.rowRange.map { row in box.columnRange.map { sheet[CellAddress(row: row, column: $0)] } }
        clipboardComments = box.rowRange.map { row in box.columnRange.map { sheet.comments[CellAddress(row: row, column: $0)] } }
        clipboardOrigin = box.start
        let text = plainText(for: box, in: sheet)
        clipboardText = text
        return text
    }

    func cutSelection() -> String {
        let text = copySelection()
        let index = activeIndex
        let box = selection.normalized
        change {
            for address in workbook.sheets[index].storedAddresses(in: box) {
                var cell = workbook.sheets[index][address]
                cell.value = .empty
                cell.formula = nil
                workbook.sheets[index][address] = cell
            }
            workbook.sheets[index].comments = workbook.sheets[index].comments.filter { !box.contains($0.key) }
            workbook.recalculate()
        }
        return text
    }

    /// The copied cells as an HTML table, for apps that paste formatting.
    func clipboardHTML() -> String? {
        ClipboardHTML.html(for: selection.normalized, in: activeSheet)
    }

    /// Pastes the system clipboard's text. When it is what this window last
    /// copied, the cells themselves go in, formulas, formatting and comments included.
    func paste(text: String?, html: String? = nil, options: PasteOptions = PasteOptions()) {
        if let clipboard, !clipboard.isEmpty, text == nil || text == clipboardText {
            paste(cells: clipboard, comments: clipboardComments, from: clipboardOrigin, options: options)
            return
        }
        let sheet = workbook.sheets[activeIndex]
        let origin = selection.normalized.start
        let inherited: (Int, Int) -> CellStyle = { rowOffset, columnOffset in
            let (row, column) = options.transposes ? (columnOffset, rowOffset) : (rowOffset, columnOffset)
            return sheet[CellAddress(row: origin.row + row, column: origin.column + column)].styleWithoutRuns
        }
        if let html, let cells = ClipboardHTML.cells(from: html, inheriting: inherited) {
            paste(cells: cells, options: options)
            return
        }
        guard let text, !text.isEmpty else { return }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        let cells = lines.enumerated().map { rowOffset, line in
            line.split(separator: "\t", omittingEmptySubsequences: false).enumerated().map { columnOffset, field in
                CellInputParser.cell(from: String(field), inheriting: inherited(rowOffset, columnOffset))
            }
        }
        paste(cells: cells, options: options)
    }

    func paste(
        cells: [[Cell]], comments: [[CellComment?]] = [], from source: CellAddress? = nil,
        options: PasteOptions = PasteOptions()
    ) {
        let index = activeIndex
        let origin = selection.normalized.start
        var pasted = CellRange(origin)
        change {
            pasted = workbook.sheets[index].paste(cells, comments: comments, from: source, at: origin, options: options)
            workbook.recalculate()
        }
        anchor = origin
        selection = pasted
        additionalSelections = []
    }

    func copyFormatting() {
        let sheet = activeSheet
        let box = selection.normalized
        copiedFormats = box.rowRange.map { row in box.columnRange.map { sheet[CellAddress(row: row, column: $0)].styleWithoutRuns } }
    }

    func pasteFormatting() {
        guard let copiedFormats, !copiedFormats.isEmpty else { return }
        let index = activeIndex
        let box = selection.normalized
        change { workbook.sheets[index].paintFormats(copiedFormats, over: box) }
    }

    private func plainText(for range: CellRange, in sheet: Worksheet) -> String {
        range.rowRange.map { row in
            range.columnRange.map { CellFormatter.displayText(for: sheet[CellAddress(row: row, column: $0)]) }.joined(separator: "\t")
        }
        .joined(separator: "\n")
    }

    // MARK: - Frozen panes

    func freezePanes(rows: Int, columns: Int) {
        guard allowsFreezingPanes else { return }
        let index = activeIndex
        let sheet = workbook.sheets[index]
        change(layout: true) {
            workbook.sheets[index].frozenRows = min(max(0, rows), max(0, sheet.rowCount - 1))
            workbook.sheets[index].frozenColumns = min(max(0, columns), max(0, sheet.columnCount - 1))
        }
    }

    func freezePanesAtSelection() {
        let start = selection.normalized.start
        freezePanes(rows: start.row, columns: start.column)
    }

    // MARK: - Fill and move

    func fillSelection(to target: CellRange) {
        let index = activeIndex
        let source = selection.normalized
        guard !hasMultipleSelections else { return }
        var filled = false
        change {
            filled = workbook.sheets[index].autoFill(from: source, to: target)
            if filled { workbook.recalculate() }
        }
        guard filled else { return }
        anchor = target.normalized.start
        selection = target.normalized
    }

    func moveSelection(to destination: CellAddress, copying: Bool) {
        let index = activeIndex
        let source = selection.normalized
        guard !hasMultipleSelections else { return }
        var moved = false
        change {
            moved = workbook.moveCells(source, on: workbook.sheets[index].id, to: destination, copying: copying)
        }
        guard moved else { return }
        anchor = destination
        selection = CellRange(
            start: destination,
            end: CellAddress(row: destination.row + source.end.row - source.start.row,
                             column: destination.column + source.end.column - source.start.column))
    }

    // MARK: - Sheets

    func addSheet() {
        var id: Worksheet.ID?
        change(layout: true) { id = workbook.addSheet() }
        if let id { selectSheet(id) }
    }

    func duplicateActiveSheet() {
        let source = activeSheet.id
        var id: Worksheet.ID?
        change(layout: true) { id = workbook.duplicateSheet(source) }
        if let id { selectSheet(id) }
    }

    func deleteSheet(_ id: Worksheet.ID) {
        guard workbook.sheets.count > 1 else {
            message = String(localized: "Error.Workbook.NeedsOneSheet", bundle: nil)
            return
        }
        let wasActive = activeSheet.id == id
        change(layout: true) { _ = workbook.removeSheet(id) }
        if wasActive, workbook[id] == nil, let first = workbook.visibleSheets.first { selectSheet(first.id) }
    }

    func renameSheet(_ id: Worksheet.ID, to name: String) {
        change { workbook.renameSheet(id, to: name) }
    }

    func setSheet(_ id: Worksheet.ID, hidden: Bool) {
        var allowed = true
        change(layout: true) { allowed = workbook.setSheet(id, hidden: hidden) }
        guard allowed else {
            message = String(localized: "Error.Workbook.NeedsOneVisibleSheet", bundle: nil)
            return
        }
        if hidden {
            guard activeSheet.id == id, let replacement = workbook.visibleSheets.first else { return }
            selectSheet(replacement.id)
        } else {
            selectSheet(id)
        }
    }

    func setSheetColor(_ id: Worksheet.ID, hex: String?) {
        guard let index = workbook.index(of: id) else { return }
        change { workbook.sheets[index].tabColorHex = hex }
    }

    func moveSheet(_ id: Worksheet.ID, to position: Int) {
        guard workbook.index(of: id) != nil else { return }
        // The workbook keeps a canvas's sheets together as they move.
        change { workbook.moveSheet(id, to: position) }
    }

    // MARK: - Canvases

    /// Sheets laid out together on one page, as a Numbers sheet holds its
    /// tables: the same actions as the Apple apps' `CanvasActions`.

    /// Adds a new table below the active sheet, on the canvas it is on or a
    /// new one with it, and goes to it.
    func addTable() {
        guard allowsArrangingCanvases else { return }
        let anchor = activeSheet.id
        let index = (workbook.index(of: anchor) ?? workbook.sheets.count - 1) + 1
        var id: Worksheet.ID?
        change(layout: true) {
            id = workbook.addSheet(at: index)
            if let id { workbook.placeSheet(id, onCanvasWith: anchor) }
        }
        if let id { selectSheet(id) }
    }

    /// Lays a sheet out on the canvas another is on, starting one when that
    /// sheet has the page to itself.
    func placeSheet(_ id: Worksheet.ID, onCanvasWith target: Worksheet.ID) {
        guard allowsArrangingCanvases else { return }
        change(layout: true) { workbook.placeSheet(id, onCanvasWith: target) }
        selectSheet(id)
    }

    /// Takes a sheet off its canvas, back to a sheet of its own.
    func removeFromCanvas(_ id: Worksheet.ID) {
        guard allowsArrangingCanvases else { return }
        change(layout: true) { workbook.removeFromCanvas(id) }
        selectSheet(id)
    }

    /// Moves a table on its canvas, to a place in points at 100%.
    func moveTable(_ id: Worksheet.ID, toX x: Double, y: Double) {
        guard allowsLayingOutTables else { return }
        change { workbook.moveTable(id, toX: x, y: y) }
    }

    func setTableNameShown(_ shown: Bool, for id: Worksheet.ID) {
        guard allowsLayingOutTables,
              let canvas = workbook.canvases.firstIndex(where: { $0.contains(id) }),
              let table = workbook.canvases[canvas].tables.firstIndex(where: { $0.sheetID == id }) else { return }
        change { workbook.canvases[canvas].tables[table].showsName = shown }
    }

    /// Renames a table: its own name where it has one, as a Numbers table
    /// does, and otherwise its sheet, as Excel knows it.
    func renameTable(_ id: Worksheet.ID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowsLayingOutTables, !trimmed.isEmpty else { return }
        if let canvas = workbook.canvases.firstIndex(where: { $0.contains(id) }),
           let table = workbook.canvases[canvas].tables.firstIndex(where: { $0.sheetID == id }),
           workbook.canvases[canvas].tables[table].name != nil {
            change { workbook.canvases[canvas].tables[table].name = trimmed }
        } else {
            let sanitized = Worksheet.sanitizedName(trimmed)
            guard !sanitized.isEmpty else { return }
            change { workbook.renameSheet(id, to: sanitized) }
        }
    }

    /// Renames the canvas a sheet is on: its tab.
    func renameCanvas(containing id: Worksheet.ID, to name: String) {
        guard allowsLayingOutTables, let canvas = workbook.canvas(containing: id) else { return }
        change { workbook.renameCanvas(canvas.id, to: name) }
    }

    // MARK: - Quick insert

    /// Wraps the selected range in a function and writes it just past the
    /// range. Returns the text to start editing with when there is no range to wrap.
    func insertAggregate(_ function: String) -> String? {
        let index = activeIndex
        let sheet = workbook.sheets[index]
        let box = selection.normalized
        let target: CellAddress
        let reference: String
        if box.isSingleCell {
            return "=\(function)("
        } else if box.end.row + 1 < sheet.rowCount {
            target = CellAddress(row: box.end.row + 1, column: box.start.column)
            reference = CellRange(start: box.start, end: CellAddress(row: box.end.row, column: box.start.column)).a1
        } else {
            target = CellAddress(row: box.start.row, column: min(box.end.column + 1, sheet.columnCount - 1))
            reference = CellRange(start: box.start, end: CellAddress(row: box.start.row, column: box.end.column)).a1
        }
        change {
            var cell = workbook.sheets[index][target]
            cell.formula = "\(function)(\(reference))"
            cell.value = .empty
            workbook.sheets[index][target] = cell
            workbook.recalculate()
        }
        select(target)
        return nil
    }
}

/// A sheet's geometry, kept while its rows and columns stay the size they were:
/// working it out walks every row, which a tall sheet can't afford for each tile.
struct MetricsCache {
    private struct Key: Equatable {
        var rowCount: Int
        var columnCount: Int
        var rowHeights: [Int: Double]
        var hiddenRows: Set<Int>
        var columnWidths: [Int: Double]
        var hiddenColumns: Set<Int>
        var standardRowHeight: Double
        var showsGridLines: Bool
        var pixelScale: Double?
    }

    private var entries: [(key: Key, metrics: SheetMetrics)] = []

    mutating func metrics(of sheet: Worksheet, pixelScale: Double?) -> SheetMetrics {
        guard !sheet.hasUniformRowHeights || !sheet.hasUniformColumnWidths else {
            return SheetMetrics(sheet: sheet, pixelScale: pixelScale)
        }
        let key = Key(
            rowCount: sheet.rowCount, columnCount: sheet.columnCount, rowHeights: sheet.rowHeights,
            hiddenRows: sheet.hiddenRows, columnWidths: sheet.columnWidths, hiddenColumns: sheet.hiddenColumns,
            standardRowHeight: sheet.standardRowHeight, showsGridLines: sheet.showsGridLines, pixelScale: pixelScale)
        if let found = entries.first(where: { $0.key == key }) { return found.metrics }
        let made = SheetMetrics(sheet: sheet, pixelScale: pixelScale)
        entries.append((key, made))
        if entries.count > 4 { entries.removeFirst() }
        return made
    }
}

extension WebSession {
    func metrics(of sheet: Worksheet, pixelScale: Double? = nil) -> SheetMetrics {
        metricsCache.metrics(of: sheet, pixelScale: pixelScale)
    }
}
