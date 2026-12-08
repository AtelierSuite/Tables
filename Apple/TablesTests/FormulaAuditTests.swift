import Foundation
import Testing
@testable import TablesEngine

@Suite("Formula auditing")
struct FormulaAuditTests {
    private func at(_ reference: String) -> CellAddress { CellAddress(a1: reference)! }

    private func workbook(_ entries: [String: String]) -> Workbook {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in entries {
            sheet[at(reference)] = CellInputParser.cell(from: input, inheriting: .default)
        }
        var workbook = Workbook(sheets: [sheet, Worksheet(name: "Other")])
        workbook.recalculate()
        return workbook
    }

    @Test("Precedents are the cells a formula reads on its own sheet, each once")
    func precedents() {
        let sheet = workbook(["A1": "1", "B1": "2", "C1": "=A1+SUM(A1:B1)+Other!D4+Sheet1!B1"]).sheets[0]
        #expect(sheet.precedents(of: at("C1")) == [CellRange(at("A1")), CellRange(start: at("A1"), end: at("B1")), CellRange(at("B1"))])
        #expect(sheet.precedents(of: at("A1")).isEmpty)
    }

    @Test("Dependents are the formulas that read a cell, alone or inside a range")
    func dependents() {
        let sheet = workbook(["A1": "1", "B1": "=A1*2", "B2": "=SUM(A1:A3)", "B3": "=A2", "C1": "=B1+1"]).sheets[0]
        #expect(sheet.dependents(of: at("A1")) == [at("B1"), at("B2")])
        #expect(sheet.dependents(of: at("B1")) == [at("C1")])
        #expect(sheet.dependents(of: at("C1")).isEmpty)
    }

    @Test("A number kept as text is found and turned back into a number")
    func numberStoredAsText() {
        var sheet = workbook(["A1": "'42", "A2": "text", "A3": "7"]).sheets[0]
        #expect(sheet.formulaProblems(in: CellRange(start: at("A1"), end: at("A3")))
            == [FormulaProblem(address: at("A1"), kind: .numberStoredAsText)])
        let fixed1 = sheet.fix(FormulaProblem(address: at("A1"), kind: .numberStoredAsText))
        #expect(fixed1)
        #expect(sheet[at("A1")].value == .number(42))
        #expect(sheet.problem(at: at("A1")) == nil)
    }

    @Test("A formula unlike the ones on both sides of it is found and made to match")
    func inconsistentFormula() {
        var sheet = workbook([
            "A1": "1", "B1": "2", "C1": "3", "A2": "4", "B2": "5", "C2": "6",
            "A3": "=A1+A2", "B3": "=B1*B2", "C3": "=C1+C2",
        ]).sheets[0]
        #expect(sheet.problem(at: at("B3")) == .inconsistentFormula)
        #expect(sheet.problem(at: at("A3")) == nil)
        let fixed2 = sheet.fix(FormulaProblem(address: at("B3"), kind: .inconsistentFormula))
        #expect(fixed2)
        #expect(sheet[at("B3")].formula == "B1+B2")
        #expect(sheet.problem(at: at("B3")) == nil)
    }

    @Test("A total that leaves out the numbers next to its range is found and widened")
    func omitsAdjacentCells() {
        var sheet = workbook(["A1": "1", "A2": "2", "A3": "3", "A4": "=SUM(A2:A3)", "C1": "5", "D1": "6", "E1": "=SUM(D1:D1)"]).sheets[0]
        #expect(sheet.problem(at: at("A4")) == .omitsAdjacentCells)
        let fixed3 = sheet.fix(FormulaProblem(address: at("A4"), kind: .omitsAdjacentCells))
        #expect(fixed3)
        #expect(sheet[at("A4")].formula == "SUM(A1:A3)")
        #expect(sheet.problem(at: at("A4")) == nil)
        #expect(sheet.problem(at: at("E1")) == .omitsAdjacentCells)
        let fixed4 = sheet.fix(FormulaProblem(address: at("E1"), kind: .numberStoredAsText))
        #expect(!fixed4)
    }

    @Test("A formula is worked out a piece at a time, innermost first")
    func steps() throws {
        let book = workbook(["A1": "2", "A2": "3", "A3": "4", "B1": "=IF(A1+A2>4,SUM(A1:A3)*2,\"low\")"])
        let steps = try #require(FormulaSteps.steps(for: "=IF(A1+A2>4,SUM(A1:A3)*2,\"low\")", in: book, sheetIndex: 0, at: at("B1")))
        #expect(steps == [
            "=IF(A1+A2>4,SUM(A1:A3)*2,\"low\")",
            "=IF(2+A2>4,SUM(A1:A3)*2,\"low\")",
            "=IF(2+3>4,SUM(A1:A3)*2,\"low\")",
            "=IF(5>4,SUM(A1:A3)*2,\"low\")",
            "=IF(TRUE,SUM(A1:A3)*2,\"low\")",
            "=IF(TRUE,9*2,\"low\")",
            "=IF(TRUE,18,\"low\")",
            "18",
        ])
    }

    @Test("Steps keep brackets where they matter, leave blank cells and asked-about cells alone, and end in errors")
    func stepEdges() throws {
        let book = workbook(["A1": "2", "A2": "0"])
        #expect(FormulaSteps.steps(for: "=(A1+1)*A1", in: book, sheetIndex: 0, at: at("C1"))
            == ["=(A1+1)*A1", "=(2+1)*A1", "=3*A1", "=3*2", "6"])
        #expect(FormulaSteps.steps(for: "=ROW(A2)+B9", in: book, sheetIndex: 0, at: at("C1")) == ["=ROW(A2)+B9", "=2+B9", "2"])
        #expect(FormulaSteps.steps(for: "=A1/A2", in: book, sheetIndex: 0, at: at("C1")) == ["=A1/A2", "=2/A2", "=2/0", "#DIV/0!"])
        #expect(FormulaSteps.steps(for: "=LET(x,A1,x*2)", in: book, sheetIndex: 0, at: at("C1")) == ["=LET(x,A1,x*2)", "4"])
        #expect(FormulaSteps.steps(for: "=1+", in: book, sheetIndex: 0, at: at("C1")) == nil)
        #expect(FormulaSteps.steps(for: "=5", in: book, sheetIndex: 0, at: at("C1")) == ["=5"])
    }

    @Test("A formula that comes to a blank cell ends in 0")
    func blankResult() {
        let book = workbook(["A1": "2"])
        #expect(FormulaSteps.steps(for: "=B9", in: book, sheetIndex: 0, at: at("C1")) == ["=B9", "0"])
        #expect(FormulaSteps.steps(for: "=IF(A1>1,B9,1)", in: book, sheetIndex: 0, at: at("C1"))
            == ["=IF(A1>1,B9,1)", "=IF(2>1,B9,1)", "=IF(TRUE,B9,1)", "0"])
    }

    @Test("A span of sheets with an apostrophe in a name is still worked out")
    func quotedSheetSpan() throws {
        var first = Worksheet(name: "Ann's")
        first[at("A1")] = Cell(value: .number(1))
        var last = Worksheet(name: "Bob's")
        last[at("A1")] = Cell(value: .number(2))
        var book = Workbook(sheets: [first, last, Worksheet(name: "Total")])
        book.recalculate()
        let steps = try #require(FormulaSteps.steps(for: "=SUM('Ann''s:Bob''s'!A1)+1", in: book, sheetIndex: 2, at: at("A1")))
        #expect(steps == ["=SUM('Ann''s:Bob''s'!A1)+1", "=3+1", "4"])
    }
}
