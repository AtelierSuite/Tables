import Foundation
import UIKit
import Testing
@testable import Tables
@testable import TablesEngine
@testable import TablesMacros

@Suite("Numbers saving")
struct NumbersWriterTests {
    @Test("Renaming a Numbers table updates only pivots bound to its ID")
    func renamePivotSource() throws {
        let sales = Worksheet(name: "Sales"), metrics = Worksheet(name: "Metrics")
        var input = Workbook(sheets: [sales, metrics])
        _ = input.placeSheet(metrics.id, onCanvasWith: sales.id)
        let data = try NumbersWriter.exportWorkbook(input)
        let (imported, source) = try NumbersReader.document(from: data)
        let id = try #require(imported.canvases.first?.tables.first?.sheetID)
        let table = try #require(source.tables[id])
        let uuid = try #require(table.uuid)
        let path = try #require(source.archive[table.modelIdentifier]?.path)
        var entries = source.entries
        let index = try #require(entries.firstIndex { $0.path == path })
        var uid = ProtobufMessage(), pivot = ProtobufMessage()
        uid.set(1, uint: uuid.lower)
        uid.set(2, uint: uuid.upper)
        pivot.set(8, message: uid)
        pivot.set(12, bytes: Array("Sales".utf8))
        pivot.set(777, uint: 42)
        var other = pivot
        uid.set(1, uint: uuid.lower &+ 1)
        other.set(8, message: uid)
        entries[index].data = source.archive.data(for: path, changing: [:], adding: [
            (54_000_001, 6370, pivot), (54_000_002, 6370, other),
        ])
        var (book, original) = try NumbersReader.document(entries: entries, layout: .singleFile)
        book.canvases[0].tables[0].name = "Region"
        let (_, saved) = try NumbersReader.document(from: save(book, original))
        #expect(saved.archive[54_000_001]?.message.string(12) == "Region")
        #expect(saved.archive[54_000_001]?.message.uint(777) == 42)
        #expect(saved.archive[54_000_002]?.message.string(12) == "Sales")
    }

