import Foundation

struct NumbersSheetRemoval {
    typealias Message = ProtobufMessage
    typealias Violation = NumbersEditPolicy.Violation
    let source: NumbersSource
    let sheets: Set<Worksheet.ID>
    private var archive: IWAArchive { source.archive }
    private var removed = Set<UInt64>()
    private var changes: [UInt64: Message] = [:]
    private var paths = Set<String>()

    init(source: NumbersSource, sheets: Set<Worksheet.ID>) {
        self.source = source
        self.sheets = sheets
    }

    static func canRemove(_ ids: Set<Worksheet.ID>, from workbook: Workbook) -> Bool {
        let names = Set(workbook.sheets.filter { ids.contains($0.id) }.map { $0.name.lowercased() })
        let calculator = CalculationEngine(workbook: workbook)
        for (index, sheet) in workbook.sheets.enumerated() where !ids.contains(sheet.id) {
            for (address, cell) in sheet.cells {
                guard let formula = cell.formula else { continue }
                guard let root = try? FormulaParser.parseSyntax(formula) else { return false }
                var pending = [root]
                while let syntax = pending.popLast() {
                    switch syntax.node {
                    case .reference(let target, _), .range(let target, _, _), .definedName(let target, _):
                        if let target, names.contains(target.lowercased()) { return false }
                    case .call(let name, _) where name.uppercased() == "INDIRECT":
                        guard let resolved = calculator.resolvedReference(syntax.node, sheetIndex: index, at: address),
                              !names.contains((resolved.sheet ?? sheet.name).lowercased()) else { return false }
                    case .sheetSpan, .structured: return false
                    default: break
                    }
                    pending.append(contentsOf: syntax.children)
                }
            }
        }
        return true
    }

    private func unique(_ type: Int) throws -> UInt64 {
        let ids = archive.identifiers(ofType: type)
        guard ids.count == 1, let id = ids.first else { throw Violation.structure }
        return id
    }

    private mutating func collect(_ roots: [UInt64]) throws {
        var pending = roots
        let shared: Set<Int> = [212, 2022, 2023, 2025, 6003, 6004, 12050]
        while let id = pending.popLast() {
            guard let object = archive[id] else { throw Violation.structure }
            guard !shared.contains(object.type), removed.insert(id).inserted else { continue }
            guard object.path == "Index/Document.iwa" || object.path.hasPrefix("Index/CalculationEngine")
                    || object.path.hasPrefix("Index/Tables/") else { throw Violation.structure }
            paths.insert(object.path)
            pending += archive.messageInfo(for: id)?.uints(5) ?? []
        }
    }

