import Foundation
import Testing
@testable import TablesEngine

@Suite("Recalculating what an edit reaches")
struct PartialRecalculationTests {
    private func at(_ name: String) -> CellAddress { CellAddress(a1: name)! }

    private func enter(_ text: String, _ name: String, in workbook: inout Workbook, sheet: Int = 0) {
        workbook.sheets[sheet][at(name)] = CellInputParser.cell(from: text, inheriting: .default)
    }

    private func workbook(_ entries: [String: String], second: [String: String] = [:]) -> Workbook {
        var first = Worksheet(name: "One")
        first.rowCount = 40
        first.columnCount = 12
        var other = Worksheet(name: "Two")
        other.rowCount = 40
        other.columnCount = 12
        var workbook = Workbook(sheets: [first, other])
        for (name, text) in entries { enter(text, name, in: &workbook) }
        for (name, text) in second { enter(text, name, in: &workbook, sheet: 1) }
        workbook.recalculate()
        return workbook
    }

    /// Recalculates, and checks the result against working everything out afresh.
    private func settle(_ workbook: inout Workbook, partially: Bool = true) {
        var whole = workbook
        whole.calculationMemo = CalculationMemoBox()
        whole.recalculate()
        let before = workbook.calculationMemo.memo.partialPasses
        workbook.recalculate()
        #expect(workbook == whole)
        #expect((workbook.calculationMemo.memo.partialPasses > before) == partially)
    }

    @Test("An edit reaches the formulas that read it, however far down the chain")
    func chains() {
        var book = workbook(["A1": "1", "B1": "=A1*2", "C1": "=B1+1", "D1": "=SUM(A1:C1)", "E1": "=D1&\"!\"", "A5": "7", "B5": "=A5"])
        enter("10", "A1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("E1")].value == .text("51!"))
        #expect(book.sheets[0][at("B5")].value == .number(7))
    }

    @Test("A range picks up a cell typed into it and one cleared from it")
    func ranges() {
        var book = workbook(["A1": "1", "A2": "2", "C1": "=SUM(A1:A10)", "C2": "=COUNTA(A:A)", "C3": "=C1+C2"])
        enter("5", "A7", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("C3")].value == .number(11))
        book.sheets[0].cells[at("A1")] = nil
        settle(&book)
        #expect(book.sheets[0][at("C3")].value == .number(9))
    }

    @Test("An edit on one sheet reaches formulas on another")
    func acrossSheets() {
        var book = workbook(["A1": "3"], second: ["A1": "=One!A1*2", "A2": "=SUM(One!A1:B2)+A1"])
        enter("4", "A1", in: &book)
        settle(&book)
        #expect(book.sheets[1][at("A2")].value == .number(12))
    }