    @Test("Numbers chart caches follow source labels, recalculated values and clearing across sheets")
    func chartSourceEdits() throws {
        var sales = Worksheet(name: "Sales")
        let label = CellAddress(row: 0, column: 0), amount = CellAddress(row: 0, column: 1)
        let total = CellAddress(row: 0, column: 2)
        sales[label].value = .text("First")
        sales[amount].value = .number(5)
        sales[total] = Cell(value: .number(10), formula: "B1*2")
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [Worksheet(name: "Summary"), sales]))
        let (initial, source) = try NumbersReader.document(from: data)
        let sheetID = try #require(source.tables[initial.sheets[0].id]?.sheetIdentifier)
        let uuid = try #require(source.tables[initial.sheets[1].id]?.uuid)
        let sheet = try #require(source.archive[sheetID])
        var entries = source.entries
        let index = try #require(entries.firstIndex { $0.path == sheet.path })
        func reference(_ id: UInt64) -> ProtobufMessage {
            var ref = ProtobufMessage()
            ref.set(1, uint: id)
            return ref
        }
        func expression(_ column: Int) -> ProtobufMessage {
            var formula = ProtobufMessage(), nodes = ProtobufMessage(), wrapper = ProtobufMessage()
            wrapper.set(1, uint: 16)
            wrapper.set(2, uint: 175)
            wrapper.set(3, uint: 1)
            let cell = NumbersNodes.cell(column: column, row: 0, columnAbsolute: true, rowAbsolute: true, table: uuid)
            nodes.set(1, messages: [cell, wrapper])
            formula.set(1, message: nodes)
            return formula
        }
        var record = ProtobufMessage(), drawable = ProtobufMessage(), chart = ProtobufMessage()
        var grid = ProtobufMessage(), row = ProtobufMessage(), value = ProtobufMessage()
        var mediator = ProtobufMessage(), formulas = ProtobufMessage(), settings = ProtobufMessage()
        var page = sheet.message
        page.set(2, messages: page.messages(2) + [reference(54_000_001)])
        drawable.set(2, message: reference(sheetID))
        record.set(1, message: drawable)
        chart.set(1, uint: 1)
        chart.set(5, uint: 1)
        chart.set(8, message: reference(54_000_003))
        chart.set(10, message: reference(54_000_002))
        value.set(1, [.fixed64(Double(10).bitPattern)])
        row.set(1, message: value)
        grid.set(1, bytes: Array("First".utf8))
        grid.set(2, bytes: Array("Units".utf8))
        grid.set(3, message: row)
        grid.set(777, uint: 42)
        chart.set(7, message: grid)
        record.set(10000, message: chart)
        settings.set(10000, message: ProtobufMessage())
        formulas.set(1, message: expression(2))
        formulas.set(3, message: expression(0))
        formulas.set(5, uint: 1)
        mediator.set(3, message: formulas)
        entries[index].data = source.archive.data(for: sheet.path, changing: [sheetID: page], adding: [
            (54_000_001, 5021, record), (54_000_002, 5023, settings), (54_000_003, 5024, mediator),
        ])
        var (book, original) = try NumbersReader.document(entries: entries, layout: .singleFile)
        try #require(book.sheets[0].numbersCharts.count == 1)
        book.sheets[0].numbersCharts[0].altText = "Updated"
        book.sheets[1][amount].value = .number(7)
        book.sheets[1][label].value = .text("Second")
        book.recalculate()
        var (again, saved) = try NumbersReader.document(from: save(book, original))
        let result = try #require(saved.archive[54_000_001]?.message.message(10000)?.message(7))
        #expect(result.string(1) == "Second")
        #expect(result.string(2) == "Units")
        #expect(result.message(3)?.message(1)?.double(1) == 14)
        #expect(result.uint(777) == 42)
        #expect(again.sheets[0].numbersCharts.first?.altText == "Updated")
        #expect(saved.archive[54_000_003]?.message.encoded() == mediator.encoded())
        again.sheets[1][total] = Cell()
        let (_, cleared) = try NumbersReader.document(from: save(again, saved))
        let blank = try #require(cleared.archive[54_000_001]?.message.message(10000)?.message(7)?.message(3)?.message(1))
        #expect(blank.double(1) == nil)
    }

    @Test("Numbers chart edits retain unknown settings and protect locked charts")
    func nativeChartRoundTrip() throws {
        let data = try NumbersWriter.exportWorkbook(Workbook())
        let (_, source) = try NumbersReader.document(from: data)
        let sheetID = try #require(source.tables.values.first?.sheetIdentifier)
        let sheet = try #require(source.archive[sheetID])
        var entries = source.entries
        let index = try #require(entries.firstIndex { $0.path == sheet.path })
        func reference(_ id: UInt64) -> ProtobufMessage {
            var ref = ProtobufMessage()
            ref.set(1, uint: id)
            return ref
        }
        var page = sheet.message
        var additions: [(UInt64, Int, ProtobufMessage)] = []
        for id: UInt64 in [54_000_001, 54_000_003, 54_000_005] {
            var record = ProtobufMessage(), drawable = ProtobufMessage(), chart = ProtobufMessage()
            var settings = ProtobufMessage(), options = ProtobufMessage()
            drawable.set(2, message: reference(sheetID))
            drawable.set(5, bool: id == 54_000_003)
            drawable.set(7, bool: id == 54_000_005)
            var geometry = ProtobufMessage(), position = ProtobufMessage(), size = ProtobufMessage()
            position.set(1, float: 20)
            position.set(2, float: 30)
            size.set(1, float: 300)
            size.set(2, float: 150)
            geometry.set(1, message: position)
            geometry.set(2, message: size)
            geometry.set(4, float: 0.25)
            drawable.set(1, message: geometry)
            record.set(1, message: drawable)
            chart.set(1, uint: 1)
            chart.set(10, message: reference(id + 1))
            record.set(10000, message: chart)
            options.set(20, bool: true)
            options.set(21, bool: true)
            options.set(23, bytes: Array("Sales".utf8))
            options.set(777, uint: 42)
            settings.set(10000, message: options)
            additions += [(id, 5021, record), (id + 1, 5023, settings)]
            page.set(2, messages: page.messages(2) + [reference(id)])
        }
        entries[index].data = source.archive.data(for: sheet.path, changing: [sheetID: page], adding: additions)
        var (book, original) = try NumbersReader.document(entries: entries, layout: .singleFile)
        try #require(book.sheets[0].numbersCharts.count == 3)
        try #require(book.sheets[0].numbersCharts[0].frame?.width == 300)
        book.sheets[0].numbersCharts[0].frame?.x = 48.5
        book.sheets[0].numbersCharts[0].frame?.y = 17.25
        book.sheets[0].numbersCharts[0].frame?.width = 340
        book.sheets[0].numbersCharts[0].frame?.height = 170
        book.sheets[0].numbersCharts[2].frame?.x = 95
        var invalid = book
        invalid.sheets[0].numbersCharts[2].frame?.width = 600
        #expect(NumbersEditPolicy.violation(in: invalid, source: original) == .structure)
        invalid = book
        invalid.sheets[0].numbersCharts[0].frame?.height = 0
        #expect(NumbersEditPolicy.violation(in: invalid, source: original) == .structure)
        invalid = book
        invalid.sheets[0].numbersCharts[0].frame?.x = .infinity
        #expect(NumbersEditPolicy.violation(in: invalid, source: original) == .structure)
        #expect(book.sheets[0].numbersCharts[0].title == "Sales")
        book.sheets[0].numbersCharts[0].title = "売上"
        book.sheets[0].numbersCharts[0].showsLegend = false
        book.sheets[0].numbersCharts[0].altText = "Sales by month"
        let (again, saved) = try NumbersReader.document(from: save(book, original))
        #expect(again.sheets[0].numbersCharts == book.sheets[0].numbersCharts)
        #expect(saved.archive[54_000_002]?.message.message(10000)?.uint(777) == 42)
        #expect(saved.archive[54_000_001]?.message.message(1)?.message(1)?.float(4) == 0.25)
        book.sheets[0].numbersCharts[1].title = "Locked"
        #expect(NumbersEditPolicy.violation(in: book, source: original) == .structure)
    }

    @Test("Numbers pop-up menus survive export, selection, partial replacement and clearing")
    func menuRoundTrip() throws {
        let a = CellAddress(row: 0, column: 0), b = CellAddress(row: 1, column: 0)
        let c = CellAddress(row: 2, column: 0)
        var sheet = Worksheet(name: "Choices")
        sheet[a] = Cell(value: .text("東京"))
        sheet.dataValidations = [DataValidation(
            ranges: [CellRange(start: a, end: c)], kind: .list, formula1: DataValidation.listFormula(items: ["東京", "West", "100"]))]
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [sheet]))
        let (book, source) = try NumbersReader.document(from: data)
        #expect(source.allowsMenus(in: book.sheets[0].id))
        let rule = try #require(book.sheets[0].dataValidation(at: b))
        #expect(book.dataValidationItems(for: rule, at: b, sheetIndex: 0) == ["東京", "West", "100"])
        #expect(book.dataValidationFailure(entering: Cell(value: .text("East")), at: b, sheetIndex: 0) != nil)
        #expect(book.dataValidationFailure(entering: Cell(value: .number(100)), at: b, sheetIndex: 0) == nil)
        var edited = book
        edited.sheets[0][b].value = .number(100)
        edited.sheets[0].setDataValidation(nil, for: [CellRange(a)])
        let other = DataValidation(ranges: [], kind: .list, formula1: DataValidation.listFormula(items: ["North", "South"]))
        edited.sheets[0].setDataValidation(other, for: [CellRange(c)])
        let (again, next) = try NumbersReader.document(from: save(edited, source))
        #expect(again.sheets[0].dataValidation(at: a) == nil)
        #expect(again.sheets[0][a].value == .text("東京"))
        #expect(again.sheets[0][b].value == .number(100))
        #expect(again.sheets[0].dataValidation(at: b)?.literalItems == rule.literalItems)
        #expect(again.sheets[0].dataValidation(at: c)?.literalItems == other.literalItems)
        var moved = again
        moved.sheets[0].insertRows(1, at: 1)
        moved.sheets[0].insertColumns(1, at: 1)
        let (shifted, shiftedSource) = try NumbersReader.document(from: save(moved, next))
        #expect(shifted.sheets[0].dataValidation(at: c)?.literalItems == rule.literalItems)
        var deleted = shifted
        deleted.sheets[0].removeRows(2...2)
        let (remaining, _) = try NumbersReader.document(from: save(deleted, shiftedSource))
        #expect(remaining.sheets[0].dataValidation(at: c)?.literalItems == other.literalItems)
        var cleared = again
        cleared.sheets[0].dataValidations = []
        let (final, _) = try NumbersReader.document(from: save(cleared, next))
        #expect(final.sheets[0].dataValidations.isEmpty)
        #expect(final.sheets[0][b].value == .number(100))
        var invalid = again
        invalid.sheets[0].setDataValidation(DataValidation(ranges: [], kind: .list, formula1: "B1:B2"), for: [CellRange(c)])
        #expect(NumbersEditPolicy.violation(in: invalid, source: next) == .structure)
    }

    @Test("Numbers preserves threads on blank cells and removes deleted messages")
    func commentRoundTrip() throws {
        let a = CellAddress(row: 0, column: 0), b = CellAddress(row: 1, column: 1)
        let c = CellAddress(row: 2, column: 2)
        var sheet = Worksheet(name: "Feedback")
        sheet[a] = Cell(value: .number(7))
        sheet.comments[a] = .thread(author: "Ada", text: "Question")
        sheet.comments[b] = .note(author: "Lin", text: "Remove this")
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [sheet]))
        let (book, source) = try NumbersReader.document(from: data)
        #expect(source.allowsComments(in: book.sheets[0].id))
        #expect(book.sheets[0].comments[a] == sheet.comments[a])
        #expect(book.sheets[0].comments[b]?.kind == .thread)
        #expect(book.sheets[0].comments[b]?.text == "Remove this")
        var edited = book
        let reply = CellComment.Entry(author: "Lin", text: "答え", date: Date(timeIntervalSinceReferenceDate: 23.25))
        edited.sheets[0].comments[a]?.entries.append(reply)
        edited.sheets[0].comments[b] = nil
        edited.sheets[0].comments[c] = .thread(author: "Ada", text: "Blank cell")
        edited.sheets[0][a].value = .number(12)
        let updated = try save(edited, source)
        let (again, next) = try NumbersReader.document(from: updated)
        #expect(again.sheets[0].comments == edited.sheets[0].comments)
        #expect(again.sheets[0][a].value == .number(12))
        #expect(again.sheets[0][c].value.isEmpty)
        #expect(next.archive.identifiers(ofType: 212).count == 2)
        let messages = next.archive.identifiers(ofType: 3056)
        #expect(messages.count == 3)
        #expect(!messages.contains { next.archive[$0]?.message.string(1) == "Remove this" })
        let table = try #require(next.tables.values.first)
        let reference = try #require(next.archive[table.modelIdentifier]?.message.message(4)?.message(19))
        let list = try #require(next.archive[reference])
        #expect(list.message.messages(3).count == 2)
        var deleted = again
        deleted.sheets[0].comments.removeAll()
        let empty = try NumbersReader.document(from: save(deleted, next))
        #expect(empty.workbook.sheets[0].comments.isEmpty)
        #expect(empty.source.archive.identifiers(ofType: 3056).isEmpty)
        #expect(empty.workbook.sheets[0][a].value == .number(12))
    }

    @Test("Copied comment threads have independent identifiers")
    func copiedComments() throws {
        let first = CellAddress(row: 0, column: 0), second = CellAddress(row: 1, column: 0)
        var sheet = Worksheet(name: "Notes")
        sheet.comments[first] = .thread(author: "A", text: "Copy")
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [sheet]))
        let original = try NumbersReader.document(from: data)
        var copy = original.workbook
        copy.sheets[0].comments[second] = copy.sheets[0].comments[first]
        let saved = try NumbersReader.workbook(from: save(copy, original.source))
        let comments = saved.sheets[0].comments
        #expect(comments[first]?.entries.first?.id != comments[second]?.entries.first?.id)
        #expect(comments[second]?.text == "Copy")
    }

    @Test("Shared or incomplete comment records remain readable without allowing destructive edits")
    func guardedComments() throws {
        var sheet = Worksheet(name: "Feedback")
        let address = CellAddress(row: 1, column: 1)
        sheet.comments[address] = .thread(author: "A", text: "Keep")
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [sheet]))
        let original = try NumbersReader.document(from: data)
        let archive = original.source.archive
        let table = try #require(original.source.tables.values.first)
        let id = try #require(archive[table.modelIdentifier]?.message.message(4)?.message(19)?.uint(1))
        let list = try #require(archive[id])
        let item = try #require(list.message.messages(3).first)
        for count in [2, 0] {
            var changed = list.message, entry = item
            entry.set(2, uint: UInt64(count))
            changed.set(3, messages: [entry])
            var entries = original.source.entries
            let index = try #require(entries.firstIndex { $0.path == list.path })
            entries[index].data = archive.data(for: list.path, changing: [id: changed])
            let doc = try NumbersReader.document(entries: entries, layout: .singleFile)
            #expect(!doc.source.allowsComments(in: doc.workbook.sheets[0].id))
            #expect(doc.workbook.sheets[0].comments[address]?.text == "Keep")
            var copy = doc.workbook
            copy.sheets[0].comments[address] = nil
            #expect(NumbersEditPolicy.violation(in: copy, source: doc.source) == .structure)
            copy = doc.workbook
            copy.sheets[0][address] = Cell(value: .number(17))
            let saved = try NumbersReader.document(from: save(copy, doc.source))
            #expect(saved.workbook.sheets[0].comments[address]?.text == "Keep")
            #expect(saved.workbook.sheets[0][address].value == .number(17))
        }
    }

    @Test("Numbers moves threads with rows and rejects unrepresentable comment states")
    func moveComments() throws {
        var sheet = Worksheet(name: "Changes")
        let b = CellAddress(row: 3, column: 1), after = CellAddress(row: 4, column: 1)
        sheet.comments[b] = .thread(author: "A", text: "Follow")
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [sheet]))
        let (book, source) = try NumbersReader.document(from: data)
        var copy = book
        copy.sheets[0].comments[b]?.isResolved = true
        #expect(NumbersEditPolicy.violation(in: copy, source: source) == .structure)
        copy = book
        copy.sheets[0].insertRows(1, at: 2)
        copy.sheets[0].comments[after]?.entries.append(.init(author: "B", text: "Moved"))
        let moved = try NumbersReader.document(from: save(copy, source))
        #expect(moved.workbook.sheets[0].comments[after]?.entries.map(\.text) == ["Follow", "Moved"])
        #expect(moved.workbook.sheets[0].comments.count == 1)
        copy = moved.workbook
        copy.sheets[0].removeRows(4...4)
        let deleted = try NumbersReader.document(from: save(copy, moved.source))
        #expect(deleted.workbook.sheets[0].comments.isEmpty)
        #expect(deleted.source.archive.identifiers(ofType: 3056).isEmpty)
    }

    @Test("Sheet references follow quoted renames in Excel and Numbers")
    func renamedSheetReferences() throws {
        let a = CellAddress(row: 0, column: 0)
        let b = CellAddress(row: 0, column: 1)
        var sheet = Worksheet(name: "Source")
        sheet[a] = Cell(value: .number(12))
        var total = Worksheet(name: "Summary")
        total[a] = Cell(formula: "source!A1*2")
        total[b] = Cell(formula: #""Source!A1""#)
        let initial = Workbook(sheets: [sheet, total])
        let (book, source) = try NumbersReader.document(from: NumbersWriter.exportWorkbook(initial))
        var renamed = book
        renamed.renameSheet(renamed.sheets[0].id, to: "Jan's Budget")
        let result = NumbersEditPolicy.reconcile(renamed, from: book, source: source)
        #expect(result.violation == nil)
        var numbers = try NumbersReader.workbook(from: save(result.workbook, source))
        numbers.sheets[0][a].value = .number(15)
        numbers.recalculate()
        #expect(numbers.sheets[1][a].value == .number(30))
        #expect(numbers.sheets[1][b].value == .text("Source!A1"))

        var excel = initial
        excel.definedNames = [DefinedName(name: "Amount", formula: "Source!$A$1", scope: nil)]
        excel.renameSheet(sheet.id, to: "Jan's Budget")
        let reopened = try XLSXReader.workbook(from: XLSXWriter.data(from: excel))
        #expect(reopened.definedNames.first?.formula == "'Jan''s Budget'!$A$1")
        #expect(reopened.sheets[1][a].formula == "'Jan''s Budget'!A1*2")
        #expect(reopened.sheets[1][a].value == .number(24))
        #expect(reopened.sheets[1][b].value == .text("Source!A1"))
    }

    @Test("New Numbers sheets declare the styles they use from other files in the package")
    func addedSheetLinks() throws {
        var entries = try ZipArchive.orderedEntries(in: NumbersWriter.exportWorkbook(Workbook(sheets: [Worksheet(name: "Base")])))
        let original = try NumbersReader.document(entries: entries, layout: .singleFile).source.archive
        var metadata = try #require(original[2]?.message)
        let path = try #require(original[2]?.path)
        metadata.set(3, messages: metadata.messages(3).map { component in
            guard component.string(2)?.hasPrefix("CalculationEngine") == true else { return component }
            var trimmed = component
            trimmed.set(6, messages: component.messages(6).filter { $0.uint(2) == nil })
            return trimmed
        })
        let index = try #require(entries.firstIndex { $0.path == path })
        entries[index].data = original.data(for: path, changing: [2: metadata])
        let (book, source) = try NumbersReader.document(entries: entries, layout: .singleFile)
        var copy = book
        _ = copy.addSheet(named: "More")
        let checked = NumbersEditPolicy.reconcile(copy, from: book, source: source)
        #expect(checked.violation == nil)
        let archive = try NumbersReader.document(from: save(checked.workbook, source)).source.archive
        let components = try #require(archive[2]?.message.messages(3))
        var owners: [String: ProtobufMessage] = [:]
        for component in components {
            if let locator = component.string(3) ?? component.string(2) { owners["Index/\(locator).iwa"] = component }
        }
        let roots = Set(components.compactMap { $0.uint(1) })
        var checkedLinks = 0
        for (id, object) in archive.objects where original[id] == nil {
            let declared = Set(try #require(owners[object.path]).messages(6).compactMap { $0.uint(2) })
            for target in archive.messageInfo(for: id)?.uints(5) ?? [] {
                guard let other = archive[target], other.path != object.path, !roots.contains(target) else { continue }
                checkedLinks += 1
                #expect(declared.contains(target), "\(id) uses \(target) in \(other.path)")
            }
        }
        #expect(checkedLinks > 0)
    }

    @Test("New Numbers sheets keep existing attachments and register live references in both directions")
    func addNumbersSheets() throws {
        let a = CellAddress(row: 0, column: 0), b = CellAddress(row: 1, column: 0)
        var base = Worksheet(name: "Base")
        base[a] = Cell(value: .number(4))
        base.comments[a] = .thread(author: "Pat", text: "Keep")
        var entries = try ZipArchive.orderedEntries(in: NumbersWriter.exportWorkbook(Workbook(sheets: [base])))
        let attachment = Data([4, 3, 2, 1])
        entries.append(("Data/kept.bin", attachment))
        let (book, source) = try NumbersReader.document(entries: entries, layout: .singleFile)
        var copy = book
        let added = copy.addSheet(named: "More")
        let checked = NumbersEditPolicy.reconcile(copy, from: book, source: source)
        #expect(checked.violation == nil)
        copy = checked.workbook
        #expect(copy[added]?.origins != nil)
        let blank = try NumbersReader.workbook(from: save(copy, source))
        #expect(blank.sheets.map(\.name) == ["Base", "More"])
        copy.sheets[1][a] = Cell(formula: "Base!A1*3")
        copy.sheets[0][b] = Cell(formula: "More!A1+1")
        copy.sheets[1].comments[a] = .thread(author: "Jo", text: "Tripled")
        copy.recalculate()
        let before = copy
        _ = copy.addSheet(named: "Total", at: 0)
        let inserted = NumbersEditPolicy.reconcile(copy, from: before, source: source)
        #expect(inserted.violation == nil)
        copy = inserted.workbook
        copy.sheets[0][a] = Cell(formula: "Base!A2+More!A1")
        copy.recalculate()
        let saved = try NumbersReader.document(from: save(copy, source))
        #expect(saved.source.entries.first(where: { $0.path == "Data/kept.bin" })?.data == attachment)
        #expect(saved.workbook.sheets.map(\.name) == ["Total", "Base", "More"])
        let sidebar = try #require(saved.source.sheetSidebar)
        let archive = saved.source.archive
        let order = archive[sidebar]?.message.messages(2).compactMap { archive[$0]?.message.message(3)?.uint(1) }
        #expect(order == saved.workbook.sheets.compactMap { saved.source.tables[$0.id]?.sheetIdentifier })
        #expect(saved.workbook.sheets[0][a].value == .number(25))
        #expect(saved.workbook.sheets[1].comments[a]?.text == "Keep")
        #expect(saved.workbook.sheets[2].comments[a]?.text == "Tripled")
        var edit = saved.workbook
        edit.sheets[1][a].value = .number(6)
        edit.recalculate()
        let again = try NumbersReader.workbook(from: save(edit, saved.source))
        #expect(again.sheets[0][a].value == .number(37))
        #expect(again.sheets[1][b].value == .number(19))
        #expect(again.sheets[2][a].value == .number(18))
    }

    @Test("Discarding a new Numbers sheet restores the original document")
    func discardAddedSheet() throws {
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [Worksheet(name: "Base")]))
        let (book, source) = try NumbersReader.document(from: data)
        var copy = book
        let id = copy.addSheet()
        let added = NumbersEditPolicy.reconcile(copy, from: book, source: source).workbook
        var removed = added
        _ = removed.removeSheet(id)
        let checked = NumbersEditPolicy.reconcile(removed, from: added, source: source)
        #expect(checked.violation == nil)
        #expect(try save(checked.workbook, source) == data)
        var replaced = added
        _ = replaced.removeSheet(book.sheets[0].id)
        let remaining = NumbersEditPolicy.reconcile(replaced, from: added, source: source)
        #expect(remaining.violation == nil)
        let saved = try NumbersReader.workbook(from: save(remaining.workbook, source))
        #expect(saved.sheets.map(\.name) == [added.sheets[1].name])
    }

    @Test("Removing a Numbers sheet prunes its cells and comments without dropping shared styles or other formulas")
    func removeNumbersSheet() throws {
        let a = CellAddress(row: 0, column: 0)
        var discard = Worksheet(name: "Obsolete")
        discard[a] = Cell(value: .text("Discarded title"))
        discard.comments[a] = .thread(author: "Jo", text: "Discarded thread")
        var keep = Worksheet(name: "Source")
        keep[a] = Cell(value: .number(4))
        keep.comments[a] = .thread(author: "Jo", text: "Keep")
        var total = Worksheet(name: "Total")
        total[a] = Cell(formula: "Source!A1*3")
        let exported = try NumbersWriter.exportWorkbook(Workbook(sheets: [discard, keep, total]))
        var entries = try ZipArchive.orderedEntries(in: exported).filter { !NumbersPreview.names.contains($0.path) }
        entries.append(("preview.jpg", Data("obsolete preview".utf8)))
        let data = try ZipArchive.archive(entries: entries, compressing: false)
        let (book, source) = try NumbersReader.document(from: data)
        let id = book.sheets[0].id
        let model = try #require(source.tables[id]?.modelIdentifier)
        var edit = book
        _ = edit.removeSheet(id)
        let checked = NumbersEditPolicy.reconcile(edit, from: book, source: source)
        #expect(checked.violation == nil)
        let saved = try NumbersReader.document(from: save(checked.workbook, source))
        #expect(saved.workbook.sheets.map(\.name) == ["Source", "Total"])
        #expect(saved.workbook.sheets[0].comments[a]?.text == "Keep")
        #expect(saved.workbook.sheets[1][a].value == .number(12))
        let archive = saved.source.archive
        #expect(archive[model] == nil)
        #expect(archive.identifiers(ofType: 3056).count == 1)
        let deleted = Set(source.archive.objects.keys).subtracting(archive.objects.keys)
        #expect(!deleted.isEmpty)
        #expect(archive.objects.keys.allSatisfy { deleted.isDisjoint(with: archive.messageInfo(for: $0)?.uints(5) ?? []) })
        let remaining = Set(saved.source.entries.map(\.path))
        #expect(remaining.count < source.entries.count)
        #expect(!remaining.contains("preview.jpg"))
        for component in archive[2]?.message.messages(3) ?? [] {
            #expect(!deleted.contains(component.uint(1) ?? 0))
            #expect(component.messages(6).allSatisfy { !deleted.contains($0.uint(1) ?? 0) && !deleted.contains($0.uint(2) ?? 0) })
        }
        var again = saved.workbook
        again.sheets[0][a].value = .number(7)
        _ = again.addSheet(named: "New")
        again.recalculate()
        let reopened = try NumbersReader.workbook(from: save(again, saved.source))
        #expect(reopened.sheets[1][a].value == .number(21))
        #expect(reopened.sheets.last?.name == "New")
        #expect(try save(book, source) == data)
    }

    @Test("A Numbers sheet used by another sheet stays put, including references added since opening")
    @MainActor
    func referencedNumbersSheet() throws {
        let a = CellAddress(row: 0, column: 0)
        var input = Worksheet(name: "Input Data")
        input[a] = Cell(value: .number(8))
        let total = Worksheet(name: "Total")
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [input, total]))
        let (book, source) = try NumbersReader.document(from: data)
        for formula in ["'Input Data'!A1*3", "INDIRECT(\"'Input Data'!A1\")"] {
            var edited = book
            edited.sheets[1][a] = Cell(formula: formula)
            edited.recalculate()
            let state = EditorState()
            state.numbersSource = source
            state.activeSheetID = book.sheets[0].id
            var removed = edited
            state.deleteSheet(book.sheets[0].id, in: &removed)
            #expect(removed == edited)
            #expect(state.activeSheetID == book.sheets[0].id)
            #expect(state.errorMessage == NumbersEditPolicy.Violation.referencedSheet.localizedDescription)
            _ = removed.removeSheet(book.sheets[0].id)
            let checked = NumbersEditPolicy.reconcile(removed, from: edited, source: source)
            #expect(checked.violation == .referencedSheet)
            #expect(checked.workbook == edited)
            let saved = try NumbersReader.document(from: save(edited, source))
            var next = saved.workbook
            _ = next.removeSheet(next.sheets[0].id)
            #expect(NumbersEditPolicy.violation(in: next, source: saved.source) == .referencedSheet)
            #expect(throws: NumbersEditPolicy.Violation.self) { try save(next, saved.source) }
        }
    }

    @Test("Workbook export assigns independent owners to every Numbers table")
    func exportWorkbook() throws {
        let first = CellAddress(row: 0, column: 0)
        let second = CellAddress(row: 1, column: 0)
        var summary = Worksheet(name: "Summary")
        var source = Worksheet(name: "Source Data")
        var rates = Worksheet(name: "Rates")
        summary[first] = Cell(formula: "'Source Data'!A1*Rates!A1")
        summary[second] = Cell(formula: "SUM('Source Data'!A1:A2)")
        source[first] = Cell(value: .number(7))
        source[second] = Cell(formula: "Rates!A1+1")
        source.frozenRows = 1
        source.hiddenRows = [3]
        rates[first] = Cell(value: .number(6))
        rates.rowCount = 500
        let last = CellAddress(row: 499, column: 3)
        rates[last] = Cell(value: .text("End"))
        let original = Workbook(sheets: [summary, source, rates])
        let data = try NumbersWriter.exportWorkbook(original)
        let doc = try NumbersReader.document(from: data)
        var copy = doc.workbook
        #expect(copy.sheets.map(\.name) == original.sheets.map(\.name))
        #expect(copy.sheets[0][first].value == .number(42))
        #expect(copy.sheets[0][second].value == .number(14))
        #expect(copy.sheets[1].frozenRows == 1)
        #expect(copy.sheets[1].hiddenRows == [3])
        #expect(copy.sheets[2][last].value == .text("End"))
        let tables = doc.source.tables.values
        #expect(Set(tables.compactMap(\.uuid)).count == 3)
        #expect(Set(tables.compactMap(\.sheetIdentifier)).count == 3)
        #expect(Set(tables.map(\.modelIdentifier)).count == 3)
        let archive = doc.source.archive
        let owners = archive.identifiers(ofType: NumbersReader.ObjectType.formulaOwnerDependencies)
            .compactMap { archive[$0]?.message }.filter { $0.int(3) == MergeOwners.OwnerKind.table }
        let ownerIDs = Set(owners.compactMap { $0.uint(2) })
        #expect(ownerIDs.count == 3)
        let host = try #require(doc.source.tables[copy.sheets[0].id]?.uuid)
        let owner = try #require(owners.first { MergeOwners.UUID($0.message(1)) == host })
        let edges = try #require(owner.message(4)?.messages(1).first?.message(6))
        let hostID = try #require(owner.uint(2))
        #expect(Set(edges.uints(5)) == ownerIDs.subtracting([hostID]))
        let metadata = try #require(archive[2]?.message)
        let components = metadata.messages(3)
        #expect(Set(components.compactMap { $0.uint(1) }).count == components.count)
        for component in components {
            let locator = try #require(component.string(3) ?? component.string(2))
            #expect(doc.source.entries.contains { $0.path == "Index/" + locator + ".iwa" })
        }
        copy.sheets[2][first] = Cell(value: .number(10))
        let wrapper = try NumbersWriter.fileWrapper(
            for: CalculationEngine.recalculated(copy), source: doc.source, existing: nil)
        let again = try NumbersReader.workbook(from: #require(wrapper.regularFileContents))
        #expect(again.sheets[0][first].formula == summary[first].formula)
        #expect(again.sheets[0][first].value == .number(70))
        #expect(again.sheets[0][second].value == .number(18))
        #expect(again.sheets[1][first].value == .number(7))
        #expect(again.sheets[1][second].value == .number(11))
        #expect(again.sheets[2][last].value == .text("End"))
    }

    @Test("Workbook export refuses to expose hidden sheets or omit chart sheets")
    func exportHiddenWorkbook() {
        var hidden = Worksheet(name: "Private")
        hidden.isHidden = true
        var chart = Worksheet(name: "Chart")
        chart.kind = .chart
        for sheet in [hidden, chart] {
            let workbook = Workbook(sheets: [Worksheet(name: "Public"), sheet])
            #expect(!NumbersWriter.canExportWorkbook(workbook))
            #expect(throws: NumbersEditPolicy.Violation.structure) {
                try NumbersWriter.exportWorkbook(workbook)
            }
        }
    }

    @Test func exportsIndependentEditableSheet() throws {
        let input = try #require(CellAddress(a1: "A2"))
        let total = try #require(CellAddress(a1: "B300"))
        var sheet = Worksheet(name: "Budget")
        sheet.rowCount = 300
        sheet.frozenRows = 1
        sheet.hiddenRows = [5]
        sheet[input] = Cell(value: .number(21))
        sheet[total] = Cell(formula: "SUM(A2:A3)*2")
        let original = Workbook(sheets: [Worksheet(name: "Other"), sheet])
        let data = try NumbersWriter.exportSheet(in: original, at: 1)
        let second = try NumbersWriter.exportSheet(in: original, at: 1)
        let key = "Metadata/DocumentIdentifier"
        let firstID = try #require(ZipArchive.entries(in: data)[key])
        #expect(try ZipArchive.entries(in: second)[key] != firstID)
        let document = try NumbersReader.document(from: data)
        var copy = document.workbook
        #expect(copy.sheets.map(\.name) == ["Budget"])
        #expect(copy.sheets[0].hiddenRows == [5])
        #expect(copy.sheets[0].frozenRows == 1)
        #expect(copy.sheets[0][total].value == .number(42))
        copy.sheets[0][input] = Cell(value: .number(17))
        let wrapper = try NumbersWriter.fileWrapper(
            for: CalculationEngine.recalculated(copy), source: document.source, existing: nil)
        let reopened = try NumbersReader.workbook(from: #require(wrapper.regularFileContents))
        #expect(reopened.sheets[0][total].formula == "SUM(A2:A3)*2")
        #expect(reopened.sheets[0][total].value == .number(34))
    }

    @Test func rejectsOversizedNumbersExport() {
        var sheet = Worksheet(name: "Wide")
        sheet.columnCount = NumbersEditPolicy.maximumColumnCount + 1
        #expect(throws: NumbersEditPolicy.Violation.structure) {
            try NumbersWriter.exportSheet(in: Workbook(sheets: [sheet]), at: 0)
        }
    }

    private func budget(_ rows: [[NumbersDocumentBuilder.Cell]] = [
        [.text("Item"), .text("Amount")],
        [.styledText("Rent", style: 77), .number(1_200, exponent: 0)],
        [.text("Total"), .formula(1_200)],
    ]) throws -> Data {
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [.init(name: "Table 1", rows: rows)])
        return try document.singleFile()
    }

    private func save(_ workbook: Workbook, _ source: NumbersSource) throws -> Data {
        try #require(NumbersWriter.fileWrapper(for: workbook, source: source, existing: nil).regularFileContents)
    }

    private func storage(at reference: String, in data: Data) throws -> NumbersCellStorage {
        let (_, source) = try NumbersReader.document(from: data)
        let table = try #require(source.tables.values.first)
        return try #require(table.storage[CellAddress(a1: reference)!].flatMap(NumbersCellStorage.init))
    }

    @Test("A document saved without changes is written back exactly as it was")
    func unchanged() throws {
        let original = try commented(budget())
        let (workbook, source) = try NumbersReader.document(from: original)
        #expect(try save(workbook, source) == original)

        let package = FileWrapper(directoryWithFileWrappers: ["Index.zip": FileWrapper(regularFileWithContents: original)])
        let (packaged, packageSource) = try NumbersReader.document(from: package)
        let saved = try NumbersWriter.fileWrapper(for: packaged, source: packageSource, existing: package)
        #expect(saved.fileWrappers?["Index.zip"]?.regularFileContents == original)
    }

    /// An archive that archiving its entries again wouldn't reproduce, as
    /// Numbers' own aren't: this one with a comment at its end.
    private func commented(_ archive: Data) -> Data {
        var data = archive
        let comment = Data("Numbers".utf8)
        data[data.count - 2] = UInt8(comment.count)
        data.append(comment)
        return data
    }

    @Test("Edited values read back, and archives the edit didn't touch stay byte for byte")
    func editedValues() throws {
        let original = try budget()
        var (workbook, source) = try NumbersReader.document(from: original)
        workbook.sheets[0].addColumns(1)
        workbook.sheets[0][CellAddress(a1: "B2")!] = Cell(value: .number(0.1))
        workbook.sheets[0][CellAddress(a1: "A1")!] = Cell(value: .text("Thing"))
        workbook.sheets[0][CellAddress(a1: "C2")!] = Cell(value: .boolean(true))
        let saved = try save(workbook, source)

        let sheet = try NumbersReader.workbook(from: saved).sheets[0]
        #expect(sheet[CellAddress(a1: "B2")!].value == .number(0.1))
        #expect(sheet[CellAddress(a1: "A1")!].value == .text("Thing"))
        #expect(sheet[CellAddress(a1: "C2")!].value == .boolean(true))
        #expect(sheet[CellAddress(a1: "A2")!].value == .text("Rent"))
        #expect(sheet[CellAddress(a1: "B3")!].value == .number(1_200))

        let before = Dictionary(try ZipArchive.orderedEntries(in: original), uniquingKeysWith: { $1 })
        let after = Dictionary(try ZipArchive.orderedEntries(in: saved), uniquingKeysWith: { $1 })
        #expect(after["Data/picture.png"] == before["Data/picture.png"])

        // Only the table, its tile, strings and row and column headers, the list of
        // stale formulas and the metadata change; every other object is
        // written back as it was read.
        let table = try #require(source.tables.values.first)
        let expected: Set<UInt64> = [table.modelIdentifier, NumbersDocumentBuilder.staleOwnerListIdentifier, 2]
        let oldArchive = IWAArchive(entries: before), newArchive = IWAArchive(entries: after)
        let changed = Set(oldArchive.objects.keys.filter {
            oldArchive[$0]?.message.encoded() != newArchive[$0]?.message.encoded()
        })
        #expect(changed.isSuperset(of: expected))
        #expect(changed.subtracting(expected).allSatisfy { [6002, 6005, 6006].contains(oldArchive[$0]?.type) })
        #expect(changed.count == expected.count + 4)
    }

    @Test("A changed cell keeps every field but its value")
    func keepsCellAttributes() throws {
        var (workbook, source) = try NumbersReader.document(from: budget())
        workbook.sheets[0][CellAddress(a1: "A2")!] = Cell(value: .number(42))
        let storage = try storage(at: "A2", in: save(workbook, source))
        #expect(storage.type == NumbersCellStorage.CellType.number)
        #expect(storage.field(0x20) == [77, 0, 0, 0], "the cell style it had")
        #expect(storage.field(NumbersCellStorage.Field.string) == nil)
    }

    @Test("Text already in the table reuses its key; new text gets one")
    func strings() throws {
        var (workbook, source) = try NumbersReader.document(from: budget())
        workbook.sheets[0].addColumns(1)
        workbook.sheets[0][CellAddress(a1: "C1")!] = Cell(value: .text("Item"))
        workbook.sheets[0][CellAddress(a1: "C2")!] = Cell(value: .text("Brand new"))
        let saved = try save(workbook, source)
        let reused = try storage(at: "C1", in: saved).field(NumbersCellStorage.Field.string)
        #expect(reused == [1, 0, 0, 0], "the key Item was first stored under")
        #expect(try NumbersReader.workbook(from: saved).sheets[0][CellAddress(a1: "C2")!].value == .text("Brand new"))
    }

    @Test("Dates, durations and cleared cells", arguments: [true, false])
    func datesAndClearing(asDuration: Bool) throws {
        var (workbook, source) = try NumbersReader.document(from: budget())
        var cell = Cell(value: .number(46_083.5))
        cell.style.numberFormat = asDuration ? NumbersCellStorage.durationFormat : NumberFormatPreset.dateTime.code
        workbook.sheets[0][CellAddress(a1: "B2")!] = cell
        workbook.sheets[0][CellAddress(a1: "A1")!] = Cell()
        workbook.sheets[0][CellAddress(a1: "A2")!] = Cell()
        let saved = try save(workbook, source)

        let sheet = try NumbersReader.workbook(from: saved).sheets[0]
        #expect(sheet[CellAddress(a1: "B2")!].value == .number(46_083.5))
        #expect(try storage(at: "B2", in: saved).type == (asDuration ? 7 : 5))
        #expect(sheet[CellAddress(a1: "A1")!].value == .empty)
        let (_, reread) = try NumbersReader.document(from: saved)
        let table = try #require(reread.tables.values.first)
        #expect(table.storage[CellAddress(a1: "A1")!] == nil, "a plain cell emptied is stored as nothing")
        let styled = try #require(table.storage[CellAddress(a1: "A2")!].flatMap(NumbersCellStorage.init))
        #expect(styled.type == NumbersCellStorage.CellType.empty, "a styled one keeps its style")
        #expect(styled.field(0x20) == [77, 0, 0, 0])
    }

    @Test("Rows added past the last tile get a tile of their own, registered with the package")
    func newTile() throws {
        let original = try budget()
        var (workbook, source) = try NumbersReader.document(from: original)
        workbook.sheets[0].addRows(300)
        workbook.sheets[0][CellAddress(row: 299, column: 1)] = Cell(value: .text("Far down"))
        let saved = try save(workbook, source)

        let sheet = try NumbersReader.workbook(from: saved).sheets[0]
        #expect(sheet.rowCount == 303)
        #expect(sheet[CellAddress(row: 299, column: 1)].value == .text("Far down"))
        #expect(sheet[CellAddress(a1: "A2")!].value == .text("Rent"))

        let entries = try ZipArchive.orderedEntries(in: saved)
        let tilePaths = entries.map(\.path).filter { $0.hasPrefix("Index/Tables/Tile-") }
        #expect(tilePaths.count == 1)
        let archive = IWAArchive(entries: Dictionary(entries, uniquingKeysWith: { $1 }))
        let metadata = try #require(archive[2]?.message)
        let tile = try #require(tilePaths.first.flatMap { UInt64($0.dropFirst("Index/Tables/Tile-".count).dropLast(4)) })
        #expect(metadata.messages(3).contains { $0.uint(1) == tile && $0.string(2) == "Tables/Tile" })
        let documentComponent = try #require(metadata.messages(3).first { $0.string(2) == "Document" })
        #expect(documentComponent.messages(6).contains { $0.uint(1) == tile }, "the table's component refers to it")
        #expect(metadata.uint(8) == NumbersDocumentBuilder.saveToken + 1)
        #expect((metadata.uint(1) ?? 0) >= tile)
    }

    @Test("Resized rows and columns")
    func sizes() throws {
        var (workbook, source) = try NumbersReader.document(from: budget())
        workbook.sheets[0].columnWidths[1] = 140
        workbook.sheets[0].rowHeights[2] = 44
        let sheet = try NumbersReader.workbook(from: save(workbook, source)).sheets[0]
        #expect(sheet.columnWidths[1] == 140)
        #expect(sheet.rowHeights[2] == 44)
        #expect(sheet.columnWidths[0] == NumbersDocumentBuilder.defaultColumnWidth)
    }

    @Test("A changed value asks Numbers to recalculate every table's formulas")
    func recalculation() throws {
        var (workbook, source) = try NumbersReader.document(from: budget())
        workbook.sheets[0][CellAddress(a1: "B2")!] = Cell(value: .number(900))
        let entries = try ZipArchive.orderedEntries(in: save(workbook, source))
        let archive = IWAArchive(entries: Dictionary(entries, uniquingKeysWith: { $1 }))
        let stale = try #require(archive[NumbersDocumentBuilder.staleOwnerListIdentifier]?.message)
        #expect(stale.message(1)?.messages(1).map { $0.uint(1) } == [100])
    }

    /// A blank JPEG of the given size, standing in for one Numbers drew.
    private func jpeg(width: Int, height: Int, color: UIColor = .white) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return try #require(image.jpegData(compressionQuality: 0.8))
    }

    private func pixelSize(_ data: Data?) -> CGSize? {
        (data.flatMap(UIImage.init(data:))?.cgImage).map { CGSize(width: $0.width, height: $0.height) }
    }

    @Test("The Numbers thumbnail follows the first sheet after moving or deleting a sheet")
    func firstSheetPreview() throws {
        let address = CellAddress(row: 0, column: 0)
        var first = Worksheet(name: "First"), second = Worksheet(name: "Second")
        first[address] = Cell(value: .text("Original"))
        second[address] = Cell(value: .text("Replacement"))
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [first, second]))
        var entries = try ZipArchive.orderedEntries(in: data).filter { !NumbersPreview.names.contains($0.path) }
        entries.append(("preview.jpg", try jpeg(width: 720, height: 552)))
        let (book, source) = try NumbersReader.document(entries: entries, layout: .singleFile)
        var edit = book
        edit.moveSheet(book.sheets[1].id, to: 0)
        let moved = try ZipArchive.entries(in: save(edit, source))
        let preview = try #require(moved["preview.jpg"])
        _ = edit.removeSheet(book.sheets[0].id)
        let removed = try ZipArchive.entries(in: save(edit, source))
        #expect(preview == removed["preview.jpg"])
        var other = book
        _ = other.removeSheet(book.sheets[1].id)
        let original = try ZipArchive.entries(in: save(other, source))
        #expect(preview != original["preview.jpg"])
    }

    @Test("Saving a change draws the previews again, each at its size, keeping any that can't be drawn")
    func previews() throws {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [[.text("Item"), .text("Amount")], [.text("Rent")]])
        table.columnCount = 2
        table.headerRows = 1
        table.hasStyles = true
        document.addSheet("Budget", tables: [table])
        let originals = [
            "preview.jpg": try jpeg(width: 720, height: 552),
            "preview-web.jpg": try jpeg(width: 173, height: 225, color: .black),
            "preview-micro.jpg": Data([0xFF, 0xD8]),
        ]
        let original = try ZipArchive.archive(
            entries: ZipArchive.orderedEntries(in: document.singleFile()) + originals.sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
            compressing: false
        )

        var (workbook, source) = try NumbersReader.document(from: original)
        workbook.sheets[0][CellAddress(a1: "B2")!] = Cell(value: .number(1_200))
        let entries = Dictionary(try ZipArchive.orderedEntries(in: save(workbook, source)), uniquingKeysWith: { $1 })

        for name in ["preview.jpg", "preview-web.jpg"] {
            #expect(entries[name] != originals[name], "\(name) is drawn again")
            #expect(entries[name]?.starts(with: [0xFF, 0xD8]) == true, "as a JPEG")
            #expect(pixelSize(entries[name]) == pixelSize(originals[name]))
        }
        #expect(entries["preview-micro.jpg"] == originals["preview-micro.jpg"], "one that can't be read is kept")

        // Drawn in the appearance the original was: a dark canvas stays dark.
        let web = try #require(entries["preview-web.jpg"].flatMap(UIImage.init(data:))?.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(web, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(pixel[0] < 40)
    }

    @Test("A document without previews is saved without any")
    func noPreviews() throws {
        var (workbook, source) = try NumbersReader.document(from: budget())
        workbook.sheets[0][CellAddress(a1: "B2")!] = Cell(value: .number(7))
        let paths = try ZipArchive.orderedEntries(in: save(workbook, source)).map(\.path)
        #expect(!paths.contains { $0.hasPrefix("preview") })
    }

    @Test("A zipped Numbers package exports as a single document without losing attachments")
    func portablePackage() throws {
        let original = try budget()
        let attachment = Data([1, 2, 3])
        let package = try ZipArchive.archive(entries: [("Index.zip", original), ("Data/image.png", attachment)])
        var (book, source) = try NumbersReader.document(from: package)
        let amount = CellAddress(a1: "B2")!
        book.sheets[0][amount].value = .number(80)
        let data = try save(book, source)
        let entries = try ZipArchive.entries(in: data)
        #expect(entries["Index.zip"] == nil)
        #expect(entries["Data/image.png"] == attachment)
        #expect(try NumbersReader.workbook(from: data).sheets[0][amount].value == .number(80))
        let ambiguous = try ZipArchive.archive(entries: [("Index.zip", original), ("Index/Document.iwa", attachment)])
        #expect(throws: NumbersReader.Failure.self) { try NumbersReader.document(from: ambiguous) }
    }

    @Test("A package is written back as a package, its other files kept")
    func package() throws {
        let original = try budget()
        let package = FileWrapper(directoryWithFileWrappers: [
            "Index.zip": FileWrapper(regularFileWithContents: original),
            "preview.jpg": FileWrapper(regularFileWithContents: Data([0xFF, 0xD8])),
        ])
        var (workbook, source) = try NumbersReader.document(from: package)
        workbook.sheets[0][CellAddress(a1: "B2")!] = Cell(value: .number(7))
        let saved = try NumbersWriter.fileWrapper(for: workbook, source: source, existing: package)

        #expect(saved.isDirectory)
        #expect(saved.fileWrappers?["preview.jpg"]?.regularFileContents == Data([0xFF, 0xD8]))
        let index = try #require(saved.fileWrappers?["Index.zip"]?.regularFileContents)
        #expect(try NumbersReader.workbook(from: index).sheets[0][CellAddress(a1: "B2")!].value == .number(7))
    }

    @Test("A sheet with a table to itself can be renamed")
    func renamesSheet() throws {
        var (workbook, source) = try NumbersReader.document(from: budget())
        workbook.renameSheet(workbook.sheets[0].id, to: "Household")
        #expect(NumbersEditPolicy.violation(in: workbook, source: source) == nil)
        let reread = try NumbersReader.workbook(from: save(workbook, source))
        #expect(reread.sheets[0].name == "Household")
        #expect(reread.sheets[0][CellAddress(a1: "A2")!].value == .text("Rent"))
    }

    @Test("Unmerging a tracked range removes just its formula and leaves the other indices stable")
    func unmergeTrackedCells() throws {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Prices", rows: [
            [.text("One"), .empty], [.text("Two"), .empty], [.text("Three"), .empty]
        ])
        let ranges = (0..<3).map { row in
            CellRange(start: CellAddress(row: row, column: 0), end: CellAddress(row: row, column: 1))
        }
        table.mergeOwnerRanges = ranges
        table.hasMergeFormulas = true
        document.addSheet("Stock", tables: [table])
        var (book, source) = try NumbersReader.document(from: document.singleFile())
        book.sheets[0].unmerge(ranges[1])
        #expect(NumbersEditPolicy.violation(in: book, source: source) == nil)
        (book, source) = try NumbersReader.document(from: save(book, source))
        #expect(book.sheets[0].mergedRanges == [ranges[0], ranges[2]])
        #expect(book.sheets[0][ranges[1].start].value == .text("Two"))
        let read = try #require(source.tables[book.sheets[0].id])
        let store = try #require(source.archive[read.modelIdentifier]?.message.message(47)?.message(2))
        #expect(store.messages(3).compactMap { $0.uint(1) } == [0, 2])
        #expect(source.archive[3]?.message.message(2)?.uint(5) == 2)
        for range in ranges { book.sheets[0].unmerge(range) }
        let final = try NumbersReader.document(from: save(book, source))
        #expect(final.workbook.sheets[0].mergedRanges.isEmpty)
        #expect(final.source.archive[3]?.message.message(2)?.uint(5) == 0)
    }

    @Test("Numbers saves new merges, removes them and protects header boundaries and tracked ranges")
    func mergeRoundTrip() throws {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Prices", rows: [
            [.text("Name"), .text("Price")], [.text("Pear"), .text("Discard")], [.text("Apple"), .empty]
        ])
        table.headerRows = 1
        let tracked = CellRange(start: CellAddress(a1: "A3")!, end: CellAddress(a1: "B3")!)
        table.mergeOwnerRanges = [tracked]
        document.addSheet("Shop", tables: [table])
        var (book, source) = try NumbersReader.document(from: document.singleFile())
        var invalid = book
        invalid.sheets[0].unmerge(tracked)
        #expect(NumbersEditPolicy.violation(in: invalid, source: source) == .structure)
        invalid = book
        _ = invalid.sheets[0].mergeKeepingFirstCell(CellRange(start: CellAddress(a1: "A1")!, end: CellAddress(a1: "A2")!))
        #expect(NumbersEditPolicy.violation(in: invalid, source: source) == .structure)
        let range = CellRange(start: CellAddress(a1: "A2")!, end: CellAddress(a1: "B2")!)
        let merged = book.sheets[0].mergeKeepingFirstCell(range)
        #expect(merged)
        (book, source) = try NumbersReader.document(from: save(book, source))
        #expect(Set(book.sheets[0].mergedRanges) == [range, tracked])
        #expect(book.sheets[0][range.start].value == .text("Pear"))
        #expect(book.sheets[0][range.end].isBlank)
        book.sheets[0].unmerge(range)
        let final = try NumbersReader.workbook(from: save(book, source))
        #expect(final.sheets[0].mergedRanges == [tracked])
    }

    @Test("Numbers freezes whole header groups and can unfreeze each axis independently")
    func frozenHeaders() throws {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Sales", rows: [
            [.text("Product"), .text("Price")], [.text("Name"), .text("USD")], [.text("Pear"), .empty]
        ])
        table.headerRows = 2
        table.headerColumns = 1
        document.addSheet("Store", tables: [table])
        var (book, source) = try NumbersReader.document(from: document.singleFile())
        book.sheets[0].frozenRows = 1
        #expect(NumbersEditPolicy.violation(in: book, source: source) == .structure)
        book.sheets[0].frozenRows = 2
        book.sheets[0].frozenColumns = 1
        #expect(NumbersEditPolicy.violation(in: book, source: source) == nil)
        (book, source) = try NumbersReader.document(from: save(book, source))
        #expect(book.sheets[0].frozenRows == 2)
        #expect(book.sheets[0].frozenColumns == 1)
        book.sheets[0].frozenRows = 0
        let reopened = try NumbersReader.workbook(from: save(book, source))
        #expect(reopened.sheets[0].frozenRows == 0)
        #expect(reopened.sheets[0].frozenColumns == 1)
    }

    @Test("Reordering a Numbers sheet keeps its tables together and edits the correct table")
    func reorderSheets() throws {
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [
            .init(name: "Income", rows: [[.number(1, exponent: 0)]]),
            .init(name: "Spending", rows: [[.number(2, exponent: 0)]]),
        ])
        document.addSheet("Summary", tables: [.init(name: "Total", rows: [[.number(3, exponent: 0)]])])
        let (book, source) = try NumbersReader.document(from: document.singleFile())
        let cell = CellAddress(row: 0, column: 0)
        var copy = book
        copy.moveSheet(book.sheets[2].id, to: 0)
        copy.sheets[0][cell].value = .number(4)
        let edited = NumbersEditPolicy.reconcile(copy, from: book, source: source)
        #expect(edited.violation == nil)
        let saved = try NumbersReader.workbook(from: save(edited.workbook, source))
        #expect(saved.sheets.map(\.name) == copy.sheets.map(\.name))
        #expect(saved.sheets.map { $0[cell].value } == [.number(4), .number(1), .number(2)])
        copy.sheets.swapAt(0, 1)
        #expect(NumbersEditPolicy.violation(in: copy, source: source) == .structure)
    }

    @Test("A table sharing its sheet with others can't be renamed, being named after both")
    func refusesRenamingSharedSheet() throws {
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [
            .init(name: "Income", rows: [[.number(1, exponent: 0)]]),
            .init(name: "Spending", rows: [[.number(2, exponent: 0)]]),
        ])
        let (workbook, source) = try NumbersReader.document(from: document.singleFile())
        var renamed = workbook
        renamed.renameSheet(renamed.sheets[0].id, to: "Earnings")
        #expect(NumbersEditPolicy.reconcile(renamed, from: workbook, source: source).violation == .structure)
    }

    @Test("A cleared cell keeps a new percentage format for its next entry")
    func formatEmptyCell() throws {
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [[.number(1, exponent: 0)]])
        table.formats = [try #require(NumbersFormats.format(forCode: "0.00"))]
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [table])
        var (book, source) = try NumbersReader.document(from: document.singleFile())
        let address = CellAddress(a1: "A1")!
        book.sheets[0][address].value = .empty
        book.sheets[0][address].style.numberFormat = "0.00%"
        let reopened = try NumbersReader.document(from: save(book, source))
        var edited = reopened.workbook
        let blank = edited.sheets[0][address]
        #expect(blank.value == .empty)
        #expect(blank.style.numberFormat == "0.00%")
        edited.sheets[0][address] = CellInputParser.cell(from: "25%", replacing: blank)
        let saved = try NumbersReader.workbook(from: save(edited, reopened.source))
        #expect(saved.sheets[0][address].value == .number(0.25))
        #expect(saved.sheets[0][address].style.numberFormat == "0.00%")
    }

    @Test("A number format applied to a number is saved in the table's formats, reusing one that reads the same")
    func numberFormats() throws {
        var yen = ProtobufMessage()
        yen.set(1, uint: NumbersFormats.FormatType.currency)
        yen.set(2, uint: 0)
        yen.set(3, bytes: Array("JPY".utf8))
        yen.set(5, bool: true)
        yen.set(6, bool: true)
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.number(1_200, exponent: 0), .number(3, exponent: 0), .number(5, exponent: 0)],
        ])
        table.formats = [yen]
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [table])
        var (workbook, source) = try NumbersReader.document(from: document.singleFile())

        let accounting = "\"¥\"* #,##0"
        workbook.sheets[0][CellAddress(a1: "A1")!].style.numberFormat = accounting
        workbook.sheets[0][CellAddress(a1: "B1")!].style.numberFormat = "0.00%"
        workbook.sheets[0][CellAddress(a1: "C1")!].style.numberFormat = "#,##0.00;[Red]#,##0.00"
        let saved = try save(workbook, source)

        let sheet = try NumbersReader.workbook(from: saved).sheets[0]
        #expect(sheet[CellAddress(a1: "A1")!].style.numberFormat == accounting)
        #expect(sheet[CellAddress(a1: "A1")!].value == .number(1_200))
        #expect(sheet[CellAddress(a1: "B1")!].style.numberFormat == "0.00%")
        #expect(sheet[CellAddress(a1: "C1")!].style.numberFormat == "#,##0.00;[Red]#,##0.00")
        let currency = try storage(at: "A1", in: saved)
        #expect(currency.type == NumbersCellStorage.CellType.currency)
        #expect(currency.key(of: NumbersFormats.StorageField.currency) == 1, "the yen format already in the table")
        #expect(try [2, 3].contains(storage(at: "B1", in: saved).key(of: NumbersFormats.StorageField.number)))
    }

    @Test("Changes Numbers can't keep are refused rather than saved")
    func refusesUnsupportedChanges() throws {
        let (workbook, source) = try NumbersReader.document(from: budget())

        var formula = workbook
        formula.sheets[0][CellAddress(a1: "C1")!] = Cell(value: .number(2), formula: "LET(x,1,x)")
        #expect(throws: NumbersEditPolicy.Violation.formula) { try save(formula, source) }

        var overwritten = workbook
        overwritten.sheets[0][CellAddress(a1: "B3")!] = Cell(value: .number(5))
        #expect(throws: NumbersEditPolicy.Violation.protectedCell) { try save(overwritten, source) }

        var hidden = workbook
        hidden.sheets[0].isHidden = true
        #expect(throws: NumbersEditPolicy.Violation.structure) { try save(hidden, source) }
    }
}

