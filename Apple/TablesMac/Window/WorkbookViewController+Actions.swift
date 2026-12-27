import AppKit
import SwiftUI
import TablesEngine

/// The ready-made borders the Format menu and the toolbar offer.
enum BorderPreset: Int, CaseIterable {
    case all, outline, top, bottom, left, right, none

    var title: String {
        switch self {
        case .all: return String(localized: "Mac.Border.All")
        case .outline: return String(localized: "Mac.Border.Outline")
        case .top: return String(localized: "Mac.Border.Top")
        case .bottom: return String(localized: "Mac.Border.Bottom")
        case .left: return String(localized: "Mac.Border.Left")
        case .right: return String(localized: "Mac.Border.Right")
        case .none: return String(localized: "Mac.Border.None")
        }
    }

    var symbolName: String {
        switch self {
        case .all: return "square.grid.3x3"
        case .outline: return "square"
        case .top: return "square.topthird.inset.filled"
        case .bottom: return "square.bottomthird.inset.filled"
        case .left: return "square.leadingthird.inset.filled"
        case .right: return "square.trailingthird.inset.filled"
        case .none: return "square.dashed"
        }
    }

    /// The edges a cell at `address` gets in a selection boxed by `box`.
    func edges(at address: CellAddress, in box: CellRange) -> BorderEdges {
        var edges = BorderEdges()
        let top = address.row == box.start.row, bottom = address.row == box.end.row
        let left = address.column == box.start.column, right = address.column == box.end.column
        switch self {
        case .all: edges = .all
        case .outline:
            if top { edges.insert(.top) }
            if bottom { edges.insert(.bottom) }
            if left { edges.insert(.leading) }
            if right { edges.insert(.trailing) }
        case .top: if top { edges.insert(.top) }
        case .bottom: if bottom { edges.insert(.bottom) }
        case .left: if left { edges.insert(.leading) }
        case .right: if right { edges.insert(.trailing) }
        case .none: break
        }
        return edges
    }
}

/// What the colour panel is choosing a colour for.
enum ColorTarget {
    case fill, text
}

extension WorkbookViewController: NSMenuItemValidation, NSToolbarItemValidation {
    private var state: EditorState? { document?.state }

    /// Makes a change to the workbook, as one undo step.
    private func edit(_ change: (EditorState, inout Workbook) -> Void) {
        guard let document, !document.macroRunner.isRunning else { return }
        let state = document.state
        if state.editingAddress != nil { grid.commitEditing(then: nil) }
        document.edit { change(state, &$0) }
        document.refreshCapabilities()
        document.notify()
        // Some edits start typing, as a function inserted into a single cell.
        if state.editingAddress != nil { grid.beginEditing(at: state.editingAddress!, seed: state.editingText) }
    }

    // MARK: - Clipboard

    @objc func copy(_ sender: Any?) {
        guard let document else { return }
        document.state.copySelection(in: document.workbook)
    }

    @objc func cut(_ sender: Any?) { edit { $0.cutSelection(in: &$1) } }
    @objc func paste(_ sender: Any?) { edit { $0.paste(in: &$1) } }

    @objc func pasteSpecial(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String,
              let kind = PasteSpecialKind(rawValue: raw) else { return }
        edit { $0.paste(kind.options, in: &$1) }
    }

    @objc func copyFormatting(_ sender: Any?) {
        guard let document else { return }
        document.state.copyFormatting(in: document.workbook)
    }

    @objc func pasteFormatting(_ sender: Any?) { edit { $0.pasteFormatting(in: &$1) } }

    @objc func delete(_ sender: Any?) {
        edit { state, workbook in
            if state.selectedChartID != nil {
                state.deleteSelectedChart(in: &workbook)
            } else if state.selectedDrawingID != nil {
                state.deleteSelectedDrawing(in: &workbook)
            } else {
                state.clearContents(in: &workbook)
            }
        }
    }

    @objc override func selectAll(_ sender: Any?) {
        guard let document else { return }
        document.state.selectAll(in: document.activeSheet)
        document.notify()
    }

    @objc func clearContents(_ sender: Any?) { edit { $0.clearContents(in: &$1) } }

    // MARK: - Formatting

    @objc func toggleBold(_ sender: Any?) { edit { $0.toggleBold(in: &$1) } }
    @objc func toggleItalic(_ sender: Any?) { edit { $0.toggleItalic(in: &$1) } }
    @objc func toggleUnderline(_ sender: Any?) { edit { $0.toggleUnderline(in: &$1) } }
    @objc func toggleStrikethrough(_ sender: Any?) { edit { $0.toggleStrikethrough(in: &$1) } }

    @objc func increaseFontSize(_ sender: Any?) { changeFontSize(by: 1) }
    @objc func decreaseFontSize(_ sender: Any?) { changeFontSize(by: -1) }

    private func changeFontSize(by step: Double) {
        edit { state, workbook in
            state.applyStyle(in: &workbook) { $0.fontSize = min(409, max(1, $0.fontSize + step)) }
        }
    }

    @objc func alignHorizontally(_ sender: Any?) {
        guard let raw = representedString(sender), let alignment = HorizontalTextAlignment(rawValue: raw) else { return }
        edit { state, workbook in state.applyStyle(in: &workbook) { $0.horizontalAlignment = alignment } }
    }

    @objc func alignVertically(_ sender: Any?) {
        guard let raw = representedString(sender), let alignment = VerticalTextAlignment(rawValue: raw) else { return }
        edit { state, workbook in state.applyStyle(in: &workbook) { $0.verticalAlignment = alignment } }
    }

    @objc func toggleWrapText(_ sender: Any?) {
        edit { state, workbook in
            let wraps = !state.representativeStyle(in: workbook).wrapsText
            state.applyStyle(in: &workbook) { $0.wrapsText = wraps }
        }
    }

    @objc func increaseIndent(_ sender: Any?) { changeIndent(by: 1) }
    @objc func decreaseIndent(_ sender: Any?) { changeIndent(by: -1) }