    mutating func entries() throws -> [(path: String, data: Data)] {
        let documentID = NumbersReader.documentIdentifier
        let engineID = try unique(NumbersReader.ObjectType.calculationEngine)
        let targets = sheets.compactMap { source.tables[$0] }
        let ids = Set(targets.compactMap(\.sheetIdentifier))
        let uuids = Set(targets.compactMap(\.uuid))
        let survivors = source.tables.filter { !sheets.contains($0.key) }
        guard !source.hasLinkedContent, !survivors.isEmpty, !survivors.values.contains(where: \.isPivot),
              ids.count == sheets.count, uuids.count == sheets.count,
              targets.allSatisfy({ !$0.sharesSheet && !$0.isPivot && !$0.hasUnmergedChanges }),
              let sidebarID = source.sheetSidebar, var sidebar = archive[sidebarID]?.message,
              var document = archive[documentID]?.message,
              let replacement = source.imported.sheets.compactMap({ survivors[$0.id] }).first,
              let replacementSheet = replacement.sheetIdentifier, let replacementInfo = replacement.infoIdentifier
        else { throw Violation.structure }
        guard Self.canRemove(sheets, from: source.imported),
              survivors.values.allSatisfy({ $0.protectedReferences?.isDisjoint(with: uuids) == true })
        else { throw Violation.referencedSheet }
        var roots = Array(ids)
        for ref in sidebar.messages(2) {
            if let id = ref.uint(1), let sheet = archive[id]?.message.message(3)?.uint(1), ids.contains(sheet) {
                roots.append(id)
            }
        }
        guard roots.count == sheets.count * 2 else { throw Violation.structure }
        var owners = Set<UInt64>()
        var ownerIDs = Set<UInt64>()
        var count = sheets.count
        for id in archive.identifiers(ofType: NumbersReader.ObjectType.formulaOwnerDependencies) {
            guard let owner = archive[id]?.message, let uuid = MergeOwners.UUID(owner.message(1)),
                  let kind = owner.uint(3), let number = owner.uint(2) else { throw Violation.structure }
            // Numbers offsets each auxiliary owner's UUID from its table by the owner kind.
            let base = MergeOwners.UUID(lower: uuid.lower &- (kind == 1 ? 0 : kind), upper: uuid.upper)
            guard uuids.contains(base) else { continue }
            owners.insert(id)
            ownerIDs.insert(number)
            count += owner.message(4)?.messages(1).count ?? 0
        }
        try collect(roots + owners)
        guard targets.allSatisfy({ removed.contains($0.modelIdentifier) }),
              !survivors.values.contains(where: { removed.contains($0.modelIdentifier) }),
              removed.isDisjoint(with: [documentID, sidebarID, engineID]) else { throw Violation.structure }
        for (id, object) in archive.objects where !removed.contains(id) && ![documentID, sidebarID, engineID].contains(id) {
            guard removed.isDisjoint(with: archive.messageInfo(for: id)?.uints(5) ?? []) else { throw Violation.structure }
            if object.type == 4008 || object.type == 4009 {
                let records = object.type == 4008 ? object.message.message(4)?.messages(1) ?? [] : object.message.messages(4)
                for record in records {
                    guard ownerIDs.isDisjoint(with: record.message(6)?.uints(5) ?? []) else { throw Violation.referencedSheet }
                }
            }
            if object.path.contains("ViewState"), [12028, 3045, 3061].contains(object.type) {
                let field = object.type == 3061 ? 2 : 1
                var message = object.message
                if var ref = message.message(field), let value = ref.uint(1), removed.contains(value) {
                    ref.set(1, uint: object.type == 12028 ? replacementSheet : replacementInfo)
                    message.set(field, message: ref)
                    changes[id] = message
                }
            }
        }
        sidebar.set(2, messages: keeping(sidebar.messages(2)))
        document.set(1, messages: keeping(document.messages(1)))
        changes[sidebarID] = sidebar
        changes[documentID] = document
        try updateEngine(engineID, owners: owners, ownerIDs: ownerIDs, count: count, uuids: uuids)
        try updateHeaders(uuids)
        try updateMetadata()
        guard removed.isDisjoint(with: archive.patchedObjects), archive.patchedObjects.isDisjoint(with: changes.keys)
        else { throw Violation.unmergedChanges }
        paths.formUnion(changes.keys.compactMap { archive[$0]?.path })
        let retained = Set(archive.objects.compactMap { removed.contains($0.key) ? nil : $0.value.path })
        return source.entries.compactMap { entry in
            guard paths.contains(entry.path) else { return entry }
            guard retained.contains(entry.path) else { return nil }
            return (entry.path, archive.data(for: entry.path, changing: changes, removing: removed))
        }
    }

    private func keeping(_ references: [Message]) -> [Message] {
        references.filter { !removed.contains($0.uint(1) ?? 0) }
    }

