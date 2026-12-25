import AppKit
import SwiftUI
import TablesEngine

/// The sort, filter, Goal Seek and Remove Duplicates panels, shown in a popover on the cell they
/// are about: the selection, or the column's header cell for a filter.
extension WorkbookViewController {
    static let popoverPanels: Set<EditorPanel> = [
        .sort, .filter, .goalSeek, .removeDuplicates, .textToColumns, .subtotals, .consolidate,
        .dataTable, .scenarios, .errorChecking, .evaluateFormula,
    ]

    /// Shows the popover while the session asks for one of the panels, and
    /// keeps the workbook it shows up to date.
    func syncSortFilterPopover(in document: WorkbookDocument) {
        let state = document.state
        guard let panel = state.presentedPanel, Self.popoverPanels.contains(panel),
              !document.activeSheet.isChartSheet else {
            if let popover = sortFilterPopover, popover.isShown { popover.close() }
            return
        }
        sortFilterModel?.refresh()
        if let popover = sortFilterPopover, popover.isShown {
            if sortFilterPanel == panel { return }
            // The other panel was asked for: this one makes way for it.
            sortFilterPopover = nil
            popover.close()
        }

        let sheet = document.activeSheet
        var address = state.selectedAddress
        if panel == .filter, let filter = sheet.filter(at: state.selectedAddress) {
            address = CellAddress(row: filter.range.start.row, column: state.filterColumn ?? address.column)
        }
        let rect = state.metrics.frame(for: sheet.mergedRange(containing: address) ?? CellRange(address))
        let model = HostedWorkbook(document: document)
        let content: AnyView
        switch panel {
        case .sort: content = AnyView(SortPanel(workbook: model.binding, state: state))
        case .goalSeek: content = AnyView(GoalSeekPanel(workbook: model.binding, state: state))
        case .removeDuplicates: content = AnyView(RemoveDuplicatesPanel(workbook: model.binding, state: state))
        case .textToColumns: content = AnyView(TextToColumnsPanel(workbook: model.binding, state: state))
        case .subtotals: content = AnyView(SubtotalsPanel(workbook: model.binding, state: state))
        case .consolidate: content = AnyView(ConsolidatePanel(workbook: model.binding, state: state))
        case .dataTable: content = AnyView(DataTablePanel(workbook: model.binding, state: state))
        case .scenarios: content = AnyView(ScenariosPanel(workbook: model.binding, state: state))
        case .errorChecking:
            content = AnyView(ErrorCheckingPanel(workbook: model.binding, state: state) { [weak self] in
                DispatchQueue.main.async { self?.document?.notify() }
            })
        case .evaluateFormula: content = AnyView(EvaluateFormulaPanel(workbook: model.binding, state: state))
        default: content = AnyView(FilterPanel(workbook: model.binding, state: state))
        }
        let height: CGFloat = panel == .goalSeek || panel == .dataTable ? 300 : panel == .sort ? 440 : 480
        let host = NSHostingController(rootView: content.frame(width: 320, height: height))
        let popover = NSPopover()
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self
        popover.appearance = NSApp.effectiveAppearance
        grid.reveal(address)
        popover.show(relativeTo: rect, of: grid.host(for: address), preferredEdge: .maxY)
        sortFilterPopover = popover
        sortFilterModel = model
        sortFilterPanel = panel
    }

    func sortFilterPopoverDidClose() {
        sortFilterPopover = nil
        sortFilterModel = nil
        guard let document else { return }
        if document.state.presentedPanel == sortFilterPanel {
            document.state.presentedPanel = nil
            document.notify()
        }
        sortFilterPanel = nil
        view.window?.makeFirstResponder(grid)
    }
}
