import AppKit
import TablesEngine

/// The cells in view, as a grid VoiceOver can read and move through by row
/// and column, and the selection spoken as it changes.
extension GridView {
    private static let rowLimit = 80
    private static let columnLimit = 40

    private var accessibleLines: (rows: Range<Int>, columns: Range<Int>)? {
        guard let document, !document.activeSheet.isChartSheet else { return nil }
        let metrics = document.state.metrics
        let visible = visibleRect
        guard visible.width > 0, visible.height > 0 else { return nil }
        let rows = metrics.rows(in: Double(visible.minY)...Double(visible.maxY), overscan: 0)
        let columns = metrics.columns(in: Double(visible.minX)...Double(visible.maxX), overscan: 0)
        guard !rows.isEmpty, !columns.isEmpty else { return nil }
        return (rows.lowerBound..<min(rows.upperBound, rows.lowerBound + Self.rowLimit),
                columns.lowerBound..<min(columns.upperBound, columns.lowerBound + Self.columnLimit))
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .grid }

    override func accessibilityLabel() -> String? { document?.activeSheet.name }

    override func accessibilityRowCount() -> Int { accessibleLines?.rows.count ?? 0 }

    override func accessibilityColumnCount() -> Int { accessibleLines?.columns.count ?? 0 }

    override func accessibilityOrientation() -> NSAccessibilityOrientation { .vertical }

    override func accessibilityChildren() -> [Any]? {
        guard let document, let lines = accessibleLines else { return [] }
        let sheet = document.activeSheet
        let metrics = document.state.metrics
        var elements: [NSAccessibilityElement] = []
        for (rowIndex, row) in lines.rows.enumerated() where !sheet.hiddenRows.contains(row) {
            for (columnIndex, column) in lines.columns.enumerated() where !sheet.hiddenColumns.contains(column) {
                let address = CellAddress(row: row, column: column)
                // A merged region is read once, from its first cell.
                if let merge = sheet.mergedRange(containing: address)?.normalized, merge.start != address { continue }
                let frame = metrics.frame(for: sheet.mergedRange(containing: address) ?? CellRange(address))
                let element = NSAccessibilityElement.element(
                    withRole: .cell, frame: NSAccessibility.screenRect(fromView: self, rect: frame),
                    label: CellSpeech.description(of: sheet.displayedCell(at: address), at: address), parent: self)
                guard let element = element as? NSAccessibilityElement else { continue }
                element.setAccessibilityRowIndexRange(NSRange(location: rowIndex, length: 1))
                element.setAccessibilityColumnIndexRange(NSRange(location: columnIndex, length: 1))
                element.setAccessibilityHelp(CellSpeech.formulaHint(for: sheet[address]))
                element.setAccessibilitySelected(document.state.selection.normalized.contains(address))
                element.setAccessibilityIdentifier("cell.\(address.a1)")
                elements.append(element)
            }
        }
        return elements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        (accessibilityChildren() as? [NSAccessibilityElement])?.filter { $0.isAccessibilitySelected() }
    }

    /// Says the selection aloud once it has moved, while VoiceOver is on.
    func announceSelection() {
        guard let document, NSWorkspace.shared.isVoiceOverEnabled, document.state.editingAddress == nil,
              !document.activeSheet.isChartSheet else { return }
        let state = document.state
        let spoken = CellSpeech.selection(state.selection, anchor: state.selectedAddress, in: document.activeSheet)
        guard spoken != lastAnnouncement else { return }
        lastAnnouncement = spoken
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: spoken, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }
}
