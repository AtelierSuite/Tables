import SwiftUI
import TablesEngine

/// Builds the action list for a cell, in the same shape the header menus use so
/// the long-press and double-tap paths can share one description of the menu.
@MainActor
struct CellMenuBuilder {
    /// The cell the menu was opened from, so it can act on that cell even when
    /// the selection is somewhere else.
    let address: CellAddress
    let workbook: Binding<Workbook>
    let state: EditorState

    private var activeSheet: Worksheet { state.activeSheet(in: workbook.wrappedValue) }

    /// Whether there is anything to paste — the app's own clipboard if the copy
    /// happened here, otherwise text sitting on the system pasteboard.
    private var canPaste: Bool {
        if state.hasCurrentClipboard { return true }
        #if canImport(UIKit)
        return UIPasteboard.general.hasStrings
        #else
        return NSPasteboard.general.canReadObject(forClasses: [NSString.self])
        #endif
    }

    func actions() -> [HeaderMenuAction] {
        var actions = [
            // The way into the in-cell editor by touch, since the double tap
            // raises this menu.
            HeaderMenuAction(title: String(localized: "CellMenu.Edit"), symbol: "pencil") {
                target()
                state.beginEditing(address, in: workbook.wrappedValue)
            },
            .separator,
            HeaderMenuAction(title: String(localized: "CellMenu.Copy"), symbol: "doc.on.doc") {
                target()
                state.copySelection(in: workbook.wrappedValue)
            },
            HeaderMenuAction(title: String(localized: "CellMenu.Cut"), symbol: "scissors") {
                target()
                state.cutSelection(in: &workbook.wrappedValue)
            },
            HeaderMenuAction(
                title: String(localized: "CellMenu.Paste"), symbol: "doc.on.clipboard",
                isEnabled: canPaste
            ) {
                target()
                state.paste(in: &workbook.wrappedValue)
            },
            HeaderMenuAction(
                title: String(localized: "PasteSpecial.Menu"), symbol: "doc.on.clipboard.fill", isEnabled: canPaste,
                children: PasteSpecialKind.allCases.map { kind in
                    HeaderMenuAction(title: kind.title, symbol: "doc.on.clipboard") {
                        target()
                        state.paste(kind.options, in: &workbook.wrappedValue)
                    }
                }),
            HeaderMenuAction(
                title: String(localized: "CellMenu.Autofill"), symbol: "arrow.down.forward.square",
                isEnabled: !state.hasMultipleSelections
            ) {
                target()
                state.isAutoFilling = true
            },
        ]
        if state.allowsComments {
            actions.append(.separator)
            if activeSheet.comments[address] != nil {
                actions += [
                    HeaderMenuAction(title: String(localized: "CellMenu.ShowComment"), symbol: "text.bubble") {
                        state.showComment(at: address, kind: .thread, in: workbook.wrappedValue)
                    },
                    HeaderMenuAction(
                        title: String(localized: "CellMenu.DeleteComment"), symbol: "trash", kind: .destructive
                    ) {
                        state.deleteComment(at: address, in: &workbook.wrappedValue)
                    },
                ]
            } else {
                actions += [
                    HeaderMenuAction(title: String(localized: "CellMenu.NewComment"), symbol: "plus.bubble") {
                        state.showComment(at: address, kind: .thread, in: workbook.wrappedValue)
                    },
                ]
                if !state.isNumbersDocument {
                    actions.append(HeaderMenuAction(title: String(localized: "CellMenu.NewNote"), symbol: "note.text.badge.plus") {
                        state.showComment(at: address, kind: .note, in: workbook.wrappedValue)
                    })
                }
            }
        }
        if state.allowsInsertingAndDeleting, !state.hasMultipleSelections {
            actions += shiftActions()
        }
        actions += sortAndFilterActions()
        actions += hyperlinkActions()
        if state.formatting.contains(.merging) {
            actions += mergeActions()
        }
        if !state.formatting.isEmpty {
            actions += [
                .separator,
                HeaderMenuAction(title: String(localized: "Format.CopyFormatting"), symbol: "eyedropper") {
                    target()
                    state.copyFormatting(in: workbook.wrappedValue)
                },
                HeaderMenuAction(
                    title: String(localized: "Format.PasteFormatting"), symbol: "paintbrush.pointed",
                    isEnabled: state.copiedFormats != nil
                ) {
                    target()
                    state.pasteFormatting(in: &workbook.wrappedValue)
                },
                HeaderMenuAction(
                    title: String(localized: "CellMenu.ResetFormatting"), symbol: "paintbrush"
                ) {
                    target()
                    state.clearFormatting(in: &workbook.wrappedValue)
                },
            ]
        }
        if state.allowsValidationEditor {
            actions.append(.separator)
            // The cell's list, for when its arrow is out of reach.
            if state.selection.normalized == CellRange(address), state.dropDownRule(in: workbook.wrappedValue) != nil {
                actions.append(HeaderMenuAction(
                    title: String(localized: "DataValidation.ChooseFromList"), symbol: "list.bullet",
                    children: Self.listActions(workbook: workbook, state: state)))
            }
            actions.append(HeaderMenuAction(
                title: String(localized: "CellRules.Menu"), symbol: "checkmark.shield"
            ) {
                target()
                state.isEditingCellRules = true
            })
        }
        if state.allowsDataValidation {
            actions.append(HeaderMenuAction(title: String(localized: "Pivot.Menu"), symbol: "tablecells.badge.ellipsis") {
                target()
                state.beginEditingPivotTable(in: &workbook.wrappedValue)
            })
        }
        return actions
    }

