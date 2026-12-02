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
        #expect(text(1500, "[>=1000]#,##0,\"K\";0") == "2K")
        #expect(text(999, "[>=1000]#,##0,\"K\";0") == "999")
        #expect(text(50, "[<=100]0.0;[>100]0") == "50.0")
        #expect(text(150, "[<=100]0.0;[>100]0") == "150")
        #expect(text(-5, "0;(0)") == "(5)")
        #expect(text(-5, "0") == "-5")
    }

    @Test("Trailing commas scale by a thousand each")
    func scaling() {
        #expect(text(1_234_567, "#,##0,") == "1,235")
        #expect(text(1_234_567, "0.0,,") == "1.2")
        #expect(text(1_234_567, "#,##0") == "1,234,567")
    }

    @Test("Currency tags show their symbol, locale tags show nothing")
    func tags() {
        #expect(text(1234, "[$€-407] #,##0") == "€ 1,234")
        #expect(text(1234, "#,##0 [$¥-411]") == "1,234 ¥")
    }

    @Test("Fractions")
    func fractions() {
        #expect(text(1.5, "# ?/?") == "1 1/2")
        #expect(text(0.75, "# ?/?") == "3/4")
        #expect(text(3.14159, "# ??/??") == "3 14/99")
        #expect(text(0.3, "?/8") == "2/8")
        #expect(text(-2.25, "# ?/?") == "-2 1/4")
    }

    @Test("General in a section is not taken for an era")
    func generalSection() {
        #expect(text(-3, "General;(General)") == "(3)")
    }
}
