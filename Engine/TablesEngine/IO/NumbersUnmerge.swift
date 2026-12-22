import Foundation

struct NumbersUnmerge {
    typealias Message = ProtobufMessage
    typealias Violation = NumbersEditPolicy.Violation

    private(set) var changes: [UInt64: Message] = [:]
    private let indices: Set<UInt64>
    private let ownerID: UInt64

    init(removing ranges: Set<CellRange>, table: NumbersSource.Table, archive: IWAArchive,
         read: (UInt64) -> Message?) throws {
        let invalid = Violation.structure
        guard let base = table.uuid, var model = read(table.modelIdentifier),
              var merge = model.message(47), let uuid = MergeOwners.UUID(words: merge.message(1)),
              var formulas = merge.message(2), let engineID = archive.identifiers(ofType: NumbersReader.ObjectType.calculationEngine).first,
              var engine = read(engineID), var tracker = engine.message(2),
              let count = tracker.uint(5), count >= UInt64(ranges.count),
              let number = tracker.message(3)?.messages(1).first(where: { MergeOwners.UUID(words: $0.message(2)) == base })?.uint(1)
        else { throw invalid }
        let owners = archive.identifiers(ofType: NumbersReader.ObjectType.formulaOwnerDependencies).filter {
            guard let owner = read($0) else { return false }
            return owner.int(3) == MergeOwners.OwnerKind.merge && MergeOwners.UUID(owner.message(1)) == uuid
        }
        guard owners.count == 1, let id = owners.first, var owner = read(id), let ownerID = owner.uint(2),
              MergeOwners.UUID(owner.message(12)) == base, let dependencies = owner.message(5) else { throw invalid }
        self.ownerID = ownerID
        // The merge formula's index is the column of a synthetic cell in row zero.
        var removed = Set<UInt64>()
        var found = Set<CellRange>()
        for record in dependencies.messages(2) {
            guard record.uint(1) == 0, let index = record.uint(2), let ref = record.message(4),
                  ref.uint(1) == number, let rect = ref.message(2),
                  let left = rect.int(1), let top = rect.int(2), let right = rect.int(3), let bottom = rect.int(4)
            else { throw invalid }
            let box = CellRange(start: CellAddress(row: top, column: left), end: CellAddress(row: bottom, column: right))
            if ranges.contains(box) {
                guard removed.insert(index).inserted, found.insert(box).inserted else { throw invalid }
            }
        }
        guard found == ranges else { throw invalid }
        indices = removed
        try prune(&formulas, field: 3, key: 1)
        merge.set(2, message: formulas)
        model.set(47, message: merge)
        changes[table.modelIdentifier] = model
        try pruneRecords(&owner, cells: 4, ranges: 5)
        try pruneTiles(owner.message(13), field: 4, read: read)
        try pruneTiles(owner.message(15), field: 2, read: read)
        if var refs = owner.message(14) {
            try pruneSets(&refs, owner: nil)
            owner.set(14, message: refs)
        }
        changes[id] = owner

        var legacy = tracker.messages(1)
        for i in legacy.indices where MergeOwners.UUID(words: legacy[i].message(1)) == uuid {
            try pruneRecords(&legacy[i], cells: 2, ranges: 3)
        }
        if !legacy.isEmpty { tracker.set(1, messages: legacy) }
        tracker.set(5, uint: count - UInt64(indices.count))
        engine.set(2, message: tracker)
        if var map = engine.message(7) {
            var entries = map.messages(1)
            for i in entries.indices {
                var entry = entries[i]
                entry.set(2, messages: entry.messages(2).filter { ref in
                    ref.uint(2) != ownerID || !matches(ref.message(1), column: 2, row: 3)
                })
                if var refs = entry.message(3) {
                    try pruneSets(&refs, owner: ownerID)
                    entry.set(3, message: refs)
                }
                entries[i] = entry
            }
            map.set(1, messages: entries)
            engine.set(7, message: map)
        }
        changes[engineID] = engine
        guard archive.patchedObjects.isDisjoint(with: changes.keys) else { throw Violation.unmergedChanges }
    }

    private func matches(_ record: Message?, column: Int, row: Int) -> Bool {
        guard let index = record?.uint(column), record?.uint(row) == 0 else { return false }
        return indices.contains(index)
    }

    private func prune(_ message: inout Message, field: Int, key: Int, row: Int? = nil) throws {
        let records = message.messages(field)
        var found = Set<UInt64>()
        var kept: [Message] = []
        for record in records {
            guard let value = record.uint(key), row.map({ record.uint($0) == 0 }) ?? true else { throw Violation.structure }
            if indices.contains(value) {
                guard found.insert(value).inserted else { throw Violation.structure }
            } else { kept.append(record) }
        }
        guard found == indices else { throw Violation.structure }
        message.set(field, messages: kept)
    }

    private func pruneRecords(_ owner: inout Message, cells: Int, ranges: Int) throws {
        guard var records = owner.message(cells), var dependencies = owner.message(ranges) else { throw Violation.structure }
        try prune(&records, field: 1, key: 1, row: 2)
        try prune(&dependencies, field: 2, key: 2, row: 1)
        owner.set(cells, message: records)
        owner.set(ranges, message: dependencies)
    }

    private mutating func pruneTiles(_ tiles: Message?, field: Int, read: (UInt64) -> Message?) throws {
        let refs = tiles?.messages(1) ?? []
        if refs.isEmpty { return }
        var found = Set<UInt64>()
        for ref in refs {
            guard let id = ref.uint(1), var tile = read(id) else { throw Violation.structure }
            let records = tile.messages(field)
            if field == 4, tile.uint(1) != ownerID { throw Violation.structure }
            let kept = try records.filter { record in
                let coordinate = field == 4 ? record : record.message(1)
                let key = field == 4 ? 1 : 2
                guard matches(coordinate, column: key, row: key + 1) else { return true }
                guard let index = coordinate?.uint(key), found.insert(index).inserted else { throw Violation.structure }
                return false
            }
            if kept.count != records.count {
                tile.set(field, messages: kept)
                changes[id] = tile
            }
        }
        guard found == indices else { throw Violation.structure }
    }

    private func pruneSets(_ refs: inout Message, owner: UInt64?) throws {
        var entries: [Message] = []
        for var entry in refs.messages(1) {
            if let owner, entry.uint(1) != owner { entries.append(entry); continue }
            guard var set = entry.message(2) else { throw Violation.structure }
            let kept = try set.messages(1).filter { column in
                guard let value = column.uint(1), indices.contains(value) else { return true }
                let rows = column.message(2)?.messages(1) ?? []
                guard rows.count == 1, rows[0].uint(1) == 0, (rows[0].uint(2) ?? 0) == 0 else { throw Violation.structure }
                return false
            }
            if kept.isEmpty { continue }
            set.set(1, messages: kept)
            entry.set(2, message: set)
            entries.append(entry)
        }
        refs.set(1, messages: entries)
    }
}
