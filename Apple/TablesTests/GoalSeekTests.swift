import Foundation
import Testing
@testable import Tables
@testable import TablesEngine

/// Goal Seek: changing one input until a formula comes to a wanted value.
@Suite("Goal Seek")
struct GoalSeekTests {
    private func address(_ text: String) -> CellAddress { CellAddress(a1: text)! }

    private func workbook(_ entries: [String: String]) -> Workbook {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in entries {
            sheet[address(reference)] = CellInputParser.cell(from: input, inheriting: .default)
        }
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        return workbook
    }

    private func number(_ reference: String, in workbook: Workbook) -> Double {
        if case .number(let value) = workbook.sheets[0][address(reference)].value { return value }
        return .nan
    }

    @Test("A straight line is solved exactly")
    func linear() throws {
        var book = workbook(["A1": "1", "B1": "=A1*3+6"])
        let result = try book.goalSeek(formula: address("B1"), target: 30, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
        #expect(abs(result.input - 8) < 1e-9)
        #expect(abs(number("A1", in: book) - 8) < 1e-9)
        #expect(abs(number("B1", in: book) - 30) < 1e-9)
    }

    @Test("A loan's rate is found from its payment")
    func loanRate() throws {
        // 100,000 over 180 months at 500 a month: what yearly rate?
        var book = workbook(["A1": "0.05", "A2": "180", "A3": "100000", "B1": "=PMT(A1/12,A2,-A3)"])
        let result = try book.goalSeek(formula: address("B1"), target: 900, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
        let rate = result.input / 12
        let payment = 100_000 * rate / (1 - pow(1 + rate, -180))
        #expect(abs(payment - 900) < 1e-4)
    }

    @Test("A formula already at the target is found where it stands")
    func alreadyThere() throws {
        var book = workbook(["A1": "5", "B1": "=A1*2"])
        let result = try book.goalSeek(formula: address("B1"), target: 10, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
        #expect(result.input == 5)
    }

    @Test("An answer behind the input is found when the formula has no value ahead")
    func behind() throws {
        var book = workbook(["A1": "1", "B1": "=SQRT(1-A1)"])
        let result = try book.goalSeek(formula: address("B1"), target: 3, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
        #expect(abs(result.input + 8) < 1e-5)
    }

    @Test("A guess where the formula has no value is walked back to where it has one")
    func undefinedGuess() throws {
        var book = workbook(["A1": "1", "B1": "=LN(A1)"])
        let result = try book.goalSeek(formula: address("B1"), target: -5, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
        #expect(abs(result.input - 0.006737946999085467) < 1e-8)
    }

    @Test("A very shallow slope still gets there")
    func shallow() throws {
        var book = workbook(["A1": "1", "B1": "=A1*0.00000001"])
        let result = try book.goalSeek(formula: address("B1"), target: 100_000, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
    }

    @Test("A curve is followed to the nearer root")
    func quadratic() throws {
        var book = workbook(["A1": "1", "B1": "=A1^2"])
        let result = try book.goalSeek(formula: address("B1"), target: 2, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
        #expect(abs(result.input - 2.0.squareRoot()) < 1e-6)
    }

    @Test("An empty input starts from zero, through cells in between")
    func emptyInputAndChain() throws {
        var book = workbook(["B1": "=A1+10", "C1": "=B1*B1", "D1": "=C1-B1"])
        let result = try book.goalSeek(formula: address("D1"), target: 210, changing: address("A1"), onSheetAt: 0)
        #expect(result.isFound)
        // B(B-1) = 210 at B = 15, the root on the side it started from.
        #expect(abs(result.input - 5) < 1e-6)
    }

    @Test("A value the formula never reaches leaves the closest input and says so")
    func unreachable() throws {
        var book = workbook(["A1": "3", "B1": "=A1^2+1"])
        let result = try book.goalSeek(formula: address("B1"), target: 0, changing: address("A1"), onSheetAt: 0)
        #expect(!result.isFound)
        #expect(result.value >= 1)
        #expect(number("B1", in: book) == result.value)
    }

    @Test("Cells that cannot take part are turned away")
    func failures() {
        var book = workbook(["A1": "1", "A2": "=A1", "A3": "text", "B1": "=A1*2", "B2": "5", "B3": "=7"])
        #expect(throws: GoalSeekFailure.notAFormula) {
            try book.goalSeek(formula: address("B2"), target: 1, changing: address("A1"), onSheetAt: 0)
        }
        #expect(throws: GoalSeekFailure.notAnInput) {
            try book.goalSeek(formula: address("B1"), target: 1, changing: address("A2"), onSheetAt: 0)
        }
        #expect(throws: GoalSeekFailure.notAnInput) {
            try book.goalSeek(formula: address("B1"), target: 1, changing: address("A3"), onSheetAt: 0)
        }
        #expect(throws: GoalSeekFailure.noEffect) {
            try book.goalSeek(formula: address("B3"), target: 1, changing: address("A1"), onSheetAt: 0)
        }
        book.sheets[0][address("D1")] = CellInputParser.cell(from: "=SEQUENCE(2)", inheriting: .default)
        book.sheets[0][address("E1")] = CellInputParser.cell(from: "=D2*2", inheriting: .default)
        book.recalculate()
        #expect(book.sheets[0][address("D2")].isSpilled)
        #expect(throws: GoalSeekFailure.notAnInput) {
            try book.goalSeek(formula: address("E1"), target: 10, changing: address("D2"), onSheetAt: 0)
        }
        #expect(number("A1", in: book) == 1)
    }

    @MainActor
    @Test("The panel's text is read, sought and answered in words")
    func panel() {
        var book = workbook(["A1": "1", "B1": "=A1*3+6"])
        let state = EditorState()
        state.activeSheetID = book.sheets[0].id
        state.selection = CellRange(address("B1"))
        #expect(state.goalSeekDefaults(in: book) == ("B1", ""))
        state.selection = CellRange(address("A1"))
        #expect(state.goalSeekDefaults(in: book) == ("", "A1"))

        let found = state.goalSeek(setting: " $b$1", to: "30", changing: "a1", in: &book)
        #expect(found.isFound)
        #expect(found.message.contains("A1") && found.message.contains("8"))
        #expect(!state.goalSeek(setting: "B1", to: "abc", changing: "A1", in: &book).isFound)
        #expect(!state.goalSeek(setting: "A1", to: "1", changing: "B1", in: &book).isFound)
        #expect(!state.goalSeek(setting: "B1", to: "1", changing: "ZZ999", in: &book).isFound)
        #expect(abs(number("A1", in: book) - 8) < 1e-9)
    }
}
