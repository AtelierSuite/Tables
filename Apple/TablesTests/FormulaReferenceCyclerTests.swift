import Foundation
import Testing
@testable import TablesEngine

/// F4: turning the reference at the caret through its absolute forms.
@Suite("Cycling references")
struct FormulaReferenceCyclerTests {
    private func cycle(_ text: String, caret: Int, times: Int = 1) -> String? {
        var current = (text: text, caret: caret)
        for _ in 0..<times {
            guard let next = FormulaReferenceCycler.cycled(current.text, caret: current.caret) else { return nil }
            current = next
        }
        return current.text
    }

    @Test("A reference goes through its four forms and back")
    func fourForms() {
        #expect(cycle("=A1+B2", caret: 3) == "=$A$1+B2")
        #expect(cycle("=A1+B2", caret: 3, times: 2) == "=A$1+B2")
        #expect(cycle("=A1+B2", caret: 3, times: 3) == "=$A1+B2")
        #expect(cycle("=A1+B2", caret: 3, times: 4) == "=A1+B2")
    }

    @Test("The caret picks the reference it is in or has just passed")
    func picksByCaret() {
        #expect(cycle("=A1+B2", caret: 1) == "=$A$1+B2")
        #expect(cycle("=A1+B2", caret: 2) == "=$A$1+B2")
        #expect(cycle("=A1+B2", caret: 4) == "=A1+$B$2")
        #expect(cycle("=A1+B2", caret: 6) == "=A1+$B$2")
        #expect(cycle("=A1,B2", caret: 3) == "=$A$1,B2")
        #expect(cycle("=SUM(1,2)", caret: 5) == nil)
        #expect(cycle("A1", caret: 1) == nil)
    }

    @Test("The caret lands at the end of the changed reference")
    func caretFollows() {
        let result = FormulaReferenceCycler.cycled("=A1+B2", caret: 2)
        #expect(result?.caret == 5)
        #expect(FormulaReferenceCycler.cycled("=$A$1+B2", caret: 5)?.caret == 4)
    }

    @Test("Both corners of a range change together, and a sheet name stays")
    func rangesAndSheets() {
        #expect(cycle("=SUM(A1:B10)", caret: 8) == "=SUM($A$1:$B$10)")
        #expect(cycle("=SUM($A$1:$B$10)", caret: 8) == "=SUM(A$1:B$10)")
        #expect(cycle("=Sheet2!C3*2", caret: 10) == "=Sheet2!$C$3*2")
        #expect(cycle("='My Sheet'!C3", caret: 14) == "='My Sheet'!$C$3")
        #expect(cycle("=A$1", caret: 4) == "=$A1")
    }
}