@Suite("Numbers edit policy")
struct NumbersEditPolicyTests {
    private func save(_ workbook: Workbook, _ source: NumbersSource) throws -> Data {
        try #require(NumbersWriter.fileWrapper(for: workbook, source: source, existing: nil).regularFileContents)
    }

    private func document() throws -> (Workbook, NumbersSource) {
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [.init(name: "Table 1", rows: [
            [.text("Item"), .formula(3)],
        ])])
        return try NumbersReader.document(from: document.singleFile())
    }

    @Test("Values and growth at the end are kept")
    func allowed() throws {
        let (workbook, source) = try document()
        var edited = workbook
        edited.sheets[0][CellAddress(a1: "A1")!].value = .text("Thing")
        edited.sheets[0].addRows(5)
        edited.sheets[0].columnWidths[0] = 120
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(result == edited)
        #expect(violation == nil)
    }

    @Test("Formulas Numbers can't be given and changes to its own formula cells are taken back out")
    func formulas() throws {
        let (workbook, source) = try document()
        var edited = workbook
        edited.sheets[0][CellAddress(a1: "A1")!] = Cell(value: .text("Kept"))
        edited.sheets[0][CellAddress(a1: "A2")!] = Cell(value: .number(2), formula: "LET(x,1,x)")
        edited.sheets[0][CellAddress(a1: "B1")!] = Cell(value: .number(9))
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(result.sheets[0][CellAddress(a1: "A1")!].value == .text("Kept"))
        #expect(result.sheets[0][CellAddress(a1: "A2")!].isBlank)
        #expect(result.sheets[0][CellAddress(a1: "B1")!].value == .number(3))
        #expect(violation != nil)
    }

    @Test("In a table without a list of styles, formatting is reset to the document's, keeping a number's format")
    func formatting() throws {
        let (workbook, source) = try document()
        var edited = workbook
        var cell = Cell(value: .number(46_083))
        cell.style.isBold = true
        cell.style.numberFormat = NumberFormatPreset.date.code
        edited.sheets[0][CellAddress(a1: "A1")!] = cell
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        let kept = result.sheets[0][CellAddress(a1: "A1")!]
        #expect(!kept.style.isBold)
        #expect(kept.style.numberFormat == NumberFormatPreset.date.code)
        #expect(violation == nil)
    }

    @Test("Structural changes are refused whole", arguments: [
        "hideSheet", "shrink", "merge", "addSheet", "hideRow", "link", "freeze", "group",
    ])
    func structure(_ change: String) throws {
        let (workbook, source) = try document()
        var edited = workbook
        switch change {
        case "hideSheet": edited.sheets[0].isHidden = true
        case "shrink": edited.sheets[0].columnCount -= 1
        case "merge": edited.sheets[0].mergedRanges = [CellRange(start: CellAddress(row: 0, column: 0), end: CellAddress(row: 1, column: 0))]
        case "addSheet": _ = edited.addSheet()
        case "link": edited.sheets[0].hyperlinks[CellAddress(row: 0, column: 0)] = CellHyperlink(address: "https://example.com")
        case "freeze": edited.sheets[0].frozenRows = 1
        case "group": edited.sheets[0].rowOutline.setLevel(1, of: 0)
        default: edited.sheets[0].hiddenRows = [0]
        }
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(result == workbook)
        #expect(violation == .structure)
    }

    @Test("Changes to a table collaboration left unmerged are refused as they're made, others kept and saved")
    func unmergedChanges() throws {
        var document = NumbersDocumentBuilder()
        var patched = NumbersDocumentBuilder.Table(name: "Table 1", rows: [[.text("Item"), .number(1, exponent: 0)]])
        patched.isPatched = true
        document.addSheet("Shared", tables: [patched])
        document.addSheet("Budget", tables: [.init(name: "Table 1", rows: [[.text("Item"), .number(2, exponent: 0)]])])
        let (workbook, source) = try NumbersReader.document(from: document.singleFile())
        let address = CellAddress(a1: "B1")!

        var shared = workbook
        shared.sheets[0][address] = Cell(value: .number(5))
        let (result, violation) = NumbersEditPolicy.reconcile(shared, from: workbook, source: source)
        #expect(result == workbook)
        #expect(violation == .unmergedChanges)
        var renamed = workbook
        renamed.sheets[0].name = "Mine"
        #expect(NumbersEditPolicy.reconcile(renamed, from: workbook, source: source).violation == .unmergedChanges)

        var budget = workbook
        budget.sheets[1][address] = Cell(value: .number(5))
        #expect(NumbersEditPolicy.reconcile(budget, from: workbook, source: source).violation == nil)
        let saved = try NumbersWriter.fileWrapper(for: budget, source: source, existing: nil)
        let reread = try NumbersReader.workbook(from: try #require(saved.regularFileContents))
        #expect(reread.sheets[1][address].value == .number(5))
    }

    @Test("Numbers pivot headers freeze as a unit while pivot results stay protected")
    func pivotHeaders() throws {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Pivot", rows: [
            [.text("Year"), .text("2026")], [.text("Region"), .text("Total")], [.text("West"), .number(3, exponent: 0)]
        ])
        table.isPivot = true
        table.headerRows = 2
        table.headerColumns = 1
        document.addSheet("Sales", tables: [table])
        let (book, source) = try NumbersReader.document(from: document.singleFile())
        var next = book
        next.sheets[0].frozenRows = 1
        #expect(NumbersEditPolicy.violation(in: next, source: source) == .structure)
        next.sheets[0].frozenRows = 2
        next.sheets[0].frozenColumns = 1
        #expect(NumbersEditPolicy.reconcile(next, from: book, source: source).violation == nil)
        let (frozen, saved) = try NumbersReader.document(from: save(next, source))
        #expect(saved.tables[frozen.sheets[0].id]?.isPivot == true)
        #expect(frozen.sheets[0].frozenRows == 2)
        #expect(frozen.sheets[0].frozenColumns == 1)
        var change = frozen
        change.sheets[0][CellAddress(row: 2, column: 1)].value = .number(5)
        #expect(NumbersEditPolicy.violation(in: change, source: saved) == .protectedCell)
        var thaw = frozen
        thaw.sheets[0].frozenRows = 0
        thaw.sheets[0].frozenColumns = 0
        let reopened = try NumbersReader.document(from: save(thaw, saved)).0
        #expect(reopened.sheets[0].frozenRows == 0)
        #expect(reopened.sheets[0].frozenColumns == 0)
    }

    @Test("Only edits touching a pending Numbers tile are refused")
    func pendingTile() throws {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Table", rows: [[.number(2, exponent: 0)]])
        table.rowCount = 257
        table.extraTiles = [1: [(row: 0, cells: [.number(4, exponent: 0)])]]
        table.patchedTiles = [0]
        document.addSheet("Shared", tables: [table])
        let (book, source) = try NumbersReader.document(from: document.singleFile())
        let first = CellAddress(row: 0, column: 0), last = CellAddress(row: 256, column: 0)
        var next = book
        next.sheets[0][last].value = .number(9)
        #expect(NumbersEditPolicy.reconcile(next, from: book, source: source).violation == nil)
        var conflict = next
        conflict.sheets[0][first].value = .number(7)
        let (kept, violation) = NumbersEditPolicy.reconcile(conflict, from: next, source: source)
        #expect(kept == next)
        #expect(violation == .unmergedChanges)
        #expect(NumbersEditPolicy.violation(in: conflict, source: source) == .unmergedChanges)
        #expect(throws: NumbersEditPolicy.Violation.unmergedChanges) { try save(conflict, source) }
        let (reopened, saved) = try NumbersReader.document(from: save(next, source))
        #expect(reopened.sheets[0][first].value == .number(2))
        #expect(reopened.sheets[0][last].value == .number(9))
        #expect(saved.archive.patchedObjects == source.archive.patchedObjects)
        #expect(saved.archive.patchedObjects.count == 1)
        for id in saved.archive.patchedObjects {
            #expect(saved.archive[id]?.message.encoded() == source.archive[id]?.message.encoded())
        }
        var again = reopened
        again.sheets[0][first].value = .number(3)
        #expect(NumbersEditPolicy.violation(in: again, source: saved) == .unmergedChanges)
    }

    @Test("Pending strings protect existing and new text but leave independent numbers editable")
    func pendingDataLists() throws {
        var document = NumbersDocumentBuilder()
        document.patchedTypes = [6005]
        document.addSheet("Shared", tables: [.init(name: "T", rows: [[.text("Pending"), .number(2, exponent: 0)]])])
        let (book, source) = try NumbersReader.document(from: document.singleFile())
        let a = CellAddress(row: 0, column: 0), b = CellAddress(row: 0, column: 1)
        var next = book
        next.sheets[0][b].value = .number(12)
        #expect(NumbersEditPolicy.reconcile(next, from: book, source: source).violation == nil)
        let (reopened, saved) = try NumbersReader.document(from: save(next, source))
        #expect(reopened.sheets[0][b].value == .number(12))
        #expect(saved.archive.patchedObjects == source.archive.patchedObjects)
        var replace = next
        replace.sheets[0][a].value = .number(3)
        #expect(NumbersEditPolicy.violation(in: replace, source: source) == .unmergedChanges)
        var add = next
        add.sheets[0][b].value = .text("New")
        #expect(NumbersEditPolicy.violation(in: add, source: source) == .unmergedChanges)
    }

    @Test("Pending calculation records protect values but allow independent layout changes")
    func unmergedEngine() throws {
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [.init(name: "Table 1", rows: [[.text("Item"), .formula(3)]])])
        document.patchedTypes = [4000]
        let (workbook, source) = try NumbersReader.document(from: document.singleFile())
        var edited = workbook
        edited.sheets[0][CellAddress(a1: "A1")!] = Cell(value: .text("Thing"))
        #expect(NumbersEditPolicy.reconcile(edited, from: workbook, source: source).violation == .unmergedChanges)
        #expect(throws: NumbersEditPolicy.Violation.unmergedChanges) {
            try NumbersWriter.fileWrapper(for: edited, source: source, existing: nil)
        }
        var layout = workbook
        layout.sheets[0].columnWidths[0] = 145
        layout.sheets[0].name = "Planning"
        #expect(NumbersEditPolicy.reconcile(layout, from: workbook, source: source).violation == nil)
        let (reopened, saved) = try NumbersReader.document(from: save(layout, source))
        #expect(reopened.sheets[0].name == "Planning")
        #expect(reopened.sheets[0].columnWidths[0] == 145)
        #expect(saved.archive.patchedObjects == source.archive.patchedObjects)
    }
}