    private func changeIndent(by step: Int) {
        edit { state, workbook in
            state.applyStyle(in: &workbook) { $0.indent = min(250, max(0, $0.indent + step)) }
        }
    }

    @objc func setNumberFormat(_ sender: Any?) {
        guard let raw = representedString(sender), let preset = NumberFormatPreset(rawValue: raw) else { return }
        edit { state, workbook in state.applyStyle(in: &workbook) { $0.numberFormat = preset.code } }
    }

    @objc func applyBorders(_ sender: Any?) {
        guard let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag,
              let preset = BorderPreset(rawValue: tag) else { return }
        edit { state, workbook in
            let index = state.activeIndex(in: workbook)
            for range in state.selectedRanges {
                let box = workbook.sheets[index].expandedToMerges(range).normalized
                box.forEachAddress { address in
                    guard workbook.sheets[index].contains(address) else { return }
                    let edges = preset.edges(at: address, in: box)
                    guard preset == .none || !edges.isEmpty else { return }
                    var cell = workbook.sheets[index][address]
                    if preset == .none {
                        cell.style.borderSides = [:]
                        cell.style.diagonalBorder = nil
                    } else {
                        for edge in BorderEdge.allCases where edges.contains(edge.edges) {
                            cell.style.borderSides[edge] = cell.style.borderSides[edge] ?? BorderSide()
                        }
                    }
                    workbook.sheets[index][address] = cell
                }
            }
        }
    }

    @objc func orderFrontFillColorPanel(_ sender: Any?) { showColorPanel(for: .fill) }
    @objc func orderFrontTextColorPanel(_ sender: Any?) { showColorPanel(for: .text) }

    // MARK: - Fonts panel

    /// Opens the system Fonts panel on the selected cells' font. What is picked
    /// there comes back through `changeFont(_:)`.
    @objc func showFonts(_ sender: Any?) {
        guard let document else { return }
        let style = document.state.representativeStyle(in: document.workbook)
        let manager = NSFontManager.shared
        manager.target = self
        manager.setSelectedFont(CellRenderer.font(for: style, zoom: 1), isMultiple: false)
        manager.orderFrontFontPanel(self)
    }