    private mutating func updateEngine(
        _ id: UInt64, owners: Set<UInt64>, ownerIDs: Set<UInt64>, count: Int, uuids: Set<MergeOwners.UUID>
    ) throws {
        guard var engine = archive[id]?.message, var tracker = engine.message(2), var map = tracker.message(3),
              let total = tracker.uint(5), total >= UInt64(count),
              Set(archive.messageInfo(for: id)?.uints(5) ?? []).intersection(removed) == owners else { throw Violation.structure }
        let entries = map.messages(1)
        let kept = entries.filter { !ownerIDs.contains($0.uint(1) ?? 0) }
        guard entries.count - kept.count == owners.count else { throw Violation.structure }
        map.set(1, messages: kept)
        tracker.set(3, message: map)
        tracker.set(5, uint: total - UInt64(count))
        tracker.set(6, messages: keeping(tracker.messages(6)))
        engine.set(2, message: tracker)
        if var ranges = engine.message(7) {
            ranges.set(1, messages: ranges.messages(1).filter { item in
                !uuids.contains(where: { $0 == MergeOwners.UUID(item.message(1)) })
            })
            engine.set(7, message: ranges)
        }
        changes[id] = engine
        if let listID = engine.message(15)?.uint(1), var list = archive[listID]?.message, var set = list.message(1) {
            var entries: [Message] = []
            for entry in set.messages(1) {
                guard let start = entry.uint(1) else { throw Violation.structure }
                let end = entry.uint(2) ?? start
                guard end >= start else { throw Violation.structure }
                let excluded = ownerIDs.filter { start <= $0 && $0 <= end }.sorted()
                if excluded.isEmpty { entries.append(entry); continue }
                var first = start
                for number in excluded {
                    if number > first { entries.append(interval(first, number - 1)) }
                    guard number < UInt64.max else { throw Violation.structure }
                    first = number + 1
                }
                if first <= end { entries.append(interval(first, end)) }
            }
            set.set(1, messages: entries)
            list.set(1, message: set)
            changes[listID] = list
        }
    }

    private func interval(_ start: UInt64, _ end: UInt64) -> Message {
        var entry = Message()
        entry.set(1, uint: start)
        if start != end { entry.set(2, uint: end) }
        return entry
    }

    private mutating func updateHeaders(_ uuids: Set<MergeOwners.UUID>) throws {
        let managerID = try unique(6366)
        guard var manager = archive[managerID]?.message else { throw Violation.structure }
        var rows = Set<UInt64>()
        let tables = manager.messages(3).filter { item in
            guard let uuid = MergeOwners.UUID(item.message(1)), uuids.contains(uuid),
                  let row = item.message(2)?.uint(3) else { return true }
            rows.insert(row)
            return false
        }
        guard rows.count == uuids.count else { throw Violation.structure }
        manager.set(3, messages: tables)
        changes[managerID] = manager
        func keep(_ record: Message) -> Bool { record.uint(1) != 1 || !rows.contains(record.uint(2) ?? 0) }
        guard let id = archive.identifiers(ofType: 4008).first(where: { archive[$0]?.message.uint(3) == 200 }),
              var owner = archive[id]?.message, var records = owner.message(4) else { throw Violation.structure }
        records.set(1, messages: records.messages(1).filter(keep))
        owner.set(4, message: records)
        changes[id] = owner
        for tileID in archive.messageInfo(for: id)?.uints(5) ?? [] where archive[tileID]?.type == 4009 {
            guard var tile = archive[tileID]?.message else { throw Violation.structure }
            tile.set(4, messages: tile.messages(4).filter(keep))
            changes[tileID] = tile
        }
    }

    private mutating func updateMetadata() throws {
        let id = try unique(NumbersReader.ObjectType.packageMetadata)
        guard var metadata = archive[id]?.message, (metadata.uint(8) ?? 0) < UInt64.max else { throw Violation.structure }
        let token = (metadata.uint(8) ?? 0) + 1
        metadata.set(8, uint: token)
        var components = keeping(metadata.messages(3))
        for index in components.indices {
            var part = components[index]
            let refs = keeping(part.messages(6)).filter { !removed.contains($0.uint(2) ?? 0) }
            let objects = keeping(part.messages(11))
            if refs.count != part.messages(6).count || objects.count != part.messages(11).count
                || part.uint(1).flatMap({ changes[$0] }) != nil {
                part.set(6, messages: refs)
                part.set(11, messages: objects)
                part.set(12, uint: token)
                components[index] = part
            }
        }
        metadata.set(3, messages: components)
        changes[id] = metadata
    }
}