@Suite("Numbers cell storage")
struct NumbersCellStorageTests {
    @Test("Numbers are stored as the shortest decimal that reads back the same", arguments: [
        0.1, 123.45, -5, 1e20, 1.5e-7, 1_200, 0, 46_083.395833333336,
    ])
    func decimal(_ value: Double) {
        #expect(NumbersCellStorage.decimal128(NumbersCellStorage.decimal128(value)) == value)
    }

    @Test("A value's fields are replaced; the rest are written back in flag order")
    func replacing() throws {
        var bytes: [UInt8] = [5, 3, 0, 0, 0, 0, 0x80, 0, 0x28, 0x20, 0, 0]
        bytes += [9, 0, 0, 0] + [4, 0, 0, 0] + [6, 0, 0, 0]
        let storage = try #require(NumbersCellStorage(bytes[...]))
        #expect(storage.field(0x2000) == [6, 0, 0, 0])
        #expect(storage.encoded == bytes)

        let number = storage.replacingValue(with: Cell(value: .number(2))) { _ in 0 }
        #expect(number.type == NumbersCellStorage.CellType.number)
        #expect(number.field(NumbersCellStorage.Field.string) == nil)
        #expect(number.field(0x20) == [4, 0, 0, 0])
        #expect(number.field(0x2000) == [6, 0, 0, 0])
        #expect(number.encoded[6] & 0x80 == 0, "no longer marked as holding a string")
    }
}

