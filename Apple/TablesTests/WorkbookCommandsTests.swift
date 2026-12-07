#if canImport(UIKit)
import Testing
@testable import Tables

@Suite("The iPad menu bar")
struct WorkbookCommandsTests {
    @Test("Cut, copy, paste and Select All are the sheet's only while nothing else is being typed in or shown")
    func clipboardTarget() {
        #expect(WorkbookCommands.actsOnSheet(hasWorkbook: true, isEditing: false, hasPanel: false, isTextFocused: false))
        // A locked workbook's password field, with no workbook to act on.
        #expect(!WorkbookCommands.actsOnSheet(hasWorkbook: false, isEditing: false, hasPanel: false, isTextFocused: true))
        #expect(!WorkbookCommands.actsOnSheet(hasWorkbook: true, isEditing: true, hasPanel: false, isTextFocused: true))
        // A field in Find or Go To, and a panel with no field in it.
        #expect(!WorkbookCommands.actsOnSheet(hasWorkbook: true, isEditing: false, hasPanel: true, isTextFocused: true))
        #expect(!WorkbookCommands.actsOnSheet(hasWorkbook: true, isEditing: false, hasPanel: true, isTextFocused: false))
        // A field in an alert, which is no panel.
        #expect(!WorkbookCommands.actsOnSheet(hasWorkbook: true, isEditing: false, hasPanel: false, isTextFocused: true))
    }
}
#endif
