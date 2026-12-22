import SwiftUI
import TablesEngine

/// The workbook the menu bar acts on: the one in the window in front.
struct WorkbookCommandContext {
    var document: Binding<TablesDocument>
    var state: EditorState
}

extension FocusedValues {
    @Entry var workbookContext: WorkbookCommandContext?
}

/// The iPad menu bar: the Mac app's Edit, Insert, Format, Table and View menus.
struct WorkbookCommands: Commands {
    @FocusedValue(\.workbookContext) private var context

    private var state: EditorState? { context?.state }
    private var sheet: Worksheet? { context.map { $0.state.activeSheet(in: $0.document.wrappedValue.workbook) } }
    private var isEditing: Bool { state?.editingAddress != nil }
    private var hasStyles: Bool { state?.formatting.contains(.styles) == true }
    /// A chart sheet has no cells for the commands that work on them.
    private var hasCells: Bool { sheet?.isChartSheet == false }

    private func edit(_ change: (EditorState, inout Workbook) -> Void) {
        guard let context else { return }
        change(context.state, &context.document.wrappedValue.workbook)
    }

    private func show(_ panel: EditorPanel) {
        state?.presentedPanel = panel
    }

    /// Whether cut, copy, paste and Select All are the sheet's. They are the
    /// text's while any is being typed, in a cell or in a field of a panel,
    /// an alert or the lock screen, and a panel's own while one is up.
    static func actsOnSheet(hasWorkbook: Bool, isEditing: Bool, hasPanel: Bool, isTextFocused: Bool) -> Bool {
        hasWorkbook && !isEditing && !hasPanel && !isTextFocused
    }

    private var actsOnSheet: Bool {
        Self.actsOnSheet(
            hasWorkbook: context != nil, isEditing: isEditing, hasPanel: state?.presentedPanel != nil,
            isTextFocused: UIResponder.first is UITextInput)
    }