@Suite("Numbers rows and columns")
struct NumbersMovingTests {
    /// Item and Amount under a header row, totalled by Numbers' own
    /// `SUM(B2:B3)`, with borders and an identifier for every row and column.
    private func document(protected: Bool = false) throws -> Data {
        let sum = [
            NumbersNodes.relativeRange(columns: 0...0, rows: -2 ... -1),
            NumbersNodes.function("SUM", arguments: 1),
        ]
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.text("Item"), .text("Amount")],
            [.styledText("Rent", style: 77), .number(1_200, exponent: 0)],
            [.text("Food"), .number(300, exponent: 0)],
            [.text("Total"), .formulaNodes(1_500, sum), protected ? .formula(1) : .empty],
        ])
        table.headerRows = 1
        table.hasIdentifiers = true
        table.leftBorders = [1: 1..<3]
        table.topBorders = [3: 0..<2]
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [table])
        return try document.singleFile()
    }

    private func save(_ workbook: Workbook, _ source: NumbersSource) throws -> Data {
        try #require(NumbersWriter.fileWrapper(for: workbook, source: source, existing: nil).regularFileContents)
    }

    private func model(in source: NumbersSource) throws -> ProtobufMessage {
        let table = try #require(source.tables.values.first)
        return try #require(source.archive[table.modelIdentifier]?.message)
    }

    @Test("Numbers border edits split a run and preserve its other cells after a row move")
    func editBorders() throws {
        var (book, source) = try NumbersReader.document(from: document())
        let a = CellAddress(a1: "A2")!, b = CellAddress(a1: "B2")!
        let side = BorderSide(lineStyle: .dashed, colorHex: "FF125678")
        var edited = book
        for address in [a, b] { edited.sheets[0][address].style.borderSides[.bottom] = side }
        let result = NumbersEditPolicy.reconcile(edited, from: book, source: source)
        #expect(result.violation == nil)
        (book, source) = try NumbersReader.document(from: save(result.workbook, source))
        #expect(book.sheets[0][a].style.borderSides[.bottom] == side)
        #expect(book.sheets[0][b].style.borderSides[.bottom] == side)
        book.sheets[0][a].style.borderSides[.bottom] = nil
        book.sheets[0].insertRows(1, at: 1)
        let saved = try NumbersReader.workbook(from: save(book, source))
        #expect(saved.sheets[0][CellAddress(a1: "A3")!].style.borderSides[.bottom] == nil)
        #expect(saved.sheets[0][CellAddress(a1: "B3")!].style.borderSides[.bottom] == side)
    }

    @Test("A row inserted in the middle moves the cells below with everything Numbers stored for them")
    func insertRow() throws {
        var (workbook, source) = try NumbersReader.document(from: document())
        workbook.sheets[0].insertRows(1, at: 2)
        workbook.recalculate()
        #expect(NumbersEditPolicy.violation(in: workbook, source: source) == nil)
        let (reread, saved) = try NumbersReader.document(from: save(workbook, source))

        let sheet = reread.sheets[0]
        #expect(sheet.rowCount == 5)
        #expect(sheet[CellAddress(a1: "A2")!].value == .text("Rent"))
        #expect(sheet[CellAddress(a1: "A3")!].isBlank)
        #expect(sheet[CellAddress(a1: "A4")!].value == .text("Food"))
        #expect(sheet[CellAddress(a1: "B5")!].formula == "SUM(B2:B4)")
        #expect(sheet[CellAddress(a1: "B5")!].value == .number(1_500))
        let table = try #require(saved.tables.values.first)
        let rent = try #require(table.storage[CellAddress(a1: "A2")!].flatMap(NumbersCellStorage.init))
        #expect(rent.field(0x20) == [77, 0, 0, 0], "Rent's cell style stays with it")

        // Rows keep their identifiers; the new one gets its own.
        let model = try model(in: saved)
        let map = try #require(saved.archive[model.message(46)]?.message)
        let uids: [(upper: UInt64, lower: UInt64)] = map.messages(4).map { ($0.uint(2) ?? 0, $0.uint(1) ?? 0) }
        #expect(uids.count == 5)
        let isSorted = zip(uids, uids.dropFirst()).allSatisfy { $0.upper < $1.upper || ($0.upper == $1.upper && $0.lower < $1.lower) }
        #expect(isSorted)
        let forIndex = map.uints(6).map(Int.init), indexFor = map.uints(5).map(Int.init)
        #expect(forIndex.indices.allSatisfy { indexFor[forIndex[$0]] == $0 })
        let food = NumbersDocumentBuilder.identifierUUID(2, row: true)
        #expect(uids[forIndex[3]].lower == food.lower && uids[forIndex[3]].upper == food.upper)

        // Borders: the one down column B splits around the new row, and the
        // one over Total moves down with it.
        let sidecar = try #require(saved.archive[model.message(49)]?.message)
        #expect(sidecar.uint(3) == 5)
        let left = try #require(saved.archive[sidecar.messages(4).first]?.message)
        #expect(left.messages(2).map { [$0.int(1) ?? -1, $0.int(2) ?? -1] } == [[1, 1], [3, 1]])
        let top = try #require(saved.archive[sidecar.messages(6).first]?.message)
        #expect(top.int(1) == 4)
    }

    @Test("A deleted column takes its cells, borders and identifier with it")
    func deleteColumn() throws {
        var (workbook, source) = try NumbersReader.document(from: document())
        workbook.sheets[0].removeColumns(0...0)
        workbook.recalculate()
        let (reread, saved) = try NumbersReader.document(from: save(workbook, source))
        let sheet = reread.sheets[0]
        #expect(sheet.columnCount == 2)
        #expect(sheet[CellAddress(a1: "A2")!].value == .number(1_200))
        #expect(sheet[CellAddress(a1: "A4")!].formula == "SUM(A2:A3)")
        let model = try model(in: saved)
        let sidecar = try #require(saved.archive[model.message(49)]?.message)
        let left = try #require(saved.archive[sidecar.messages(4).first]?.message)
        #expect(left.int(1) == 0)
        let map = try #require(saved.archive[model.message(46)]?.message)
        #expect(map.messages(1).count == 2)
    }

    @Test("Deleting rows a formula reads shrinks its ranges, and is refused whole where a reference would break")
    func deletingWhatFormulasRead() throws {
        let (imported, source) = try NumbersReader.document(from: document())
        var workbook = imported
        workbook.sheets[0][CellAddress(a1: "C3")!] = Cell(value: .empty, formula: "B2*2")
        workbook.recalculate()
        #expect(NumbersEditPolicy.reconcile(workbook, from: imported, source: source).violation == nil)

        var shrunk = workbook
        shrunk.sheets[0].removeRows(2...2)
        shrunk.recalculate()
        let (kept, violation) = NumbersEditPolicy.reconcile(shrunk, from: workbook, source: source)
        #expect(violation == nil)
        #expect(kept.sheets[0][CellAddress(a1: "B3")!].formula == "SUM(B2:B2)")

        // Rent goes, and C3's reference to it with it.
        var broken = workbook
        broken.sheets[0].removeRows(1...1)
        broken.recalculate()
        let (result, refusal) = NumbersEditPolicy.reconcile(broken, from: workbook, source: source)
        #expect(refusal == .formula)
        #expect(result == workbook)
    }

    @Test("Cells keep the formatting they had as rows move, not that of the cell once where they are")
    func formattingMovesWithCells() throws {
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.text("Item")], [.boldText("Rent")], [.richText("Note")],
        ])
        table.headerRows = 1
        table.hasStyles = true
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [table])
        let (workbook, source) = try NumbersReader.document(from: document.singleFile())
        var edited = workbook
        edited.sheets[0].insertRows(1, at: 1)
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(violation == nil)
        // Rent lands where rich text was, whose text formatting can't change.
        #expect(result.sheets[0][CellAddress(a1: "A3")!].style.isBold)
        #expect(result.sheets[0] == edited.sheets[0])
    }

    @Test("A row inserted takes the formatting of the row above, through a save")
    func insertedRowFormatting() throws {
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.text("Item")], [.boldText("Rent")], [.text("Food")],
        ])
        table.headerRows = 1
        table.hasStyles = true
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [table])
        let (workbook, source) = try NumbersReader.document(from: document.singleFile())
        var edited = workbook
        edited.sheets[0].insertRows(1, at: 2)
        #expect(edited.sheets[0][CellAddress(a1: "A3")!].style.isBold)
        #expect(edited.sheets[0][CellAddress(a1: "A3")!].isBlank)
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(violation == nil)
        #expect(result.sheets[0] == edited.sheets[0])

        let (reread, saved) = try NumbersReader.document(from: save(result, source))
        let sheet = reread.sheets[0]
        #expect(sheet[CellAddress(a1: "A3")!].style.isBold)
        #expect(sheet[CellAddress(a1: "A3")!].isBlank)
        #expect(!sheet[CellAddress(a1: "A4")!].style.isBold)
        let stored = try #require(saved.tables.values.first?.storage[CellAddress(a1: "A3")!].flatMap(NumbersCellStorage.init))
        #expect(stored.type == NumbersCellStorage.CellType.empty)
        #expect(stored.field(0x40) == [1, 0, 0, 0])
        let styles = try #require(saved.archive[model(in: saved).message(4)?.message(5)]?.message)
        #expect(styles.messages(3).first { $0.uint(1) == 1 }?.uint(2) == 2, "the bold style counts the new cell")
    }

    @Test("A number entered in a row inserted above or appended below a currency row keeps its currency format on save")
    func insertedRowCurrencyFormatting() throws {
        var yen = ProtobufMessage()
        yen.set(1, uint: NumbersFormats.FormatType.currency)
        yen.set(2, uint: 0)
        yen.set(3, bytes: Array("JPY".utf8))
        yen.set(5, bool: true)
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.text("Item"), .text("Amount")],
            [.text("Rent"), .formattedCurrency(1_200, exponent: 0, format: 1)],
            [.text("Food"), .formattedCurrency(500, exponent: 0, format: 1)],
        ])
        table.headerRows = 1
        table.hasStyles = true
        table.formats = [yen]
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [table])
        let (workbook, source) = try NumbersReader.document(from: document.singleFile())
        let expectedFormat = "\"¥\"#,##0"
        #expect(workbook.sheets[0][CellAddress(a1: "B2")!].style.numberFormat == expectedFormat)

        // Insert a row above the first body row and enter a number.
        var edited = workbook
        edited.sheets[0].insertRows(1, at: 1)
        edited.sheets[0][CellAddress(a1: "B2")!].value = .number(3_400)
        #expect(edited.sheets[0][CellAddress(a1: "B2")!].style.numberFormat == expectedFormat)
        let (reconciled, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(violation == nil)

        let savedData = try save(reconciled, source)
        let (reread, savedSource) = try NumbersReader.document(from: savedData)
        let sheet = reread.sheets[0]
        #expect(sheet[CellAddress(a1: "B2")!].value == .number(3_400))
        #expect(sheet[CellAddress(a1: "B2")!].style.numberFormat == expectedFormat)
        let stored = try #require(savedSource.tables.values.first?.storage[CellAddress(a1: "B2")!].flatMap(NumbersCellStorage.init))
        #expect(stored.type == NumbersCellStorage.CellType.currency)
        #expect(stored.key(of: NumbersFormats.StorageField.currency) == 1)

        // Insert a row above a currency row, save while empty, re-open, then enter a number.
        var emptyInsert = workbook
        emptyInsert.sheets[0].insertRows(1, at: 2)
        let emptySavedData = try save(emptyInsert, source)
        var (rereadEmpty, emptySource) = try NumbersReader.document(from: emptySavedData)
        #expect(rereadEmpty.sheets[0][CellAddress(a1: "B3")!].style.numberFormat == expectedFormat)
        rereadEmpty.sheets[0][CellAddress(a1: "B3")!].value = .number(750)
        let afterEntry = try NumbersReader.workbook(from: save(rereadEmpty, emptySource))
        #expect(afterEntry.sheets[0][CellAddress(a1: "B3")!].value == .number(750))
        #expect(afterEntry.sheets[0][CellAddress(a1: "B3")!].style.numberFormat == expectedFormat)

        // Append a row below the last currency row and enter a number.
        var appended = workbook
        appended.sheets[0].addRows(1)
        appended.sheets[0][CellAddress(a1: "B4")!].value = .number(990)
        let rereadAppended = try NumbersReader.workbook(from: save(appended, source))
        #expect(rereadAppended.sheets[0][CellAddress(a1: "B4")!].value == .number(990))
        #expect(rereadAppended.sheets[0][CellAddress(a1: "B4")!].style.numberFormat == expectedFormat)
    }

    @Test("A row added below the last is formatted like it")
    func appendedRowFormatting() throws {
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.text("Item")], [.text("Rent")], [.boldText("Food")],
        ])
        table.headerRows = 1
        table.hasStyles = true
        var document = NumbersDocumentBuilder()
        document.addSheet("Budget", tables: [table])
        let (workbook, source) = try NumbersReader.document(from: document.singleFile())
        var edited = workbook
        edited.sheets[0].addRows(1)
        edited.sheets[0][CellAddress(a1: "A4")!].value = .text("Fuel")
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(violation == nil)
        let reread = try NumbersReader.workbook(from: save(result, source))
        #expect(reread.sheets[0][CellAddress(a1: "A4")!].value == .text("Fuel"))
        #expect(reread.sheets[0][CellAddress(a1: "A4")!].style.isBold)
    }

    @Test("Deleting rows drops their cells and counts the formulas gone")
    func deleteRows() throws {
        var (workbook, source) = try NumbersReader.document(from: document())
        workbook.sheets[0].removeRows(2...3)
        let (reread, saved) = try NumbersReader.document(from: save(workbook, source))
        #expect(reread.sheets[0].rowCount == 2)
        #expect(reread.sheets[0][CellAddress(a1: "A2")!].value == .text("Rent"))
        let engine = try #require(saved.archive[3]?.message)
        #expect(engine.message(2)?.uint(5) == 0)
    }

    @Test("Moving rows and columns reorders cells, keeps range formulas intact, and saves back to Numbers")
    func moveRowsAndColumns() throws {
        var (workbook, source) = try NumbersReader.document(from: document())
        let id = workbook.sheets[0].id
        let didMoveRow = workbook.moveRows(2...2, on: id, to: 1)
        #expect(didMoveRow)
        #expect(NumbersEditPolicy.reconcile(workbook, from: source.imported, source: source).violation == nil)
        #expect(workbook.sheets[0][CellAddress(a1: "A2")!].value == .text("Food"))
        #expect(workbook.sheets[0][CellAddress(a1: "A3")!].value == .text("Rent"))
        #expect(workbook.sheets[0][CellAddress(a1: "B4")!].formula == "SUM(B2:B3)")
        #expect(workbook.sheets[0][CellAddress(a1: "B4")!].value == .number(1500))

        let (reread, _) = try NumbersReader.document(from: save(workbook, source))
        #expect(reread.sheets[0][CellAddress(a1: "A2")!].value == .text("Food"))
        #expect(reread.sheets[0][CellAddress(a1: "A3")!].value == .text("Rent"))
        #expect(reread.sheets[0][CellAddress(a1: "B4")!].formula == "SUM(B2:B3)")

        var movedHeader = source.imported
        let didMoveHeader = movedHeader.moveRows(2...2, on: id, to: 0)
        #expect(didMoveHeader)
        #expect(NumbersEditPolicy.reconcile(movedHeader, from: source.imported, source: source).violation == .movingCells)

        var movedColumns = source.imported
        let didMoveColumn = movedColumns.moveColumns(1...1, on: id, to: 0)
        #expect(didMoveColumn)
        #expect(movedColumns.sheets[0][CellAddress(a1: "A2")!].value == .number(1200))
        #expect(movedColumns.sheets[0][CellAddress(a1: "B2")!].value == .text("Rent"))
        #expect(movedColumns.sheets[0][CellAddress(a1: "A4")!].formula == "SUM(A2:A3)")
    }

    @Test("Moving cells is refused where something Tables can't move depends on them")
    func refused() throws {
        let (protectedWorkbook, protectedSource) = try NumbersReader.document(from: document(protected: true))
        var edited = protectedWorkbook
        edited.sheets[0].insertRows(1, at: 2)
        #expect(NumbersEditPolicy.reconcile(edited, from: protectedWorkbook, source: protectedSource).violation == .movingCells)

        let (workbook, source) = try NumbersReader.document(from: document())
        var header = workbook
        header.sheets[0].insertRows(1, at: 0)
        #expect(NumbersEditPolicy.reconcile(header, from: workbook, source: source).violation == .movingCells)
        var appended = workbook
        appended.sheets[0].insertRows(1, at: 2)
        appended.sheets[0].insertColumns(1, at: 1)
        #expect(NumbersEditPolicy.reconcile(appended, from: workbook, source: source).violation == nil)
    }

    @Test("A formula Tables can't read keeps cells from moving only in its own table and those it refers to")
    func unreadFormulasHoldTheirTables() throws {
        let rates = MergeOwners.UUID(lower: 0x51, upper: 0x52)
        let budget = MergeOwners.UUID(lower: 0x61, upper: 0x62)
        let other = MergeOwners.UUID(lower: 0x71, upper: 0x72)
        func movable(_ nodes: [ProtobufMessage]?) throws -> [String: Bool] {
            func table(_ uuid: MergeOwners.UUID, _ cell: NumbersDocumentBuilder.Cell = .empty) -> NumbersDocumentBuilder.Table {
                var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [[.number(1, exponent: 0), cell]])
                table.uuid = uuid
                return table
            }
            var document = NumbersDocumentBuilder()
            document.addSheet("Rates", tables: [table(rates)])
            document.addSheet("Budget", tables: [table(budget, nodes.map { .formulaNodes(2, $0) } ?? .formula(2))])
            document.addSheet("Other", tables: [table(other)])
            let (workbook, source) = try NumbersReader.document(from: document.singleFile())
            #expect(source.tables.values.contains { !$0.protectedCells.isEmpty })
            return Dictionary(uniqueKeysWithValues: try workbook.sheets.map { sheet in
                let table = try #require(source.tables[sheet.id]), imported = try #require(source.imported[sheet.id])
                return (sheet.name, NumbersEditPolicy.canMoveCells(in: table, imported: imported, source: source))
            })
        }
        // Tables has no `DUR2DAYS`, so can't read it.
        let unread = NumbersNodes.function("DUR2DAYS", arguments: 1)
        let rateCell = NumbersNodes.cell(column: 0, row: 0, columnAbsolute: true, rowAbsolute: true, table: rates)
        #expect(try movable([rateCell, unread]) == ["Rates": false, "Budget": false, "Other": true])
        #expect(try movable([NumbersNodes.cell(column: -1, row: 0), unread]) == ["Rates": true, "Budget": false, "Other": true])

        // Text naming cells, or a formula with nothing to go on, could refer
        // to any table.
        let text = NumbersNodes.node(NumbersFormula.NodeType.string) { $0.set(6, bytes: Array("A1".utf8)) }
        let indirect = [text, NumbersNodes.function("INDIRECT", arguments: 1), unread]
        #expect(try movable(indirect) == ["Rates": false, "Budget": false, "Other": false])
        #expect(try movable(nil) == ["Rates": false, "Budget": false, "Other": false])
    }
}