    /// The entries of the selected cell's validation list, each entering itself.
    static func listActions(workbook: Binding<Workbook>, state: EditorState) -> [HeaderMenuAction] {
        (state.dropDownItems(in: workbook.wrappedValue) ?? []).map { entry in
            HeaderMenuAction(title: entry) { state.enter(entry, in: &workbook.wrappedValue) }
        }
    }

    /// Inserting cells at the selection and deleting the selected cells,
    /// with their neighbours moved along.
    private func shiftActions() -> [HeaderMenuAction] {
        func action(_ title: String.LocalizationValue, _ symbol: String, _ direction: CellShiftDirection, inserting: Bool)
            -> HeaderMenuAction {
            HeaderMenuAction(title: String(localized: title), symbol: symbol) {
                target()
                state.shiftCells(direction, inserting: inserting, in: &workbook.wrappedValue)
            }
        }
        return [
            .separator,
            HeaderMenuAction(title: String(localized: "HeaderMenu.Row.InsertAbove"), symbol: "arrow.up.to.line") {
                target()
                state.insertRows(above: true, in: &workbook.wrappedValue)
            },
            HeaderMenuAction(title: String(localized: "HeaderMenu.Row.InsertBelow"), symbol: "arrow.down.to.line") {
                target()
                state.insertRows(above: false, in: &workbook.wrappedValue)
            },
            HeaderMenuAction(title: String(localized: "HeaderMenu.Column.InsertBefore"), symbol: "arrow.left.to.line") {
                target()
                state.insertColumns(before: true, in: &workbook.wrappedValue)
            },
            HeaderMenuAction(title: String(localized: "HeaderMenu.Column.InsertAfter"), symbol: "arrow.right.to.line") {
                target()
                state.insertColumns(before: false, in: &workbook.wrappedValue)
            },
            HeaderMenuAction(
                title: String(localized: "CellMenu.InsertCells"), symbol: "plus.square",
                children: [
                    action("CellMenu.ShiftRight", "arrow.right", .horizontal, inserting: true),
                    action("CellMenu.ShiftDown", "arrow.down", .vertical, inserting: true),
                ]),
            HeaderMenuAction(
                title: String(localized: "CellMenu.DeleteCells"), symbol: "minus.square",
                children: [
                    action("CellMenu.ShiftLeft", "arrow.left", .horizontal, inserting: false),
                    action("CellMenu.ShiftUp", "arrow.up", .vertical, inserting: false),
                ]),
        ]
    }

