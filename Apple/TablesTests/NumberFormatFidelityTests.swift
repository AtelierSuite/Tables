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
        #expect(text(serial(2024, 1, 15), "[$-409]mmmm d, yyyy") == "January 15, 2024")
        #expect(text(serial(2024, 1, 15), "[$-F800]") == "Monday, January 15, 2024")
    }

    @Test("Elapsed time counts past a day")
    func elapsed() {
        #expect(text(25.5 / 24, "[h]:mm:ss") == "25:30:00")
        #expect(text(1.5 / 24, "[mm]:ss") == "90:00")
        #expect(text(30.0 / 86_400, "[ss]") == "30")
    }

    @Test("Fractions")
    func fractions() {
        #expect(text(1.5, "# ?/?") == "1 1/2")
        #expect(text(0.75, "# ?/?") == "3/4")
        #expect(text(3.14159, "# ??/??") == "3 14/99")
        #expect(text(0.3, "?/8") == "2/8")
        #expect(text(-2.25, "# ?/?") == "-2 1/4")
    }

    @Test("Fractions of a second")
    func subseconds() {
        let noonAndABit = (12 * 3600 + 1.25) / 86_400
        #expect(text(noonAndABit, "hh:mm:ss.000") == "12:00:01.250")
        #expect(text(noonAndABit, "mm:ss.0") == "00:01.2")
    }

    @Test("Numbers too large for an Int")
    func hugeNumbers() {
        #expect(text(1e20, "# ?/?") == "100000000000000000000")
        #expect(text(-1e20, "?/8") == "-100000000000000000000/1")
        #expect(text(1e18, "[h]:mm").hasPrefix("24000000000000000000:"))
        #expect(text(-1e300, "[ss]").count > 300)
        #expect(text(1.7e308, "ss.000") == "00.000")
        #expect(text(1.3, "ss.00000000000000000000").count == 23)
    }

    @Test("Japanese eras")
    func eras() {
        #expect(text(serial(2024, 1, 15), "ggge\"年\"m\"月\"d\"日\"") == "令和6年1月15日")
        #expect(text(serial(1990, 5, 1), "[$-411]gge\"年\"") == "平2年")
        #expect(text(serial(2019, 4, 30), "ge.m.d") == "H31.4.30")
        #expect(text(serial(2019, 5, 1), "ge.m.d") == "R1.5.1")
        #expect(text(serial(2024, 1, 15), "[$-411]ee/mm/dd") == "06/01/15")
    }

    @Test("General in a section is not taken for an era")
    func generalSection() {
        #expect(!CellFormatter.isDateFormat("General;-General"))
        #expect(text(-3, "General;(General)") == "(3)")
    }
}
