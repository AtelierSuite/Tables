import Foundation
import Testing
@testable import TablesEngine

@Suite("AutoComplete and Flash Fill")
struct FlashFillTests {
    private func sheet(_ entries: [String: String]) -> Worksheet {
        var sheet = Worksheet(name: "Sheet1")
        for (reference, input) in entries {
            sheet[CellAddress(a1: reference)!] = CellInputParser.cell(from: input, inheriting: .default)
        }
        return sheet
    }

    private func text(_ reference: String, in sheet: Worksheet) -> String {
        CellFormatter.displayText(for: sheet[CellAddress(a1: reference)!])
    }

    @Test("Typing the start of the one matching entry in the column offers the rest of it")
    func completes() {
        let sheet = sheet(["A1": "Osaka", "A2": "Tokyo", "A3": "Kyoto", "A5": "Nagoya", "B1": "Tottori"])
        let cell = CellAddress(a1: "A4")!
        #expect(sheet.completionSuffix(for: "to", at: cell) == "kyo")
        #expect(sheet.completionSuffix(for: "O", at: cell) == "saka")
        #expect(sheet.completionSuffix(for: "Na", at: cell) == "goya")
        #expect(sheet.completionSuffix(for: "x", at: cell) == nil)
        #expect(sheet.completionSuffix(for: "Tokyo", at: cell) == nil)
        #expect(sheet.completionSuffix(for: "=T", at: cell) == nil)
        #expect(sheet.completionSuffix(for: "12", at: cell) == nil)
    }

    @Test("Two entries that start the same way offer nothing until the typing tells them apart")
    func ambiguous() {
        let sheet = sheet(["A1": "Tokyo", "A2": "Toyama", "A3": "tokyo"])
        let cell = CellAddress(a1: "A4")!
        #expect(sheet.completionSuffix(for: "To", at: cell) == nil)
        #expect(sheet.completionSuffix(for: "Tok", at: cell) == "yo")
        #expect(sheet.completionSuffix(for: "Toy", at: cell) == "ama")
    }

    @Test("Entries past a gap in the column are not offered")
    func stopsAtGaps() {
        let sheet = sheet(["A1": "Osaka", "A3": "Tokyo"])
        #expect(sheet.completionSuffix(for: "O", at: CellAddress(a1: "A4")!) == nil)
        #expect(sheet.completionSuffix(for: "T", at: CellAddress(a1: "A4")!) == "okyo")
    }

    @Test("Flash Fill takes the first name from one example")
    func splitsNames() {
        var sheet = sheet([
            "A1": "Mori Aiko", "B1": "Mori",
            "A2": "Sato Ken", "A3": "Endo Yui Mei",
        ])
        let filled = sheet.flashFill(column: 1, in: CellRange(a1Range: "A1:B3")!, hasHeader: false)
        #expect(filled == 2)
        #expect(text("B2", in: sheet) == "Sato")
        #expect(text("B3", in: sheet) == "Endo")
    }

    @Test("Flash Fill takes the last word when a second example shows it is the last, not the second")
    func lastWord() {
        var sheet = sheet([
            "A1": "Mori Aiko", "B1": "Aiko",
            "A2": "Endo Yui Mei", "B2": "Mei",
            "A3": "Sato Ken Ichi Ro",
        ])
        #expect(sheet.flashFill(column: 1, in: CellRange(a1Range: "A1:B3")!, hasHeader: false) == 1)
        #expect(text("B3", in: sheet) == "Ro")
    }

    @Test("Flash Fill joins fields with fixed text between, under a header")
    func joins() {
        var sheet = sheet([
            "A1": "First", "B1": "Last", "C1": "Mail",
            "A2": "Aiko", "B2": "Mori", "C2": "aiko.mori@example.com",
            "A3": "Ken", "B3": "Sato",
            "A4": "Yui", "B4": "Endo",
        ])
        #expect(sheet.flashFill(column: 2, in: CellRange(a1Range: "A1:C4")!, hasHeader: true) == 2)
        #expect(text("C3", in: sheet) == "ken.sato@example.com")
        #expect(text("C4", in: sheet) == "yui.endo@example.com")
    }

    @Test("Flash Fill reformats: initials, capitals and digits regrouped")
    func reformats() {
        var initials = sheet(["A1": "aiko mori", "B1": "A. Mori", "A2": "ken sato"])
        #expect(initials.flashFill(column: 1, in: CellRange(a1Range: "A1:B2")!, hasHeader: false) == 1)
        #expect(text("B2", in: initials) == "K. Sato")

        var phones = sheet(["A1": "'0312345678", "B1": "03-1234-5678", "A2": "'0698765432"])
        #expect(phones.flashFill(column: 1, in: CellRange(a1Range: "A1:B2")!, hasHeader: false) == 1)
        #expect(text("B2", in: phones) == "06-9876-5432")
    }

    @Test("Flash Fill does nothing without an example, or when the examples follow no pattern")
    func noPattern() {
        var empty = sheet(["A1": "Mori Aiko", "A2": "Sato Ken"])
        #expect(empty.flashFill(column: 1, in: CellRange(a1Range: "A1:B2")!, hasHeader: false) == nil)

        var unrelated = sheet(["A1": "Mori", "B1": "zzz", "A2": "Sato", "B2": "qqq", "A3": "Endo"])
        #expect(unrelated.flashFill(column: 1, in: CellRange(a1Range: "A1:B3")!, hasHeader: false) == nil)
        #expect(text("B3", in: unrelated) == "")
    }
}