    /// Sorting the data around the cell, and its filter.
    private func sortAndFilterActions() -> [HeaderMenuAction] {
        var children = [
            HeaderMenuAction(title: String(localized: "Sort.Ascending"), symbol: "arrow.up") {
                target()
                state.sortSelection(ascending: true, in: &workbook.wrappedValue)
            },
            HeaderMenuAction(title: String(localized: "Sort.Descending"), symbol: "arrow.down") {
                target()
                state.sortSelection(ascending: false, in: &workbook.wrappedValue)
            },
            HeaderMenuAction(title: String(localized: "Sort.Custom"), symbol: "arrow.up.arrow.down") {
                target()
                state.presentedPanel = .sort
            },
        ]
        if state.allowsFiltering {
            children.append(.separator)
            children.append(
                HeaderMenuAction(
                    title: String(localized: "Filter.Show"), symbol: "line.3.horizontal.decrease.circle"
                ) {
                    target()
                    state.showFilter(forColumn: address.column, in: workbook.wrappedValue)
                })
        }
        return [
            .separator,
            HeaderMenuAction(
                title: String(localized: "CellMenu.SortAndFilter"), symbol: "arrow.up.arrow.down", children: children),
        ]
    }

    /// Following the cell's link, and adding, editing or removing it.
    private func hyperlinkActions() -> [HeaderMenuAction] {
        var actions: [HeaderMenuAction] = []
        if state.hyperlink(at: address, in: workbook.wrappedValue) != nil {
            actions.append(HeaderMenuAction(title: String(localized: "Hyperlink.Menu.Open"), symbol: "arrow.up.right.square") {
                openHyperlink()
            })
        }
        if state.allowsHyperlinks {
            let hasLink = activeSheet.hyperlinks[address] != nil
            actions.append(HeaderMenuAction(
                title: hasLink
                    ? String(localized: "Hyperlink.Menu.EditExisting") : String(localized: "Hyperlink.Menu.Add"),
                symbol: "link"
            ) {
                state.select(address, in: activeSheet)
                state.hyperlinkEditorAddress = address
            })
            if hasLink {
                actions.append(HeaderMenuAction(
                    title: String(localized: "Hyperlink.Remove"), symbol: "link.badge.minus", kind: .destructive
                ) {
                    target()
                    state.removeHyperlinks(in: &workbook.wrappedValue)
                })
            }
        }
        return actions.isEmpty ? [] : [.separator] + actions
    }

    /// Opens an outside address, or goes to the place in the workbook named.
    private func openHyperlink() {
        let workbook = workbook.wrappedValue
        switch state.hyperlinkDestination(at: address, in: workbook) {
        case .external(let address)?:
            guard let url = EditorState.url(forHyperlinkAddress: address) else {
                state.errorMessage = String(localized: "Hyperlink.CannotOpen")
                return
            }
            #if canImport(UIKit)
            UIApplication.shared.open(url)
            #else
            NSWorkspace.shared.open(url)
            #endif
        case .cells(let sheet, let range)?:
            if state.activeSheetID != sheet { state.selectSheet(sheet, in: workbook) }
            state.reveal(range, in: workbook)
        case nil:
            state.errorMessage = String(localized: "Hyperlink.CannotOpen")
        }
    }

    /// Merging or splitting whichever is possible for the selection the menu
    /// was raised in. Opened from outside the selection, there is only the
    /// one cell to act on, which can be split but never merged.
    private func mergeActions() -> [HeaderMenuAction] {
        let workbook = workbook.wrappedValue
        let isInSelection = state.selection.normalized.contains(address)
        var actions: [HeaderMenuAction] = []
        if isInSelection, state.canMergeSelection(in: workbook) {
            actions.append(
                HeaderMenuAction(
                    title: String(localized: "Format.Merge.Merge"),
                    symbol: "arrow.right.and.line.vertical.and.arrow.left"
                ) {
                    state.mergeSelection(in: &self.workbook.wrappedValue)
                }
            )
        }
        let canUnmerge = isInSelection
            ? state.canUnmergeSelection(in: workbook)
            : activeSheet.mergedRange(containing: address) != nil
        if canUnmerge {
            actions.append(
                HeaderMenuAction(
                    title: String(localized: "Format.Merge.Unmerge"),
                    symbol: "arrow.left.and.line.vertical.and.arrow.right"
                ) {
                    target()
                    state.unmergeSelection(in: &self.workbook.wrappedValue)
                }
            )
        }
        return actions.isEmpty ? [] : [.separator] + actions
    }

    /// Points the selection at the cell this menu belongs to, unless it is
    /// already part of a larger selection the user made.
    private func target() {
        guard !state.selection.normalized.contains(address) else { return }
        state.select(address, in: activeSheet)
    }
}
