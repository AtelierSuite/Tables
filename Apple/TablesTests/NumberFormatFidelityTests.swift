import Foundation
import Testing
@testable import TablesEngine

@Suite("Number formats files use")
struct NumberFormatFidelityTests {
    private func text(_ value: Double, _ format: String) -> String {
        CellFormatter.displayText(for: .number(value), format: format)
    }

    private func serial(_ year: Int, _ month: Int, _ day: Int) -> Double {
        FormulaDates.serial(year: year, month: month, day: day)
    }

    @Test("Conditions choose the section")
    func conditions() {
        #expect(text(1500, "[>=1000]0\"+\";0") == "1500+")
        #expect(text(999, "[>=1000]0\"+\";0") == "999")
        #expect(text(50, "[<=100]0.0;[>100]0") == "50.0")
        #expect(text(150, "[<=100]0.0;[>100]0") == "150")
        #expect(text(-5, "0;(0)") == "(5)")
        #expect(text(-5, "0") == "-5")
    }

    @Test("General in a section is not taken for an era")
    func generalSection() {
        #expect(text(-3, "General;(General)") == "(3)")
    }
}
