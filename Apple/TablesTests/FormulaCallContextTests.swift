import Foundation
import Testing
@testable import TablesEngine

@Suite("The function call a formula's caret is inside")
struct FormulaCallContextTests {
    private func call(_ text: String, caret: Int? = nil) -> FormulaCallContext.Call? {
        FormulaCallContext.call(in: text, caret: caret)
    }

    @Test("The innermost call and its argument are found")
    func innermost() {
        #expect(call("=SUM(") == .init(name: "SUM", argument: 0))
        #expect(call("=if(A1>2, sum(B1,B2,") == .init(name: "SUM", argument: 2))
        #expect(call("=IF(A1>2, SUM(B1,B2), ") == .init(name: "IF", argument: 2))
        #expect(call("=IF(A1>2, SUM(B1,B2), 3)", caret: 6) == .init(name: "IF", argument: 0))
    }

    @Test("Commas in text, sheet names, array constants and grouping brackets are not arguments")
    func notArguments() {
        #expect(call("=LEFT(\"a,b\", ") == .init(name: "LEFT", argument: 1))
        #expect(call("=SUM('Q1, Q2'!A1, ") == .init(name: "SUM", argument: 1))
        #expect(call("=SUM({1,2,3}, ") == .init(name: "SUM", argument: 1))
        #expect(call("=SUM((A1+B1)*2, (") == .init(name: "SUM", argument: 1))
        #expect(call("=SUM(Table1[[#Headers],[Col1]], ") == .init(name: "SUM", argument: 1))
        #expect(call("=SUM(Table1[[#Headers],[Col1]], A1", caret: 22) == .init(name: "SUM", argument: 0))
        #expect(call("=SUM(Table1[[a'],b],[c]], A1, ") == .init(name: "SUM", argument: 2))
    }

    @Test("Outside a call, or outside a formula, there is none")
    func none() {
        #expect(call("=A1+") == nil)
        #expect(call("=SUM(A1)") == nil)
        #expect(call("SUM(") == nil)
        #expect(call("") == nil)
    }

    @Test("A syntax is cut around the argument being written")
    func syntax() {
        let second = FormulaCallContext.parts(ofSyntax: "IF(logical_test, [value_if_true], [value_if_false])", argument: 1)
        #expect(second.before == "IF(logical_test, ")
        #expect(second.current == "[value_if_true]")
        #expect(second.after == ", [value_if_false])")
        let repeated = FormulaCallContext.parts(ofSyntax: "SUM(number1, [number2], ...)", argument: 7)
        #expect(repeated.current == "[number2], ...")
        #expect(repeated.before == "SUM(number1, " && repeated.after == ")")
        let past = FormulaCallContext.parts(ofSyntax: "ABS(number)", argument: 3)
        #expect(past.before == "ABS(number)" && past.current.isEmpty)
        #expect(FormulaCallContext.parts(ofSyntax: "NOW()", argument: 0).current.isEmpty)
    }
}