    private func showColorPanel(for target: ColorTarget) {
        guard let document else { return }
        colorTarget = target
        let style = document.state.representativeStyle(in: document.workbook)
        let panel = NSColorPanel.shared
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelDidChange(_:)))
        panel.isContinuous = true
        let hex = target == .fill ? style.fillColorHex : style.textColorHex
        if let color = Color(argbHex: hex) { panel.color = NSColor(color) }
        panel.orderFront(nil)
    }

    @objc private func colorPanelDidChange(_ sender: NSColorPanel) {
        applyColor(sender.color, to: colorTarget)
    }

    func applyColor(_ color: NSColor?, to target: ColorTarget) {
        let hex = color.flatMap { Color(nsColor: $0).argbHex }
        edit { state, workbook in
            state.applyStyle(in: &workbook) { style in
                switch target {
                case .fill: style.setSolidFill(hex)
                case .text: style.textColorHex = hex
                }
            }
        }
    }

    @objc func removeFill(_ sender: Any?) { applyColor(nil, to: .fill) }

    @objc func mergeCells(_ sender: Any?) { edit { $0.mergeSelection(in: &$1) } }
    @objc func unmergeCells(_ sender: Any?) { edit { $0.unmergeSelection(in: &$1) } }
    @objc func clearFormatting(_ sender: Any?) { edit { $0.clearFormatting(in: &$1) } }

    // MARK: - Rows and columns

    @objc func insertRowsAbove(_ sender: Any?) { edit { $0.insertRows(above: true, in: &$1) } }
    @objc func insertRowsBelow(_ sender: Any?) { edit { $0.insertRows(above: false, in: &$1) } }
    @objc func insertColumnsBefore(_ sender: Any?) { edit { $0.insertColumns(before: true, in: &$1) } }
    @objc func insertColumnsAfter(_ sender: Any?) { edit { $0.insertColumns(before: false, in: &$1) } }
    @objc func addRowAtEnd(_ sender: Any?) { edit { $0.addRows(1, in: &$1) } }
    @objc func addColumnAtEnd(_ sender: Any?) { edit { $0.addColumns(1, in: &$1) } }
    @objc func deleteRows(_ sender: Any?) { edit { $0.deleteSelectedRows(in: &$1) } }
    @objc func deleteColumns(_ sender: Any?) { edit { $0.deleteSelectedColumns(in: &$1) } }
    @objc func hideRows(_ sender: Any?) { edit { $0.setSelectedRows(hidden: true, in: &$1) } }
    @objc func hideColumns(_ sender: Any?) { edit { $0.setSelectedColumns(hidden: true, in: &$1) } }
    @objc func insertCellsShiftingRight(_ sender: Any?) { edit { $0.shiftCells(.horizontal, inserting: true, in: &$1) } }
    @objc func insertCellsShiftingDown(_ sender: Any?) { edit { $0.shiftCells(.vertical, inserting: true, in: &$1) } }
    @objc func deleteCellsShiftingLeft(_ sender: Any?) { edit { $0.shiftCells(.horizontal, inserting: false, in: &$1) } }
    @objc func deleteCellsShiftingUp(_ sender: Any?) { edit { $0.shiftCells(.vertical, inserting: false, in: &$1) } }

    /// The Insert Cells and Delete Cells submenus.
    static func shiftCellsItems() -> [NSMenuItem] {
        let insert = NSMenu(title: String(localized: "CellMenu.InsertCells"))
        insert.addItem(MainMenu.item(String(localized: "CellMenu.ShiftRight"), #selector(insertCellsShiftingRight(_:))))
        insert.addItem(MainMenu.item(String(localized: "CellMenu.ShiftDown"), #selector(insertCellsShiftingDown(_:))))
        let delete = NSMenu(title: String(localized: "CellMenu.DeleteCells"))
        delete.addItem(MainMenu.item(String(localized: "CellMenu.ShiftLeft"), #selector(deleteCellsShiftingLeft(_:))))
        delete.addItem(MainMenu.item(String(localized: "CellMenu.ShiftUp"), #selector(deleteCellsShiftingUp(_:))))
        return [MainMenu.submenu(insert), MainMenu.submenu(delete)]
    }

    @objc func unhideRows(_ sender: Any?) { edit { $0.setSelectedRows(hidden: false, in: &$1) } }
    @objc func unhideColumns(_ sender: Any?) { edit { $0.setSelectedColumns(hidden: false, in: &$1) } }
    @objc func unhideAll(_ sender: Any?) { edit { $0.unhideEverything(in: &$1) } }
    @objc func groupRows(_ sender: Any?) { edit { $0.groupSelection(.row, in: &$1) } }
    @objc func ungroupRows(_ sender: Any?) { edit { $0.ungroupSelection(.row, in: &$1) } }
    @objc func groupColumns(_ sender: Any?) { edit { $0.groupSelection(.column, in: &$1) } }
    @objc func ungroupColumns(_ sender: Any?) { edit { $0.ungroupSelection(.column, in: &$1) } }

    // MARK: - Sorting and filtering

    @objc func sortAscending(_ sender: Any?) { edit { $0.sortSelection(ascending: true, in: &$1) } }
    @objc func sortDescending(_ sender: Any?) { edit { $0.sortSelection(ascending: false, in: &$1) } }
    @objc func toggleFilter(_ sender: Any?) { edit { $0.toggleAutoFilter(in: &$1) } }
    @objc func clearFilters(_ sender: Any?) { edit { $0.clearFilters(in: &$1) } }

    @objc func showSortPanel(_ sender: Any?) {
        guard let document else { return }
        if document.state.editingAddress != nil { grid.commitEditing(then: nil) }
        document.state.presentedPanel = .sort
        document.notify()
    }

    @objc func showGoalSeekPanel(_ sender: Any?) {
        guard let document else { return }
        if document.state.editingAddress != nil { grid.commitEditing(then: nil) }
        document.state.presentedPanel = .goalSeek
        document.notify()
    }

    /// Shows the panel a menu item names in its represented object.
    @objc func showDataPanel(_ sender: Any?) {
        guard let document, let panel = representedString(sender).flatMap(EditorPanel.init(rawValue:)) else { return }
        if document.state.editingAddress != nil { grid.commitEditing(then: nil) }
        document.state.presentedPanel = panel
        document.notify()
    }

    @objc func flashFill(_ sender: Any?) {
        guard let document else { return }
        if document.state.editingAddress != nil { grid.commitEditing(then: nil) }
        edit { $0.flashFill(in: &$1) }
    }

    @objc func toggleAutoComplete(_ sender: Any?) {
        EditorState.isAutoCompleteEnabled.toggle()
    }

    @objc func tracePrecedents(_ sender: Any?) {
        guard let document else { return }
        document.state.tracePrecedents(in: document.workbook)
        document.notify()
    }

    @objc func traceDependents(_ sender: Any?) {
        guard let document else { return }
        document.state.traceDependents(in: document.workbook)
        document.notify()
    }

    @objc func removeTraceArrows(_ sender: Any?) {
        guard let document else { return }
        document.state.clearTraceArrows()
        document.notify()
    }

    @objc func showRemoveDuplicatesPanel(_ sender: Any?) {
        guard let document else { return }
        if document.state.editingAddress != nil { grid.commitEditing(then: nil) }
        document.state.presentedPanel = .removeDuplicates
        document.notify()
    }

    @objc func showFilterPanel(_ sender: Any?) {
        guard let document else { return }
        if document.state.editingAddress != nil { grid.commitEditing(then: nil) }
        document.state.showFilter(in: document.workbook)
        document.notify()
    }

    @objc func fitColumnWidth(_ sender: Any?) {
        edit { state, workbook in
            for column in state.selection.normalized.columnRange { state.fitColumn(column, in: &workbook) }
        }
    }

    @objc func fitRowHeight(_ sender: Any?) {
        edit { $0.fitSelectedRows(in: &$1) }
    }

    // MARK: - Sheets

    @objc func newSheet(_ sender: Any?) { edit { $0.addSheet(in: &$1) } }
    @objc func duplicateSheet(_ sender: Any?) { edit { $0.duplicateActiveSheet(in: &$1) } }

    @objc func renameSheet(_ sender: Any?) {
        guard let document else { return }
        // A table on a canvas has no tab of its own to type in.
        if state?.activeCanvas(in: document.workbook) != nil { return renameTable(sender) }
        tabBar.beginRenaming(document.activeSheet.id)
    }

    @objc func hideSheet(_ sender: Any?) {
        guard let id = document?.activeSheet.id else { return }
        edit { $0.setSheet(id, hidden: true, in: &$1) }
    }

    @objc func deleteSheet(_ sender: Any?) {
        guard let id = document?.activeSheet.id else { return }
        edit { $0.deleteSheet(id, in: &$1) }
    }

    // MARK: - Canvases

    @objc func newTable(_ sender: Any?) { edit { $0.addTable(in: &$1) } }

    /// Puts the active sheet on the canvas of the sheet the item names.
    @objc func moveTableToSheet(_ sender: NSMenuItem) {
        guard let id = document?.activeSheet.id, let target = sender.representedObject as? Worksheet.ID else { return }
        edit { $0.placeSheet(id, onCanvasWith: target, in: &$1) }
    }

    @objc func moveTableToOwnSheet(_ sender: Any?) {
        guard let id = document?.activeSheet.id else { return }
        edit { $0.removeFromCanvas(id, in: &$1) }
    }

    @objc func toggleTableName(_ sender: Any?) {
        guard let document, let table = document.workbook.canvas(containing: document.activeSheet.id)?
            .table(for: document.activeSheet.id) else { return }
        edit { $0.setTableNameShown(!table.showsName, for: table.sheetID, in: &$1) }
    }

    /// Edits a table's name where it shows on the canvas, or asks for one
    /// when it is hidden.
    @objc func renameTable(_ sender: Any?) {
        guard let document, let window = view.window else { return }
        let id = document.activeSheet.id
        if document.workbook.canvas(containing: id)?.table(for: id)?.showsName == true {
            return canvasView.beginEditingName(of: id)
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Canvas.RenameTable.Title")
        let field = NSTextField(string: document.workbook.tableName(of: id))
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Canvas.RenameTable.Confirm"))
        alert.addButton(withTitle: String(localized: "Common.Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.edit { $0.renameTable(id, to: field.stringValue, in: &$1) }
        }
    }

    /// The sheets the active one can be moved onto, as a menu.
    func moveToSheetMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Canvas.MoveToSheet"))
        guard let document else { return menu }
        for sheet in document.state.canvasTargets(in: document.workbook) {
            let title = document.workbook.canvas(containing: sheet.id)?.name ?? sheet.name
            let entry = MainMenu.item(title, #selector(moveTableToSheet(_:)))
            entry.representedObject = sheet.id
            menu.addItem(entry)
        }
        return menu
    }

    /// The menu for a right-click on a table on a canvas.
    func canvasTableMenu() -> NSMenu {
        let menu = NSMenu()
        let showsName = document.flatMap { $0.workbook.canvas(containing: $0.activeSheet.id)?.table(for: $0.activeSheet.id) }?
            .showsName ?? false
        let name = MainMenu.item(String(localized: "Canvas.ShowTableName"), #selector(toggleTableName(_:)))
        name.state = showsName ? .on : .off
        menu.addItem(name)
        menu.addItem(MainMenu.item(String(localized: "Canvas.RenameTable"), #selector(renameTable(_:))))
        menu.addItem(.separator())
        menu.addItem(MainMenu.submenu(moveToSheetMenu()))
        menu.addItem(MainMenu.item(String(localized: "Canvas.MoveToOwnSheet"), #selector(moveTableToOwnSheet(_:))))
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(String(localized: "SheetTabBar.Menu.Delete"), #selector(deleteSheet(_:))))
        return menu
    }

    @objc func selectPreviousSheet(_ sender: Any?) { stepSheet(by: -1) }
    @objc func selectNextSheet(_ sender: Any?) { stepSheet(by: 1) }

    private func stepSheet(by step: Int) {
        guard let document else { return }
        let sheets = document.workbook.visibleSheets
        guard let index = sheets.firstIndex(where: { $0.id == document.activeSheet.id }) else { return }
        let next = index + step
        guard sheets.indices.contains(next) else { return NSSound.beep() }
        document.selectSheet(sheets[next].id)
    }

    // MARK: - Insert

    /// Tells the shared session what is on screen, so new objects land there.
    private func noteVisibleArea() {
        guard let state = document?.state else { return }
        let visible = grid.visibleRect
        state.scrollOffset = visible.origin
        state.viewportSize = CGSize(width: visible.width + 60, height: visible.height + 40)
    }

    @objc func insertChart(_ sender: Any?) {
        guard let raw = representedString(sender), let kind = ChartKind(rawValue: raw) else { return }
        noteVisibleArea()
        edit { $0.insertChart(kind, in: &$1) }
    }

    @objc func insertShape(_ sender: Any?) {
        guard let raw = representedString(sender), let kind = DrawingShape.Kind(rawValue: raw) else { return }
        noteVisibleArea()
        edit { $0.insertShape(kind, in: &$1) }
    }

    @objc func insertPicture(_ sender: Any?) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let data = (try? Data(contentsOf: url)) ?? Data()
            self?.noteVisibleArea()
            self?.edit { $0.insertPicture(data, in: &$1) }
        }
    }

    @objc func formatObject(_ sender: Any?) {
        guard let document else { return }
        let state = document.state
        state.beginEditingDrawing(in: document.workbook)
        guard let id = state.editingDrawing,
              let anchor = document.activeSheet.preservedDrawingAnchors.first(where: { $0.id == id }) else { return }
        weak var sheet: NSViewController?
        let host = NSHostingController(rootView: DrawingPanel(anchor: anchor) { [weak self, weak document] edit in
            document?.edit { state.finishEditingDrawing(edit, in: &$0) }
            document?.notify()
            if let sheet { self?.dismiss(sheet) }
        })
        host.sizingOptions = .preferredContentSize
        sheet = host
        presentAsSheet(host)
    }

    @objc func editChart(_ sender: Any?) {
        guard let document else { return }
        let state = document.state
        if document.isNumbers {
            if state.editingAddress != nil { grid.commitEditing(then: nil) }
            let workbook = document.workbook
            let index = state.activeIndex(in: workbook)
            weak var sheet: NSViewController?
            let panel = NumbersChartSheet(workbook: workbook, charts: workbook.sheets[index].numbersCharts) { [weak self, weak document] charts in
                if let charts { document?.edit { $0.sheets[index].numbersCharts = charts } }
                if let sheet { self?.dismiss(sheet) }
            }
            let host = NSHostingController(rootView: panel)
            host.sizingOptions = .preferredContentSize
            sheet = host
            presentAsSheet(host)
            return
        }
        if state.selectedChartID == nil, document.activeSheet.isChartSheet {
            state.selectChart(document.activeSheet.charts.first?.id)
        }
        state.presentedPanel = .chart
        document.notify()
    }

    @objc func moveChartToNewSheet(_ sender: Any?) { edit { $0.moveSelectedChartToNewSheet(in: &$1) } }

    @objc func insertFunction(_ sender: Any?) {
        guard let name = representedString(sender) else { return }
        edit { $0.insertAggregate(name, in: &$1) }
    }

    @objc func toggleAbsoluteReference(_ sender: Any?) {
        guard let textView = formulaEditor else { return }
        let text = textView.string
        let caret = (text as NSString).substring(to: textView.selectedRange().upperBound).count
        guard let cycled = FormulaReferenceCycler.cycled(text, caret: caret) else { return NSSound.beep() }
        let whole = NSRange(location: 0, length: (text as NSString).length)
        guard textView.shouldChangeText(in: whole, replacementString: cycled.text) else { return }
        textView.replaceCharacters(in: whole, with: cycled.text)
        textView.didChangeText()
        let end = (String(cycled.text.prefix(cycled.caret)) as NSString).length
        textView.setSelectedRange(NSRange(location: end, length: 0))
    }

    /// The field editor a formula is being typed in, in the cell or the formula bar.
    var formulaEditor: NSTextView? {
        guard document?.state.editingAddress != nil, let textView = view.window?.firstResponder as? NSTextView,
              textView.isFieldEditor, textView.string.hasPrefix("=") else { return nil }
        return textView
    }

    /// Starts a function from the function reference: in the formula being
    /// typed, where the caret is, or else as a new formula in the selected cell.
    @objc func startFunction(_ sender: Any?) {
        guard let name = representedString(sender) else { return }
        view.window?.makeKeyAndOrderFront(nil)
        grid.startFunction(name)
    }

    // MARK: - Find

    /// The Edit ▸ Find items: show the bar, step through matches, or look
    /// for what the selected cell holds.
    @objc func performFindPanelAction(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? Int(NSFindPanelAction.showFindPanel.rawValue)
        switch NSFindPanelAction(rawValue: UInt(tag)) {
        case .next?:
            if findBar.isHidden { setFindBarShown(true) }
            findBar.findNext()
        case .previous?:
            if findBar.isHidden { setFindBarShown(true) }
            findBar.findPrevious()
        case .setFindString?:
            guard let document else { return }
            findBar.query = CellFormatter.displayText(for: document.activeSheet[document.state.selectedAddress])
            setFindBarShown(true)
        default:
            setFindBarShown(true)
        }
    }

    // MARK: - Comments

    @objc func newComment(_ sender: Any?) { showComment(kind: .thread) }
    @objc func newNote(_ sender: Any?) { showComment(kind: .note) }
    @objc func showCommentPanel(_ sender: Any?) { showComment(kind: .thread) }

    private func showComment(kind: CellComment.Kind) {
        guard let document else { return }
        let state = document.state
        if state.editingAddress != nil { grid.commitEditing(then: nil) }
        state.showComment(at: state.selectedAddress, kind: kind, in: document.workbook)
        document.notify()
    }

    @objc func deleteComment(_ sender: Any?) {
        edit { state, workbook in state.deleteComments(in: &workbook) }
    }

    // MARK: - View

    @objc func freezeTopRow(_ sender: Any?) { edit { $0.freezePanes(rows: 1, columns: 0, in: &$1) } }
    @objc func freezeFirstColumn(_ sender: Any?) { edit { $0.freezePanes(rows: 0, columns: 1, in: &$1) } }
    @objc func freezePanesAtSelection(_ sender: Any?) { edit { $0.freezePanesAtSelection(in: &$1) } }
    @objc func unfreezePanes(_ sender: Any?) { edit { $0.freezePanes(rows: 0, columns: 0, in: &$1) } }

    @objc func toggleGridLines(_ sender: Any?) { toggleViewOption(\.showsGridLines) }
    @objc func toggleHeadings(_ sender: Any?) { toggleViewOption(\.showsHeadings) }
    @objc func toggleZeros(_ sender: Any?) { toggleViewOption(\.showsZeros) }
    @objc func toggleFormulas(_ sender: Any?) { toggleViewOption(\.showsFormulas) }

    private func toggleViewOption(_ option: WritableKeyPath<Worksheet, Bool>) {
        guard let document else { return }
        let isOn = !document.activeSheet[keyPath: option]
        edit { $0.setViewOption(option, to: isOn, in: &$1) }
    }

    @objc func zoomIn(_ sender: Any?) { setZoom((state?.zoom ?? 1) * 1.25) }
    @objc func zoomOut(_ sender: Any?) { setZoom((state?.zoom ?? 1) / 1.25) }
    @objc func actualSize(_ sender: Any?) { setZoom(1) }

    // MARK: - Tools

    @objc func showUnsupportedFeatures(_ sender: Any?) {
        guard let document, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Notice.UnsupportedFeatures.Title")
        alert.informativeText = document.unsupportedFeatures.noticeMessage
        alert.addButton(withTitle: String(localized: "Common.OK"))
        alert.beginSheetModal(for: window)
    }

    // MARK: - PivotTables

    /// Works every PivotTable out again from its source, as one undo step,
    /// or says why it can't and changes nothing.
    @objc func refreshPivotTables(_ sender: Any?) {
        guard let document, let window = view.window else { return }
        if document.state.editingAddress != nil { grid.commitEditing(then: nil) }
        var refreshed = document.workbook
        do {
            try refreshed.refreshAllPivotTables()
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Pivot.RefreshFailed")
            alert.informativeText = (error as? PivotRefreshError)?.message ?? error.localizedDescription
            alert.addButton(withTitle: String(localized: "Common.OK"))
            alert.beginSheetModal(for: window)
            return
        }
        edit { _, workbook in workbook = refreshed }
    }

    /// Shows the fields of the PivotTable the selection is in, making one
    /// of the cells around it first when it is in none.
    @objc func editPivotTable(_ sender: Any?) {
        guard let document else { return }
        let state = document.state
        if state.editingAddress != nil { grid.commitEditing(then: nil) }
        document.edit { state.beginEditingPivotTable(in: &$0) }
        document.refreshCapabilities()
        document.notify()
        guard let pivot = state.editingPivotTable.flatMap(document.workbook.pivotTable) else { return }
        weak var sheet: NSViewController?
        let host = NSHostingController(rootView: PivotTablePanel(
            workbook: document.workbook, pivot: pivot
        ) { [weak self, weak document] outcome in
            document?.edit { state.finishEditingPivotTable(outcome, in: &$0) }
            if let sheet { self?.dismiss(sheet) }
        })
        host.sizingOptions = .preferredContentSize
        sheet = host
        presentAsSheet(host)
    }

    // MARK: - Context menus

    /// The menu for a right-click on a cell.
    func cellMenu(for address: CellAddress) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(MainMenu.item(String(localized: "CellMenu.Cut"), #selector(cut(_:))))
        menu.addItem(MainMenu.item(String(localized: "CellMenu.Copy"), #selector(copy(_:))))
        menu.addItem(MainMenu.item(String(localized: "CellMenu.Paste"), #selector(paste(_:))))
        menu.addItem(MainMenu.submenu(MainMenu.pasteSpecialMenu()))
        menu.addItem(MainMenu.item(String(localized: "Format.CopyFormatting"), #selector(copyFormatting(_:))))
        menu.addItem(MainMenu.item(String(localized: "Format.PasteFormatting"), #selector(pasteFormatting(_:))))
        menu.addItem(MainMenu.item(String(localized: "Mac.Menu.ClearContents"), #selector(clearContents(_:))))
        if let document, document.state.allowsComments {
            menu.addItem(.separator())
            if document.activeSheet.comments[address] != nil {
                menu.addItem(MainMenu.item(String(localized: "CellMenu.ShowComment"), #selector(showCommentPanel(_:))))
                menu.addItem(MainMenu.item(String(localized: "CellMenu.DeleteComment"), #selector(deleteComment(_:))))
            } else {
                menu.addItem(MainMenu.item(String(localized: "CellMenu.NewComment"), #selector(newComment(_:))))
                if !document.state.isNumbersDocument {
                    menu.addItem(MainMenu.item(String(localized: "CellMenu.NewNote"), #selector(newNote(_:))))
                }
            }
        }
        if let document, document.state.allowsHyperlinks || document.state.hyperlink(at: address, in: document.workbook) != nil {
            menu.addItem(.separator())
            if document.state.hyperlink(at: address, in: document.workbook) != nil {
                menu.addItem(MainMenu.item(String(localized: "Hyperlink.Menu.Open"), #selector(openHyperlink(_:))))
            }
            if document.state.allowsHyperlinks {
                menu.addItem(MainMenu.item(String(localized: "Hyperlink.Menu.Edit"), #selector(editHyperlink(_:))))
                if document.activeSheet.hyperlinks[address] != nil {
                    menu.addItem(MainMenu.item(String(localized: "Hyperlink.Remove"), #selector(removeHyperlink(_:))))
                }
            }
        }
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.InsertAbove"), #selector(insertRowsAbove(_:))))
        menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.InsertBelow"), #selector(insertRowsBelow(_:))))
        menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.InsertBefore"), #selector(insertColumnsBefore(_:))))
        menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.InsertAfter"), #selector(insertColumnsAfter(_:))))
        Self.shiftCellsItems().forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(String(localized: "Format.Merge.Merge"), #selector(mergeCells(_:))))
        menu.addItem(MainMenu.item(String(localized: "Format.Merge.Unmerge"), #selector(unmergeCells(_:))))
        menu.addItem(MainMenu.item(String(localized: "CellMenu.ResetFormatting"), #selector(clearFormatting(_:))))
        if let document, document.state.allowsValidationEditor {
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "CellRules.Menu"), #selector(editCellRules(_:))))
        }
        return menu
    }

    /// The menu for a right-click on a column letter or a row number.
    func headerMenu(forColumns isColumns: Bool) -> NSMenu {
        let menu = NSMenu()
        if isColumns {
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.InsertBefore"), #selector(insertColumnsBefore(_:))))
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.InsertAfter"), #selector(insertColumnsAfter(_:))))
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.AddAtEnd"), #selector(addColumnAtEnd(_:))))
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.Hide"), #selector(hideColumns(_:))))
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.Unhide"), #selector(unhideColumns(_:))))
            menu.addItem(MainMenu.item(String(localized: "Mac.Menu.UnhideAll"), #selector(unhideAll(_:))))
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.FitToContents"), #selector(fitColumnWidth(_:))))
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "Outline.GroupColumns"), #selector(groupColumns(_:))))
            menu.addItem(MainMenu.item(String(localized: "Outline.UngroupColumns"), #selector(ungroupColumns(_:))))
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Column.Delete"), #selector(deleteColumns(_:))))
        } else {
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.InsertAbove"), #selector(insertRowsAbove(_:))))
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.InsertBelow"), #selector(insertRowsBelow(_:))))
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.AddAtEnd"), #selector(addRowAtEnd(_:))))
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.Hide"), #selector(hideRows(_:))))
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.Unhide"), #selector(unhideRows(_:))))
            menu.addItem(MainMenu.item(String(localized: "Mac.Menu.UnhideAll"), #selector(unhideAll(_:))))
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.FitToContents"), #selector(fitRowHeight(_:))))
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "Outline.GroupRows"), #selector(groupRows(_:))))
            menu.addItem(MainMenu.item(String(localized: "Outline.UngroupRows"), #selector(ungroupRows(_:))))
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(String(localized: "HeaderMenu.Row.Delete"), #selector(deleteRows(_:))))
        }
        return menu
    }

    /// The menu for a right-click on a sheet tab.
    func sheetMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(MainMenu.item(String(localized: "SheetTabBar.Menu.Rename"), #selector(renameSheet(_:))))
        menu.addItem(MainMenu.item(String(localized: "SheetTabBar.Menu.Duplicate"), #selector(duplicateSheet(_:))))
        menu.addItem(MainMenu.item(String(localized: "SheetTabBar.Menu.Hide"), #selector(hideSheet(_:))))
        menu.addItem(.separator())
        menu.addItem(MainMenu.submenu(moveToSheetMenu()))
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(String(localized: "SheetTabBar.Menu.Delete"), #selector(deleteSheet(_:))))
        return menu
    }

    // MARK: - Validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action, let document else { return false }
        let style = document.state.representativeStyle(in: document.workbook)
        let sheet = document.activeSheet
        switch action {
        case #selector(freezeTopRow(_:)): menuItem.state = sheet.frozenRows == 1 && sheet.frozenColumns == 0 ? .on : .off
        case #selector(freezeFirstColumn(_:)):
            menuItem.state = sheet.frozenRows == 0 && sheet.frozenColumns == 1 ? .on : .off
        case #selector(toggleFilter(_:)): menuItem.state = sheet.filter(at: document.state.selectedAddress) != nil ? .on : .off
        case #selector(toggleAutoComplete(_:)): menuItem.state = EditorState.isAutoCompleteEnabled ? .on : .off
        case #selector(toggleGridLines(_:)): menuItem.state = sheet.showsGridLines ? .on : .off
        case #selector(toggleHeadings(_:)): menuItem.state = sheet.showsHeadings ? .on : .off
        case #selector(toggleZeros(_:)): menuItem.state = sheet.showsZeros ? .on : .off
        case #selector(toggleFormulas(_:)): menuItem.state = sheet.showsFormulas ? .on : .off
        case #selector(toggleBold(_:)): menuItem.state = style.isBold ? .on : .off
        case #selector(toggleItalic(_:)): menuItem.state = style.isItalic ? .on : .off
        case #selector(toggleUnderline(_:)): menuItem.state = style.isUnderlined ? .on : .off
        case #selector(toggleStrikethrough(_:)): menuItem.state = style.isStruckThrough ? .on : .off
        case #selector(toggleWrapText(_:)): menuItem.state = style.wrapsText ? .on : .off
        case #selector(alignHorizontally(_:)):
            menuItem.state = style.horizontalAlignment.rawValue == representedString(menuItem) ? .on : .off
        case #selector(alignVertically(_:)):
            menuItem.state = style.verticalAlignment.rawValue == representedString(menuItem) ? .on : .off
        case #selector(setNumberFormat(_:)):
            let preset = NumberFormatPreset.preset(matching: style.numberFormat)
            menuItem.state = preset?.rawValue == representedString(menuItem) ? .on : .off
        case #selector(toggleSheetProtection(_:)):
            menuItem.title = String(localized: sheet.isProtected ? "Protection.UnprotectSheet" : "Protection.ProtectSheet")
        case #selector(toggleWorkbookProtection(_:)):
            menuItem.title = String(
                localized: document.workbook.isStructureLocked ? "Protection.UnprotectWorkbook" : "Protection.ProtectWorkbook")
        default: break
        }
        return isEnabled(action, from: menuItem)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let action = item.action else { return true }
        return isEnabled(action, from: item)
    }

    /// Whether an action can be taken on what is in front, by the item that would send it.
    func isEnabled(_ action: Selector, from sender: Any? = nil) -> Bool {
        guard let document, !document.macroRunner.isRunning else { return false }
        let state = document.state
        let sheet = document.activeSheet
        let formatting = state.formatting
        let isCells = !sheet.isChartSheet
        let onCanvas = state.activeCanvas(in: document.workbook) != nil
        switch action {
        case #selector(toggleBold(_:)), #selector(toggleItalic(_:)), #selector(toggleUnderline(_:)),
             #selector(toggleStrikethrough(_:)), #selector(increaseFontSize(_:)), #selector(decreaseFontSize(_:)),
             #selector(alignHorizontally(_:)), #selector(alignVertically(_:)), #selector(toggleWrapText(_:)),
             #selector(orderFrontFillColorPanel(_:)), #selector(orderFrontTextColorPanel(_:)), #selector(removeFill(_:)):
            return isCells && formatting.contains(.styles)
        case #selector(showFonts(_:)):
            return isCells && formatting.contains(.fonts)
        case #selector(increaseIndent(_:)), #selector(decreaseIndent(_:)):
            return isCells && formatting.contains(.indents)
        case #selector(setNumberFormat(_:)):
            return isCells && formatting.contains(.numberFormats)
        case #selector(applyBorders(_:)):
            return isCells && formatting.contains(.borders)
        case #selector(mergeCells(_:)):
            return isCells && formatting.contains(.merging) && state.canMergeSelection(in: document.workbook)
        case #selector(unmergeCells(_:)):
            return isCells && formatting.contains(.merging) && state.canUnmergeSelection(in: document.workbook)
        case #selector(clearFormatting(_:)):
            return isCells && !formatting.isEmpty
        case #selector(insertRowsAbove(_:)), #selector(insertRowsBelow(_:)), #selector(insertColumnsBefore(_:)),
             #selector(insertColumnsAfter(_:)), #selector(deleteRows(_:)), #selector(deleteColumns(_:)),
             #selector(showRemoveDuplicatesPanel(_:)), #selector(insertCellsShiftingRight(_:)),
             #selector(insertCellsShiftingDown(_:)), #selector(deleteCellsShiftingLeft(_:)),
             #selector(deleteCellsShiftingUp(_:)):
            return isCells && state.allowsInsertingAndDeleting
        case #selector(showDataPanel(_:)):
            // Checking for errors or stepping through a formula changes nothing, so any table has them.
            let panel = representedString(sender).flatMap(EditorPanel.init(rawValue:))
            return isCells && (panel?.movesCells != true || state.allowsInsertingAndDeleting)
        case #selector(unhideRows(_:)):
            return isCells && state.selectionHasHiddenLines(columns: false, in: document.workbook)
        case #selector(unhideColumns(_:)):
            return isCells && state.selectionHasHiddenLines(columns: true, in: document.workbook)
        case #selector(sortAscending(_:)), #selector(sortDescending(_:)), #selector(showSortPanel(_:)),
             #selector(showGoalSeekPanel(_:)), #selector(startFunction(_:)):
            return isCells
        case #selector(toggleFilter(_:)), #selector(showFilterPanel(_:)):
            return isCells && state.allowsFiltering
        case #selector(toggleAbsoluteReference(_:)):
            return formulaEditor != nil
        case #selector(clearFilters(_:)):
            return isCells && sheet.filter(at: state.selectedAddress)?.isFiltering == true
        case #selector(groupRows(_:)), #selector(groupColumns(_:)):
            return isCells && !onCanvas && !document.isNumbers && !document.isPlainText
        case #selector(ungroupRows(_:)):
            return isCells && state.canUngroupSelection(.row, in: document.workbook)
        case #selector(ungroupColumns(_:)):
            return isCells && state.canUngroupSelection(.column, in: document.workbook)
        case #selector(insertChart(_:)):
            return isCells && !document.isPlainText && !document.isNumbers
        case #selector(insertShape(_:)), #selector(insertPicture(_:)):
            return isCells && !document.isPlainText && !document.isNumbers
        case #selector(formatObject(_:)):
            return state.selectedDrawingLocation(in: document.workbook).map {
                document.workbook.sheets[$0.sheet].preservedDrawingAnchors[$0.drawing].isEditable
            } ?? false
        case #selector(editChart(_:)):
            return !sheet.numbersCharts.isEmpty || state.selectedChartID != nil || (sheet.isChartSheet && !sheet.charts.isEmpty)
        case #selector(moveChartToNewSheet(_:)):
            return isCells && state.selectedChartID != nil
        case #selector(deleteSheet(_:)), #selector(hideSheet(_:)):
            return document.workbook.visibleSheets.count > 1 && !document.workbook.isStructureLocked
        case #selector(newSheet(_:)), #selector(duplicateSheet(_:)), #selector(renameSheet(_:)):
            return !document.workbook.isStructureLocked
        case #selector(toggleSheetProtection(_:)):
            return isCells && !document.isPlainText && !document.isNumbers
        case #selector(toggleWorkbookProtection(_:)):
            return !document.isPlainText && !document.isNumbers
        case #selector(removeTraceArrows(_:)):
            return !state.traceArrows.isEmpty
        case #selector(copyFormatting(_:)):
            return isCells && !state.formatting.isEmpty
        case #selector(pasteFormatting(_:)):
            return isCells && !state.formatting.isEmpty && state.copiedFormats != nil
        case #selector(paste(_:)), #selector(pasteSpecial(_:)):
            return isCells && (state.clipboard?.isEmpty == false
                || NSPasteboard.general.canReadObject(forClasses: [NSString.self]))
        case #selector(newNote(_:)):
            return isCells && state.allowsComments && !state.isNumbersDocument
        case #selector(newComment(_:)), #selector(showCommentPanel(_:)):
            return isCells && state.allowsComments
        case #selector(deleteComment(_:)):
            return isCells && state.allowsComments
                && state.selectedRanges.contains { range in sheet.comments.keys.contains { range.normalized.contains($0) } }
        case #selector(editHyperlink(_:)):
            return isCells && state.allowsHyperlinks
        case #selector(removeHyperlink(_:)):
            return isCells && state.allowsHyperlinks && state.selectionHasHyperlinks(in: document.workbook)
        case #selector(openHyperlink(_:)):
            return isCells && state.hyperlink(at: state.selectedAddress, in: document.workbook) != nil
        case #selector(freezeTopRow(_:)), #selector(freezeFirstColumn(_:)):
            return isCells && state.allowsHeaderFreeze && !onCanvas
        case #selector(freezePanesAtSelection(_:)):
            return isCells && state.allowsHeaderFreeze && !onCanvas
                && state.selection.normalized.start != CellAddress(row: 0, column: 0)
        case #selector(unfreezePanes(_:)):
            return isCells && state.allowsHeaderFreeze && !onCanvas && (sheet.frozenRows > 0 || sheet.frozenColumns > 0)
        case #selector(editPivotTable(_:)):
            return isCells && !document.isPlainText && !document.isNumbers
        case #selector(editCellRules(_:)):
            return isCells && state.allowsValidationEditor
        case #selector(toggleGridLines(_:)), #selector(toggleHeadings(_:)), #selector(toggleZeros(_:)),
             #selector(toggleFormulas(_:)):
            return isCells && state.allowsFreezingPanes && !onCanvas
        case #selector(newTable(_:)):
            return isCells && state.allowsArrangingCanvases
        case #selector(moveTableToSheet(_:)):
            return isCells && state.allowsArrangingCanvases
        case #selector(moveTableToOwnSheet(_:)):
            return state.allowsArrangingCanvases && onCanvas
        case #selector(toggleTableName(_:)), #selector(renameTable(_:)):
            return state.allowsLayingOutTables && onCanvas
        case #selector(showNames(_:)):
            return state.allowsDefinedNames
        case #selector(showUnsupportedFeatures(_:)):
            return !document.unsupportedFeatures.isEmpty
        case #selector(refreshPivotTables(_:)):
            return !document.workbook.pivotTables.isEmpty
        case #selector(showMacros(_:)):
            // Delimited text and Numbers documents have nowhere to keep macros.
            return !document.isPlainText && !document.isNumbers
        case #selector(zoomIn(_:)):
            return state.zoom < EditorState.zoomRange.upperBound
        case #selector(zoomOut(_:)):
            return state.zoom > EditorState.zoomRange.lowerBound
        default:
            return isCells || [#selector(selectPreviousSheet(_:)), #selector(selectNextSheet(_:)),
                               #selector(renameSheet(_:))].contains(action)
        }
    }

    private func representedString(_ sender: Any?) -> String? {
        if let item = sender as? NSMenuItem { return item.representedObject as? String }
        if let control = sender as? NSControl { return control.identifier?.rawValue }
        return nil
    }
}

extension WorkbookViewController: NSFontChanging {
    /// Applies what was picked in the Fonts panel to each selected cell's own
    /// font, as text views do: choosing a family keeps each cell's size, bold
    /// and italic, and choosing a size keeps each cell's family.
    func changeFont(_ sender: NSFontManager?) {
        let manager = sender ?? NSFontManager.shared
        guard document?.state.formatting.contains(.fonts) == true else { return }
        edit { state, workbook in
            state.applyStyle(in: &workbook) { style in
                let converted = manager.convert(CellRenderer.font(for: style, zoom: 1))
                let family = converted.familyName ?? ""
                let traits = manager.traits(of: converted)
                // The system font's family is private (".AppleSystemUIFont").
                style.fontName = family.isEmpty || family.hasPrefix(".") ? CellStyle.systemFontName : family
                style.fontSize = min(409, max(1, converted.pointSize))
                style.isBold = traits.contains(.boldFontMask)
                style.isItalic = traits.contains(.italicFontMask)
            }
        }
    }

    /// Only what a cell keeps: the face and its size.
    func validModesForFontPanel(_ fontPanel: NSFontPanel) -> NSFontPanel.ModeMask {
        [.collection, .face, .size]
    }
}