    private func clipboard(_ action: Selector, _ change: (EditorState, inout Workbook) -> Void) {
        if actsOnSheet {
            edit(change)
        } else {
            UIApplication.shared.sendAction(action, to: nil, from: nil, for: nil)
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .pasteboard) {
            Button("CellMenu.Cut") { clipboard(#selector(UIResponderStandardEditActions.cut(_:))) { $0.cutSelection(in: &$1) } }
                .keyboardShortcut("x")
            Button("CellMenu.Copy") {
                clipboard(#selector(UIResponderStandardEditActions.copy(_:))) { state, workbook in state.copySelection(in: workbook) }
            }
            .keyboardShortcut("c")
            Button("CellMenu.Paste") { clipboard(#selector(UIResponderStandardEditActions.paste(_:))) { $0.paste(in: &$1) } }
                .keyboardShortcut("v")
            Menu("PasteSpecial.Menu") {
                ForEach(PasteSpecialKind.allCases) { kind in
                    Button(kind.title) { edit { $0.paste(kind.options, in: &$1) } }
                }
            }
            .disabled(isEditing || !hasCells)
            Button("Format.CopyFormatting") { edit { state, workbook in state.copyFormatting(in: workbook) } }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(isEditing || !hasStyles || !hasCells)
            Button("Format.PasteFormatting") { edit { $0.pasteFormatting(in: &$1) } }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(isEditing || !hasStyles || !hasCells || state?.copiedFormats == nil)
            Divider()
            Button("Mac.Menu.SelectAll") {
                if actsOnSheet, let sheet {
                    state?.selectAll(in: sheet)
                } else {
                    UIApplication.shared.sendAction(#selector(UIResponderStandardEditActions.selectAll(_:)), to: nil, from: nil, for: nil)
                }
            }
            .keyboardShortcut("a")
            Button("Mac.Menu.ClearContents") { edit { $0.clearContents(in: &$1) } }
                .disabled(isEditing || !hasCells)
            Divider()
            Button("Toolbar.Find") { show(.find) }
                .keyboardShortcut("f")
        }

        CommandMenu("Mac.Menu.Insert") {
            Group {
                Group {
                    Button("HeaderMenu.Row.InsertAbove") { edit { $0.insertRows(above: true, in: &$1) } }
                    Button("HeaderMenu.Row.InsertBelow") { edit { $0.insertRows(above: false, in: &$1) } }
                    Button("HeaderMenu.Column.InsertBefore") { edit { $0.insertColumns(before: true, in: &$1) } }
                    Button("HeaderMenu.Column.InsertAfter") { edit { $0.insertColumns(before: false, in: &$1) } }
                }
                .disabled(state?.allowsInsertingAndDeleting != true || !hasCells)
                Divider()
                Button("Mac.Menu.NewSheet") { edit { $0.addSheet(in: &$1) } }
                Button("Toolbar.InsertFunction") { show(.functions) }
                    .disabled(!hasCells)
                Button("Pivot.Menu") { edit { $0.beginEditingPivotTable(in: &$1) } }
                    .disabled(!hasCells || isEditing || state?.allowsDataValidation != true)
                if state?.isNumbersDocument == true {
                    Button("Chart.Menu.Edit") { show(.chart) }
                        .disabled(sheet?.numbersCharts.isEmpty != false)
                } else {
                    Button("Toolbar.InsertChart") { show(.chart) }
                        .disabled(!hasCells)
                }
                Divider()
                Button("CellMenu.NewComment") {
                    guard let context else { return }
                    context.state.showComment(at: context.state.selectedAddress, kind: .thread, in: context.document.wrappedValue.workbook)
                }
                .disabled(state?.allowsComments != true || !hasCells)
                Button("Mac.Menu.Names") { show(.names) }
                    .disabled(state?.allowsDefinedNames != true)
            }
            .disabled(context == nil)
        }

        CommandMenu("Mac.Menu.Format") {
            Group {
                Group {
                    Button("Toolbar.Bold") { edit { $0.toggleBold(in: &$1) } }
                        .keyboardShortcut("b")
                    Button("Toolbar.Italic") { edit { $0.toggleItalic(in: &$1) } }
                        .keyboardShortcut("i")
                    Button("Toolbar.Underline") { edit { $0.toggleUnderline(in: &$1) } }
                        .keyboardShortcut("u")
                    Button("Mac.Toolbar.Strikethrough") { edit { $0.toggleStrikethrough(in: &$1) } }
                }
                .disabled(!hasStyles || isEditing)
                Divider()
                Button { show(.format) } label: { Text("\(Text("Panel.Format.Title"))…") }
                Button("Toolbar.NumberFormat") { show(.numberFormat) }
                Divider()
                Button("Format.Merge.Merge") { edit { $0.mergeSelection(in: &$1) } }
                    .disabled(state?.formatting.contains(.merging) != true)
                Button("Format.Merge.Unmerge") { edit { $0.unmergeSelection(in: &$1) } }
                    .disabled(state?.formatting.contains(.merging) != true)
                Button("CellMenu.ResetFormatting") { edit { $0.clearFormatting(in: &$1) } }
                    .disabled(state?.formatting.isEmpty != false)
            }
            .disabled(context == nil || !hasCells)
        }

        CommandMenu("Mac.Menu.Table") {
            Group {
                Group {
                    Button("HeaderMenu.Row.Delete") { edit { $0.deleteSelectedRows(in: &$1) } }
                    Button("HeaderMenu.Column.Delete") { edit { $0.deleteSelectedColumns(in: &$1) } }
                }
                .disabled(state?.allowsInsertingAndDeleting != true)
                Button("HeaderMenu.Row.Hide") { edit { $0.setSelectedRows(hidden: true, in: &$1) } }
                Button("HeaderMenu.Column.Hide") { edit { $0.setSelectedColumns(hidden: true, in: &$1) } }
                Button("Mac.Menu.UnhideAll") { edit { $0.unhideEverything(in: &$1) } }
                Divider()
                Button("Sort.Ascending") { edit { $0.sortSelection(ascending: true, in: &$1) } }
                Button("Sort.Descending") { edit { $0.sortSelection(ascending: false, in: &$1) } }
                Button("Sort.Custom") { show(.sort) }
                Button("Toolbar.FlashFill") { edit { $0.flashFill(in: &$1) } }
                    .keyboardShortcut("e", modifiers: .control)
                Divider()
                Group {
                    Button("Mac.Menu.Filter") { edit { $0.toggleAutoFilter(in: &$1) } }
                        .keyboardShortcut("l", modifiers: [.command, .shift])
                    Button("Filter.Show") { edit { state, workbook in state.showFilter(in: workbook) } }
                    Button("Filter.ClearAll") { edit { $0.clearFilters(in: &$1) } }
                }
                .disabled(state?.allowsFiltering != true)
                Divider()
                Group {
                    Button("Outline.GroupRows") { edit { $0.groupSelection(.row, in: &$1) } }
                    Button("Outline.UngroupRows") { edit { $0.ungroupSelection(.row, in: &$1) } }
                    Button("Outline.GroupColumns") { edit { $0.groupSelection(.column, in: &$1) } }
                    Button("Outline.UngroupColumns") { edit { $0.ungroupSelection(.column, in: &$1) } }
                }
                .disabled(state?.allowsOutlines != true)
            }
            .disabled(context == nil || isEditing || !hasCells)
        }

        CommandGroup(after: .toolbar) {
            Button("Mac.Menu.ZoomIn") { edit { $0.stepZoom(by: 1.25, in: &$1) } }
                .keyboardShortcut("+")
            Button("Mac.Menu.ZoomOut") { edit { $0.stepZoom(by: 1 / 1.25, in: &$1) } }
                .keyboardShortcut("-")
            Button("Mac.Menu.ActualSize") { edit { $0.stepZoom(by: nil, in: &$1) } }
                .keyboardShortcut("0")
            Divider()
            Group {
                Button("Mac.Menu.FreezeTopRow") { edit { $0.freezePanes(rows: 1, columns: 0, in: &$1) } }
                Button("Mac.Menu.FreezeFirstColumn") { edit { $0.freezePanes(rows: 0, columns: 1, in: &$1) } }
                Button("Mac.Menu.FreezeAtSelection") { edit { $0.freezePanesAtSelection(in: &$1) } }
                Button("Mac.Menu.Unfreeze") { edit { $0.freezePanes(rows: 0, columns: 0, in: &$1) } }
            }
            .disabled(state?.allowsHeaderFreeze != true || !hasCells)
            Divider()
            Group {
                Toggle("View.GridLines", isOn: viewOption(\.showsGridLines))
                Toggle("View.Headings", isOn: viewOption(\.showsHeadings))
                Toggle("View.ShowFormulas", isOn: viewOption(\.showsFormulas))
            }
            .disabled(state?.allowsFreezingPanes != true || !hasCells)
        }
    }

    private func viewOption(_ option: WritableKeyPath<Worksheet, Bool>) -> Binding<Bool> {
        Binding(
            get: { sheet?[keyPath: option] ?? false },
            set: { isOn in edit { $0.setViewOption(option, to: isOn, in: &$1) } })
    }
}

extension UIResponder {
    private static weak var found: UIResponder?

    /// Whatever has the keyboard, if anything.
    static var first: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(noteAsFirst), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func noteAsFirst() {
        UIResponder.found = self
    }
}