@Suite("Numbers hidden rows and columns")
struct NumbersHidingTests {
    private func document() throws -> (Workbook, NumbersSource) {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.text("Item")], [.text("Rent")], [.text("Food")], [.text("Fuel")], [.text("Gas")],
        ])
        table.columnCount = 3
        table.hasIdentifiers = true
        table.hasHiddenStates = true
        table.userHiddenRows = [1]
        table.filteredRows = [3]
        document.addSheet("Budget", tables: [table])
        return try NumbersReader.document(from: document.singleFile())
    }

    private func save(_ workbook: Workbook, _ source: NumbersSource) throws -> Data {
        try #require(NumbersWriter.fileWrapper(for: workbook, source: source, existing: nil).regularFileContents)
    }

    @Test("Numbers quick filters preserve typed values and manual hiding through edits and saves")
    func quickFilters() throws {
        var initial = Workbook()
        for (row, city) in ["East", "North", "West", "East", "West"].enumerated() {
            initial.sheets[0][CellAddress(row: row, column: 0)].value = .text(city)
            initial.sheets[0][CellAddress(row: row, column: 1)].value = .number(Double(row + 1))
        }
        let data = try NumbersWriter.exportWorkbook(initial)
        var (book, source) = try NumbersReader.document(from: data)
        let table = try #require(source.tables[book.sheets[0].id])
        #expect(table.allowsQuickFilters)
        book.sheets[0].hiddenRows.insert(3)
        table.toggleQuickFilter(in: &book.sheets[0])
        book.sheets[0].setFilter(.values(["North", "West"], includesBlanks: true), forColumn: 0)
        book.sheets[0].setFilter(.values(["1", "2", "4", "5"], includesBlanks: true), forColumn: 1)
        for _ in 0..<3 {
            (book, source) = try NumbersReader.document(from: save(book, source))
            #expect(book.sheets[0].hiddenRows == [0, 2, 3])
            #expect(book.sheets[0].autoFilter?.rowsHiddenByHand == [3])
            #expect(book.sheets[0].autoFilter?.numbersExclusions == [0: [.scalar(.text("East"))], 1: [.scalar(.number(3))]])
        }
        let current = try #require(source.tables[book.sheets[0].id])
        let filterID = try #require(current.quickFilterID)
        let rules = try #require(source.archive[filterID]?.message)
        #expect(rules.uints(5) == [0, 1, 2])
        #expect(rules.messages(7).last?.message(1)?.message(7)?.message(1)?.messages(1).first?.message(26)?.uint(1) == 2)
        var edited = book
        edited.sheets[0][CellAddress(row: 0, column: 0)].value = .text("South")
        edited.sheets[0][CellAddress(row: 4, column: 0)].value = .text("East")
        let change = NumbersEditPolicy.reconcile(edited, from: book, source: source)
        #expect(change.violation == nil)
        #expect(change.workbook.sheets[0].hiddenRows == [2, 3, 4])
        (book, source) = try NumbersReader.document(from: save(change.workbook, source))
        #expect(book.sheets[0].hiddenRows == [2, 3, 4])
        book.sheets[0].clearFilterCriteria()
        (book, source) = try NumbersReader.document(from: save(book, source))
        #expect(book.sheets[0].hiddenRows == [3])
        #expect(book.sheets[0].autoFilter?.isFiltering == false)
        let cleared = try #require(source.tables[book.sheets[0].id])
        cleared.toggleQuickFilter(in: &book.sheets[0])
        let removed = try NumbersReader.document(from: save(book, source))
        #expect(removed.workbook.sheets[0].autoFilter == nil)
        #expect(removed.workbook.sheets[0].hiddenRows == [3])
    }

    @Test("Numbers quick filters distinguish dates and durations from numbers with the same value")
    func typedQuickFilters() throws {
        var initial = Workbook()
        let date = CellAddress(row: 0, column: 0), duration = CellAddress(row: 1, column: 0)
        let value = NumbersCellStorage.epochSerial
        initial.sheets[0][date].value = .number(value)
        initial.sheets[0][date].style.numberFormat = NumberFormatPreset.date.code
        initial.sheets[0][duration].value = .number(0.5)
        initial.sheets[0][duration].style.numberFormat = NumbersCellStorage.durationFormat
        initial.sheets[0][CellAddress(row: 2, column: 0)].value = .number(value)
        initial.sheets[0][CellAddress(row: 3, column: 0)].value = .boolean(true)
        let data = try NumbersWriter.exportWorkbook(initial)
        var (book, source) = try NumbersReader.document(from: data)
        let table = try #require(source.tables[book.sheets[0].id])
        table.toggleQuickFilter(in: &book.sheets[0])
        let number = AutoFilter.text(of: book.sheets[0][CellAddress(row: 2, column: 0)])
        book.sheets[0].setFilter(.values([number], includesBlanks: true), forColumn: 0)
        let saved = try NumbersReader.document(from: save(book, source)).workbook
        #expect(saved.sheets[0].hiddenRows == [0, 1, 3])
        #expect(saved.sheets[0].autoFilter?.numbersExclusions?[0] == [.date(value), .duration(0.5), .scalar(.boolean(true))])
    }

    @Test("Numbers preserves both hide flags on a locked row and skips filtered values in SUBTOTAL")
    func lockedFilter() throws {
        var builder = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Amounts", rows: [
            [.text("Amount")], [.number(10, exponent: 0)], [.number(20, exponent: 0)], [.number(30, exponent: 0)], [],
        ])
        table.hasIdentifiers = true
        table.hasHiddenStates = true
        table.userHiddenRows = [1, 2]
        table.filteredRows = [2]
        builder.addSheet("Costs", tables: [table])
        var (book, source) = try NumbersReader.document(from: builder.singleFile())
        #expect(source.tables[book.sheets[0].id]?.allowsQuickFilters == false)
        book.sheets[0].hiddenRows.insert(3)
        (book, source) = try NumbersReader.document(from: save(book, source))
        #expect(source.tables[book.sheets[0].id]?.hidden.alsoHiddenByHand == [2])
        #expect(CalculationEngine.preview(formula: "SUBTOTAL(9,A2:A4)", in: book, sheetIndex: 0) == .number(40))
        #expect(CalculationEngine.preview(formula: "SUBTOTAL(109,A2:A4)", in: book, sheetIndex: 0) == .number(0))
    }

    @Test("Rows and columns are hidden and shown by their UUIDs, leaving filtered ones be")
    func hidesAndShows() throws {
        let (workbook, source) = try document()
        var edited = workbook
        edited.sheets[0].setRows(1...1, hidden: false)
        edited.sheets[0].setRows(2...2, hidden: true)
        edited.sheets[0].setColumns(0...0, hidden: true)
        #expect(NumbersEditPolicy.violation(in: edited, source: source) == nil)

        let (reread, rereadSource) = try NumbersReader.document(from: save(edited, source))
        let sheet = reread.sheets[0]
        #expect(sheet.hiddenRows == [2, 3])
        #expect(sheet.hiddenColumns == [0])
        #expect(rereadSource.tables[sheet.id]?.hidden.lockedRows == [3])
        #expect(sheet[CellAddress(a1: "A3")!].value == .text("Food"))
    }

    @Test("Hidden rows are listed in UUID order with nothing left for those shown again")
    func listsStatesInOrder() throws {
        let (workbook, source) = try document()
        var edited = workbook
        edited.sheets[0].hiddenRows = [0, 2, 3, 4]
        let (_, rereadSource) = try NumbersReader.document(from: save(edited, source))
        let table = try #require(rereadSource.tables.values.first)
        let model = try #require(rereadSource.archive[table.modelIdentifier]?.message)
        let states = try #require(model.message(70)?.messages(2).first?.message(3)?.messages(2))
        let uids = states.compactMap { MergeOwners.UUID($0.message(1)) }
        #expect(uids.count == 4)
        #expect(uids == uids.sorted { ($0.upper, $0.lower) < ($1.upper, $1.lower) })
        #expect(!uids.contains(table.rowIdentifiers[1]))
    }

    @Test("Rows hidden by a filter, new rows, and tables without hidden states can't be changed", arguments: [
        "showFiltered", "hideNew", "noStates",
    ])
    func refuses(_ change: String) throws {
        var (workbook, source) = try document()
        if change == "noStates" {
            var document = NumbersDocumentBuilder()
            var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [[.text("Item")], [.text("Rent")]])
            table.hasIdentifiers = true
            document.addSheet("Budget", tables: [table])
            (workbook, source) = try NumbersReader.document(from: document.singleFile())
        }
        var edited = workbook
        switch change {
        case "showFiltered": edited.sheets[0].setRows(3...3, hidden: false)
        case "hideNew":
            edited.sheets[0].addRows(1)
            edited.sheets[0].setRows(5...5, hidden: true)
        default: edited.sheets[0].setRows(0...0, hidden: true)
        }
        #expect(NumbersEditPolicy.reconcile(edited, from: workbook, source: source).violation == .structure)
    }
}

