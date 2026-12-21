import Foundation

extension NumbersSource {
    public var allowsArrangingCanvases: Bool {
        !hasLinkedContent && !tables.values.contains { $0.hasUnmergedChanges || $0.hasPendingParts || $0.isPivot || $0.infoIdentifier == nil }
            && sheetSidebar != nil
    }

    func matchesCanvases(of workbook: Workbook) -> Bool {
        imported.canvases.count == workbook.canvases.count && zip(imported.canvases, workbook.canvases).allSatisfy {
            $0.id == $1.id && $0.tables.map(\.sheetID) == $1.tables.map(\.sheetID)
        }
    }

    func regrouped(for workbook: Workbook) throws -> NumbersSource {
        let invalid = NumbersEditPolicy.Violation.structure
        guard allowsArrangingCanvases, Set(workbook.canvases.map(\.id)).count == workbook.canvases.count else { throw invalid }
        var pending: [[Worksheet.ID]] = []
        var destinations: [UInt64: [Worksheet.ID]] = [:]
        var placed = Set<Worksheet.ID>()
        for canvas in workbook.canvases {
            let ids = canvas.tables.map(\.sheetID)
            guard ids.count > 1, let first = ids.first, let index = workbook.index(of: first),
                  workbook.sheets[index...].prefix(ids.count).map(\.id) == ids,
                  ids.allSatisfy({ placed.insert($0).inserted }) else { throw invalid }
            if let previous = imported.canvases.first(where: { $0.id == canvas.id }),
               let anchor = previous.tables.first, let id = tables[anchor.sheetID]?.sheetIdentifier {
                destinations[id] = ids
            } else { pending.append(ids) }
        }
        pending += workbook.sheets.filter { !placed.contains($0.id) }.map { [$0.id] }
        var missing: [[Worksheet.ID]] = []
        for group in pending {
            guard let first = group.first, let sheet = tables[first]?.sheetIdentifier else { throw invalid }
            if destinations[sheet] == nil { destinations[sheet] = group }
            else { missing.append(group) }
        }
        var base = self
        if !missing.isEmpty {
            guard let data = NumbersTemplate.data else { throw invalid }
            let template = IWAArchive(entries: Dictionary(try ZipArchive.orderedEntries(in: data), uniquingKeysWith: { _, last in last }))
            var builder = NumbersSheetTemplate(archive: template, destination: archive)
            try builder.populate(missing.compactMap { $0.first.flatMap { imported[$0] } }, emptySheets: true)
            let expanded = builder.entries(from: entries)
            let next = IWAArchive(entries: Dictionary(expanded, uniquingKeysWith: { _, last in last }))
            guard let refs = next[NumbersReader.documentIdentifier]?.message.messages(1) else { throw invalid }
            for (ref, group) in zip(refs.suffix(missing.count), missing) {
                guard let id = ref.uint(1), archive[id] == nil else { throw invalid }
                destinations[id] = group
            }
            base = NumbersSource(layout: layout, entries: expanded, package: package, archive: next, tables: tables, imported: imported)
        }
        var editor = NumbersSheetRemoval(source: base, sheets: [])
        let updated = try editor.regroup(destinations)
        let read = try NumbersReader.document(entries: updated, layout: layout, package: package).source
        guard read.tables.count == tables.count else { throw invalid }
        var baseline = imported
        baseline.sheets = []
        var mapped: [Worksheet.ID: Table] = [:]
        var ids: [Worksheet.ID: Worksheet.ID] = [:]
        var offsets: [UInt64: Int] = [:]
        for sheet in read.imported.sheets {
            guard let table = read.tables[sheet.id], let owner = table.sheetIdentifier, let group = destinations[owner],
                  let id = group.dropFirst(offsets[owner, default: 0]).first, var original = imported[id],
                  table.modelIdentifier == tables[id]?.modelIdentifier, table.uuid == tables[id]?.uuid else { throw invalid }
            offsets[owner, default: 0] += 1
            if table.sharesSheet, let alias = workbook[id]?.name { original.name = alias }
            baseline.sheets.append(original)
            ids[sheet.id] = id
            mapped[id] = table
        }
        baseline.canvases = try workbook.canvases.map { target in
            guard var canvas = read.imported.canvases.first(where: { ids[$0.tables[0].sheetID] == target.tables[0].sheetID }),
                  canvas.tables.compactMap({ ids[$0.sheetID] }) == target.tables.map(\.sheetID) else { throw invalid }
            canvas.id = target.id
            for i in canvas.tables.indices { canvas.tables[i].sheetID = target.tables[i].sheetID }
            return canvas
        }
        return NumbersSource(layout: layout, entries: updated, package: package, archive: read.archive,
                             tables: mapped, imported: baseline, hasLinkedContent: hasLinkedContent, features: read.features)
    }
}