    @Test("A formula typed, rewritten or removed is read afresh")
    func rewrittenFormulas() {
        var book = workbook(["A1": "1", "A2": "2", "B1": "=A1", "C1": "=B1+1"])
        enter("=A2*10", "B1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("C1")].value == .number(21))
        enter("5", "A1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("C1")].value == .number(21))
        enter("=C1+A1", "D4", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("D4")].value == .number(26))
        enter("9", "B1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("D4")].value == .number(15))
    }

    @Test("Volatile and indirect formulas are worked out every time, with what reads them")
    func volatile() {
        var book = workbook([
            "A1": "1", "A2": "2", "B1": "=INDIRECT(\"A\"&A1)", "C1": "=B1*2", "D1": "=OFFSET(A1,1,0)", "E1": "=SUBTOTAL(9,A1:A2)",
        ])
        enter("20", "A2", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("D1")].value == .number(20))
        #expect(book.sheets[0][at("E1")].value == .number(21))
        enter("2", "A1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("C1")].value == .number(40))
        book.sheets[0].hiddenRows.insert(1)
        enter("=SUBTOTAL(109,A1:A2)", "E1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("E1")].value == .number(2))
    }

    @Test("A table named alone is followed to its rows")
    func bareTables() {
        var book = workbook(["A1": "Amount", "A2": "1", "A3": "2", "C1": "=SUM(Sales)"])
        book.tables = [TableDefinition(
            name: "Sales", sheetID: book.sheets[0].id,
            range: CellRange(start: at("A1"), end: at("A3")),
            headerRowCount: 1, totalsRowCount: 0, columns: ["Amount"])]
        book.calculationMemo = CalculationMemoBox()
        book.recalculate()
        #expect(book.sheets[0][at("C1")].value == .number(3))
        enter("10", "A3", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("C1")].value == .number(11))
    }

    @Test("A volatile function passed by name is worked out every time")
    func volatileByName() {
        var book = workbook(["A1": "B1", "B1": "1", "C1": "=SUM(MAP(A1:A1,INDIRECT))"])
        #expect(book.sheets[0][at("C1")].value == .number(1))
        enter("5", "B1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("C1")].value == .number(5))
    }

    @Test("Defined names and LET variables are followed to the cells behind them")
    func names() {
        var book = workbook(["A1": "2", "A2": "3"])
        book.definedNames.append(DefinedName(name: "Rate", formula: "One!$A$1", scope: nil))
        book.definedNames.append(DefinedName(name: "Twice", formula: "LAMBDA(x,x*Rate)", scope: nil))
        enter("=Rate*10", "B1", in: &book)
        enter("=LET(Rate,A2,Rate+1)", "B2", in: &book)
        enter("=Twice(A2)", "B3", in: &book)
        enter("=LET(Rate,Rate*2,Rate+1)", "B4", in: &book)
        settle(&book, partially: false)
        enter("5", "A1", in: &book)
        settle(&book)
        #expect(book.sheets[0][at("B4")].value == .number(11))
        #expect(book.sheets[0][at("B1")].value == .number(50))
        #expect(book.sheets[0][at("B2")].value == .number(4))
        #expect(book.sheets[0][at("B3")].value == .number(15))
    }

    @Test("A stale result put back by hand is worked out again")
    func staleResults() {
        var book = workbook(["A1": "1", "B1": "=A1+1", "C1": "=B1+1"])
        let earlier = book
        enter("10", "A1", in: &book)
        settle(&book)
        book.sheets[0].cells[at("B1")] = earlier.sheets[0].cells[at("B1")]
        settle(&book)
        #expect(book.sheets[0][at("C1")].value == .number(12))
        var undone = earlier
        settle(&undone)
        #expect(undone.sheets[0][at("C1")].value == .number(3))
    }

    @Test("A circular reference, an array or a change of structure falls back to everything")
    func fallsBack() {
        var book = workbook(["A1": "1", "B1": "=A1+1"])
        enter("=C1", "D1", in: &book)
        enter("=D1", "C1", in: &book)
        settle(&book, partially: false)
        #expect(book.sheets[0][at("C1")].value == .error(.circularReference))
        enter("", "C1", in: &book)
        settle(&book)
        enter("=SEQUENCE(3)", "F1", in: &book)
        settle(&book, partially: false)
        #expect(book.sheets[0][at("F3")].value == .number(3))
        enter("4", "A1", in: &book)
        settle(&book, partially: false)
        book.sheets[0].cells[at("F1")] = nil
        settle(&book, partially: false)
        settle(&book)
        book.sheets[1].name = "Other"
        settle(&book, partially: false)
        book.sheets[0].rowCount = 60
        settle(&book, partially: false)
    }

    @Test("A long run of mixed edits always lands where a whole recalculation does")
    func mixedEdits() {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        let columns = ["A", "B", "C", "D", "E", "F"]
        // Formulas sit below the figures and read only rows above their own, so none is circular.
        func cell(above row: Int = 7) -> String { "\(columns[next(6)])\(next(row - 1) + 1)" }
        func formula(_ row: Int) -> String {
            switch next(9) {
            case 0: return "=\(cell(above: row))+\(cell(above: row))"
            case 1: return "=SUM(\(cell(above: row)):\(cell(above: row)))"
            case 2: return "=IF(\(cell(above: row))>5,\(cell(above: row)),\(cell(above: row))*2)"
            case 3: return "=Two!\(cell(above: row))+1"
            case 4: return "=AVERAGE(Two!A1:C6)"
            case 5: return "=IFERROR(VLOOKUP(\(cell(above: row)),A1:C6,2,FALSE),0)"
            case 6: return "=COUNTIF(A1:A6,\">\"&\(cell(above: row)))"
            case 7: return "=MAX(One!\(cell(above: row)):\(cell(above: row)),\(next(9)))"
            default: return "=INDEX(A1:F6,\(next(6) + 1),\(next(6) + 1))"
            }
        }
        func edit(_ book: inout Workbook) {
            let sheet = next(2)
            let row = next(12) + 1
            let name = "\(columns[next(6)])\(row)"
            if next(6) == 0 {
                book.sheets[sheet].cells[at(name)] = nil
            } else if row > 6, next(4) > 0 {
                enter(formula(row), name, in: &book, sheet: sheet)
            } else {
                enter("\(next(20))", name, in: &book, sheet: sheet)
            }
        }
        var book = workbook([:])
        for _ in 0..<80 { edit(&book) }
        book.recalculate()
        var partial = 0
        for _ in 0..<250 {
            edit(&book)
            var whole = book
            whole.calculationMemo = CalculationMemoBox()
            whole.recalculate()
            let before = book.calculationMemo.memo.partialPasses
            book.recalculate()
            partial += book.calculationMemo.memo.partialPasses - before
            #expect(book == whole)
        }
        #expect(partial == 250)
    }
}