@Suite("Numbers formatting")
struct NumbersFormattingTests {
    private func document() throws -> (Workbook, NumbersSource) {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [
            [.text("Item"), .text("Amount")], [.boldText("Rent"), .text("Food")], [.text("Fuel"), .text("Gas")],
        ])
        table.headerRows = 1
        table.hasStyles = true
        document.addSheet("Budget", tables: [table])
        return try NumbersReader.document(from: document.singleFile())
    }

    private func save(_ workbook: Workbook, _ source: NumbersSource) throws -> Data {
        try #require(NumbersWriter.fileWrapper(for: workbook, source: source, existing: nil).regularFileContents)
    }

    private func edit(_ workbook: Workbook, _ reference: String, _ change: (inout CellStyle) -> Void) -> Workbook {
        var workbook = workbook
        let address = CellAddress(a1: reference)!
        var cell = workbook.sheets[0][address]
        change(&cell.style)
        workbook.sheets[0][address] = cell
        return workbook
    }

    /// The style a cell's storage field refers to, through the table's list.
    private func style(_ field: UInt32, at reference: String, in source: NumbersSource) throws -> ProtobufMessage? {
        let table = try #require(source.tables.values.first)
        let storage = try #require(table.storage[CellAddress(a1: reference)!].flatMap(NumbersCellStorage.init))
        guard let key = storage.key(of: field) else { return nil }
        let model = try #require(source.archive[table.modelIdentifier]?.message)
        let list = try #require(source.archive[model.message(4)?.message(5)]?.message)
        let entry = try #require(list.messages(3).first { $0.uint(1) == key })
        return source.archive[entry.message(4)]?.message
    }

    @Test("Cells reset, moved away from, merged over or pasted over blank go back to the table's own style", arguments: [
        "reset", "resetHeader", "move", "merge", "copyBlank",
    ])
    @MainActor func returnsToTableStyle(_ change: String) throws {
        let (workbook, source) = try document()
        let address = CellAddress(a1: change == "resetHeader" ? "B1" : "B3")!
        var styled = workbook
        styled.sheets[0].addRows(2)
        styled.sheets[0][address].style.isItalic = true
        styled.sheets[0][address].style.fontSize = 20
        let id = styled.sheets[0].id, blank = CellAddress(a1: "B5")!
        var edited = styled
        switch change {
        case "move":
            let moved = edited.moveCells(CellRange(start: address, end: address), on: id, to: blank)
            #expect(moved)
        case "merge":
            let range = CellRange(a1Range: "A3:B3")!
            let merged = edited.sheets[0].mergeKeepingFirstCell(range)
            #expect(merged)
            edited.sheets[0].unmerge(range)
        case "copyBlank":
            let copied = edited.moveCells(CellRange(start: blank, end: blank), on: id, to: address, copying: true)
            #expect(copied)
        default:
            let state = EditorState()
            state.select(address)
            state.clearFormatting(in: &edited)
        }
        let (result, violation) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        #expect(violation == nil)
        var typed = result
        typed.sheets[0][address] = CellInputParser.cell(from: "9", replacing: result.sheets[0][address])

        let expected = workbook.sheets[0].clearedStyle(at: address)
        #expect(expected.fontSize == 10)
        let (reread, _) = try NumbersReader.document(from: save(typed, source))
        let cell = reread.sheets[0][address]
        #expect(cell.value == .number(9))
        #expect(NumbersStyles.TextFormat(cell.style) == NumbersStyles.TextFormat(expected))
        #expect(NumbersStyles.CellFormat(cell.style) == NumbersStyles.CellFormat(expected))
    }

    @Test("A cell given the look of Tables' default on purpose keeps it")
    func choosesDefaultStyle() throws {
        let (workbook, source) = try document()
        let edited = edit(workbook, "B3") { $0 = .default }
        let (result, _) = NumbersEditPolicy.reconcile(edited, from: workbook, source: source)
        let (reread, _) = try NumbersReader.document(from: save(result, source))
        let style = reread.sheets[0][CellAddress(a1: "B3")!].style
        #expect(style.fontSize == CellStyle.default.fontSize)
        #expect(style.fontName == CellStyle.default.fontName)
    }

    @Test("Bold, italic, colours, size and alignment are saved as variations of the cell's styles")
    func formats() throws {
        let (workbook, source) = try document()
        var edited = edit(workbook, "B2") {
            $0.isBold = true
            $0.isItalic = true
            $0.isUnderlined = true
            $0.isStruckThrough = true
            $0.fontSize = 14
            $0.fontName = "Courier"
            $0.indent = 3
            $0.textColorHex = "FF0000FF"
            $0.horizontalAlignment = .center
            $0.fillColorHex = "FFFF0000"
            $0.verticalAlignment = .bottom
            $0.wrapsText = false
        }
        edited = NumbersEditPolicy.reconcile(edited, from: workbook, source: source).workbook
        #expect(NumbersEditPolicy.violation(in: edited, source: source) == nil)

        let (reread, rereadSource) = try NumbersReader.document(from: save(edited, source))
        let style = reread.sheets[0][CellAddress(a1: "B2")!].style
        #expect(style.isBold && style.isItalic && style.isUnderlined && style.isStruckThrough)
        #expect(style.fontSize == 14)
        #expect(style.fontName == "Courier")
        #expect(style.indent == 3)
        #expect(style.textColorHex == "FF0000FF")
        #expect(style.horizontalAlignment == .center)
        #expect(style.fillColorHex == "FFFF0000")
        #expect(style.verticalAlignment == .bottom)
        #expect(!style.wrapsText)
        #expect(reread.sheets[0][CellAddress(a1: "B2")!].value == .text("Food"))
        #expect(reread.sheets[0][CellAddress(a1: "A2")!].style.isBold, "others keep theirs")

        let text = try #require(try self.style(NumbersStyles.Field.textStyle, at: "B2", in: rereadSource))
        let base = try #require(text.message(1))
        #expect(base.bool(4), "a variation")
        let root = try #require(base.message(3)?.uint(1))
        #expect(rereadSource.archive[root]?.message.message(1)?.string(1) == "Body", "of the body's text style")
        let sheet = try #require(rereadSource.archive[base.message(5)]?.message)
        let made = try #require(rereadSource.archive.identifiers(ofType: NumbersStyles.ObjectType.paragraphStyle).max())
        #expect(sheet.messages(1).contains { $0.uint(1) == made }, "listed in the stylesheet")
        #expect(sheet.messages(5).contains { $0.message(1)?.uint(1) == root && $0.messages(2).contains { $0.uint(1) == made } })
        let cell = try #require(try self.style(NumbersStyles.Field.cellStyle, at: "B2", in: rereadSource))
        #expect(cell.message(1)?.bool(4) == true)
    }

    @Test("Cells formatted alike share a variation, Numbers' own where it has one")
    func sharesVariations() throws {
        let (workbook, source) = try document()
        var edited = edit(workbook, "B2") { $0.isItalic = true }
        edited = edit(edited, "B3") { $0.isItalic = true }
        edited = edit(edited, "A3") { $0.isBold = true }
        let (_, rereadSource) = try NumbersReader.document(from: save(edited, source))
        let paragraphStyles = rereadSource.archive.identifiers(ofType: NumbersStyles.ObjectType.paragraphStyle)
        #expect(paragraphStyles.count == source.archive.identifiers(ofType: NumbersStyles.ObjectType.paragraphStyle).count + 1)

        let table = try #require(rereadSource.tables.values.first)
        func key(_ reference: String) -> UInt64? {
            table.storage[CellAddress(a1: reference)!].flatMap(NumbersCellStorage.init)?.key(of: NumbersStyles.Field.textStyle)
        }
        #expect(key("B2") != nil && key("B2") == key("B3"))
        #expect(key("A3") == key("A2"), "the bold Numbers made")
    }

    @Test("Formatting put back to its part's default leaves the cell to it")
    func clears() throws {
        let (workbook, source) = try document()
        var edited = edit(workbook, "A2") { $0.isBold = false }
        edited = edit(edited, "A1") { $0.fillColorHex = nil }
        let (reread, rereadSource) = try NumbersReader.document(from: save(edited, source))
        #expect(!reread.sheets[0][CellAddress(a1: "A2")!].style.isBold)
        #expect(try style(NumbersStyles.Field.textStyle, at: "A2", in: rereadSource) == nil)
        #expect(reread.sheets[0][CellAddress(a1: "A1")!].style.fillColorHex == nil)
        #expect(reread.sheets[0][CellAddress(a1: "B1")!].style.fillColorHex == NumbersDocumentBuilder.headerFill)
    }

    @Test("New styles in the stylesheet are listed as references of the table's list of styles")
    func listsReferences() throws {
        let (workbook, source) = try document()
        let data = try save(edit(workbook, "B2") { $0.isItalic = true }, source)
        let (_, rereadSource) = try NumbersReader.document(from: data)
        let made = try #require(rereadSource.archive.identifiers(ofType: NumbersStyles.ObjectType.paragraphStyle).max())
        let metadataIdentifier = try #require(rereadSource.archive.identifiers(ofType: NumbersReader.ObjectType.packageMetadata).first)
        let metadata = try #require(rereadSource.archive[metadataIdentifier]?.message)
        let dataLists = try #require(metadata.messages(3).first { $0.string(2) == "Tables/DataList" })
        #expect(dataLists.messages(6).contains { $0.uint(1) == 1 && $0.uint(2) == made })
    }

    @Test("Linear fills keep their angle, stops and alpha across Numbers export and text edits")
    func gradientFill() throws {
        let gradient = FillGradient(kind: .linear(degree: 90), stops: [
            GradientStop(position: 0, colorHex: "FF204060"),
            GradientStop(position: 0.25, colorHex: "80C02040"),
            GradientStop(position: 1, colorHex: "FFFFFFFF"),
        ])
        let address = CellAddress(row: 1, column: 1)
        var sheet = Worksheet(name: "Fills")
        sheet[address].style.fillGradient = gradient
        let data = try NumbersWriter.exportWorkbook(Workbook(sheets: [sheet]))
        let (book, source) = try NumbersReader.document(from: data)
        #expect(book.sheets[0][address].style.fillGradient == gradient)
        let font = edit(book, "B2") { $0.fontName = "Arial" }
        let (edited, saved) = try NumbersReader.document(from: save(font, source))
        #expect(edited.sheets[0][address].style.fillGradient == gradient)
        let solid = edit(edited, "B2") { $0.setSolidFill("FF112233") }
        let (again, _) = try NumbersReader.document(from: save(solid, saved))
        #expect(again.sheets[0][address].style.fillGradient == nil)
        #expect(again.sheets[0][address].style.fillColorHex == "FF112233")
    }

    @Test("A border around an unread formula never rewrites its storage")
    func borderOnProtectedFormula() throws {
        var document = NumbersDocumentBuilder()
        var table = NumbersDocumentBuilder.Table(name: "Table 1", rows: [[.formula(42)]])
        table.hasStyles = true
        document.addSheet("Formulas", tables: [table])
        let (book, source) = try NumbersReader.document(from: document.singleFile())
        let a = CellAddress(row: 0, column: 0)
        let original = try #require(source.tables.values.first)
        try #require(original.protectedCells.contains(a))
        let side = BorderSide(lineStyle: .dashed, colorHex: "FF204060")
        let edited = edit(book, "A1") { $0.borderSides[.top] = side }
        let checked = NumbersEditPolicy.reconcile(edited, from: book, source: source)
        #expect(checked.violation == nil)
        let (again, saved) = try NumbersReader.document(from: save(checked.workbook, source))
        #expect(again.sheets[0][a].style.borderSides[.top] == side)
        #expect(saved.tables.values.first?.storage[a] == original.storage[a])
        var replaced = edited
        replaced.sheets[0][a].value = .number(17)
        #expect(NumbersEditPolicy.violation(in: replaced, source: source) == .protectedCell)
    }

    @Test("A first border creates linked stroke layers and survives moving and clearing")
    func firstBorders() throws {
        let (workbook, source) = try document()
        let table = try #require(source.tables.values.first)
        #expect(!table.hasStrokes)
        let fontOnly = edit(workbook, "B2") { $0.fontName = "Courier" }
        let (_, unchanged) = try NumbersReader.document(from: save(fontOnly, source))
        #expect(unchanged.archive[table.modelIdentifier]?.message.has(49) == false)
        let line = BorderSide(lineStyle: .mediumDashDot, colorHex: "FF123456")
        var edited = edit(fontOnly, "B2") { $0.borderSides[.bottom] = line }
        edited = edit(edited, "A2") { $0.borderSides[.bottom] = line }
        edited.sheets[0].insertRows(1, at: 1)
        let (book, saved) = try NumbersReader.document(from: save(edited, source))
        let model = try #require(saved.archive[table.modelIdentifier])
        let owner = try #require(model.message.message(49)?.uint(1))
        let layer = try #require(saved.archive[owner]?.message.message(7)?.uint(1))
        #expect(saved.archive.messageInfo(for: table.modelIdentifier)?.uints(5).contains(owner) == true)
        #expect(saved.archive.messageInfo(for: owner)?.uints(5).contains(layer) == true)
        #expect(saved.archive[layer]?.message.message(2)?.int(2) == 2)
        let a = CellAddress(row: 2, column: 0), b = CellAddress(row: 2, column: 1)
        #expect(book.sheets[0][a].style.borderSides[.bottom] == line)
        #expect(book.sheets[0][b].style.fontName == "Courier")
        let cleared = edit(book, "A3") { $0.borderSides = [:] }
        let (again, next) = try NumbersReader.document(from: save(cleared, saved))
        #expect(again.sheets[0][a].style.borderSides.isEmpty)
        #expect(again.sheets[0][b].style.borderSides[.bottom] == line)
        #expect(next.archive.identifiers(ofType: 6305) == [owner])
    }

    @Test("Formatting Numbers can't be given is put back, keeping what it can")
    func keepsWhatCanBeSaved() throws {
        let (workbook, source) = try document()
        let edited = edit(workbook, "B2") {
            $0.isBold = true
            $0.fontName = "Courier"
            $0.borders = .all
            $0.textRotation = 30
        }
        let result = NumbersEditPolicy.reconcile(edited, from: workbook, source: source).workbook
        let style = result.sheets[0][CellAddress(a1: "B2")!].style
        #expect(style.isBold)
        #expect(style.fontName == "Courier")
        #expect(style.borders == .all)
        #expect(style.textRotation == 0)
    }

    @Test("Only the formatting a table can keep is offered for it")
    func offeredFormatting() throws {
        var table = try #require(document().1.tables.values.first)
        #expect(NumbersEditPolicy.formatting(in: table) == [.numberFormats, .styles, .fonts, .indents, .merging, .borders])
        table.hasStrokeReference = true
        #expect(!NumbersEditPolicy.formatting(in: table).contains(.borders))
        table.canFormat = false
        #expect(NumbersEditPolicy.formatting(in: table) == [.numberFormats, .merging])
        table.hasUnmergedChanges = true
        #expect(NumbersEditPolicy.formatting(in: table).isEmpty)
        table.hasUnmergedChanges = false
        table.isPivot = true
        #expect(NumbersEditPolicy.formatting(in: table).isEmpty)
    }

    @Test("Formatting made through the editor is saved where it's offered, and not made where it isn't")
    @MainActor
    func formattingThroughTheEditor() throws {
        let (workbook, source) = try document()
        let table = try #require(source.tables.values.first)
        let state = EditorState()
        state.activeSheetID = workbook.sheets[0].id
        state.formatting = NumbersEditPolicy.formatting(in: table)
        state.select(CellAddress(a1: "B2")!, in: workbook.sheets[0])
        var edited = workbook
        state.toggleBold(in: &edited)
        state.applyStyle(in: &edited) { $0.fillColorHex = "FFFF0000" }
        edited = NumbersEditPolicy.reconcile(edited, from: workbook, source: source).workbook
        let style = try NumbersReader.document(from: save(edited, source)).0.sheets[0][CellAddress(a1: "B2")!].style
        #expect(style.isBold && style.fillColorHex == "FFFF0000")

        state.formatting = .numberFormats
        var unformattable = workbook
        state.toggleBold(in: &unformattable)
        #expect(unformattable == workbook)
        state.applyStyle(in: &unformattable) { $0.numberFormat = NumberFormatPreset.percent.code }
        #expect(unformattable.sheets[0][CellAddress(a1: "B2")!].style.numberFormat == NumberFormatPreset.percent.code)

        state.formatting = []
        var plain = workbook
        state.applyStyle(in: &plain) { $0.numberFormat = NumberFormatPreset.percent.code }
        #expect(plain == workbook)
    }

    @Test("Delimited text offers no formatting, and other workbooks all of it")
    func documentFormatting() {
        var document = TablesDocument(workbook: Workbook(sheets: [Worksheet(name: "Sheet1")]))
        let sheet = document.workbook.sheets[0].id
        #expect(document.formatting(in: sheet) == .all)
        document.isPlainText = true
        #expect(document.formatting(in: sheet).isEmpty)
    }
}
