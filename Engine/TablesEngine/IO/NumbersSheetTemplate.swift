import Foundation

// Only the bundled blank workbook has these object IDs and field paths.
struct NumbersSheetTemplate {
    typealias Message = ProtobufMessage
    typealias Addition = (identifier: UInt64, type: Int, message: Message)

    private static let document: UInt64 = 1
    private static let metadata: UInt64 = 2
    private static let sidebar: UInt64 = 907022
    private static let engine: UInt64 = 904977
    private static let headerManager: UInt64 = 904995
    private static let headerOwner: UInt64 = 904984
    private static let headerTile: UInt64 = 905004
    private static let model: UInt64 = 904538
    private static let tableOwner: UInt64 = 904993
    private static let sheetObjects: Set<UInt64> = [
        904475, 904522, 904549, 904611, 904663, 904744, 904841, 904917, 904936, 907024, 907025,
    ]
    private static let sharedObjects: Set<UInt64> = [
        engine, headerOwner, headerTile, headerManager, 905168, 904994, 905007, 905330,
    ]

    let archive: IWAArchive
    private var changes: [UInt64: Message] = [:]
    private var additions: [String: [Addition]] = [:]
    private var infos: [UInt64: Message] = [:]
    private var references: [UInt64: [UInt64]] = [:]
    private var nextID: UInt64
    private let localIDs: [UInt64]

    init(archive: IWAArchive) {
        self.archive = archive
        nextID = archive.largestIdentifier + 1
        localIDs = archive.objects.compactMap { id, object in
            if Self.sheetObjects.contains(id) || object.path.hasPrefix("Index/Tables/") { return id }
            if object.path == "Index/CalculationEngine.iwa" && !Self.sharedObjects.contains(id) { return id }
            return nil
        }.sorted()
    }

    private func original(_ id: UInt64) throws -> Message {
        guard let message = archive[id]?.message else { throw IWAArchive.Failure.corrupt }
        return message
    }

    mutating func populate(_ sheets: [Worksheet], version: String) throws {
        var metadata = try original(Self.metadata)
        guard var revision = metadata.message(2) else { throw IWAArchive.Failure.corrupt }
        revision.set(2, bytes: Array(version.utf8))
        metadata.set(2, message: revision)
        let components = metadata.messages(3)
        var updated = components
        var engine = try original(Self.engine)
        guard var tracker = engine.message(2), var owners = tracker.message(3),
              let base = MergeOwners.UUID(try original(Self.tableOwner).message(1)) else { throw IWAArchive.Failure.corrupt }
        let ownerEntries = owners.messages(1)
        let ownerRefs = tracker.messages(6)
        var ownerID = (ownerEntries.compactMap { $0.uint(1) }.max() ?? 0) + 1
        for (index, sheet) in sheets.enumerated() {
            if index == 0 {
                for id in [Self.model, 904475, 904546, 904616] {
                    changes[id] = Self.sized(try original(id), id: id, sheet: sheet)
                }
                continue
            }
            var ids: [UInt64: UInt64] = [:]
            for id in localIDs {
                ids[id] = nextID
                nextID += 1
            }
            var copy = SheetCopy(ids: ids, base: base)
            for reference in ownerRefs {
                guard let id = reference.uint(1), let newID = ids[id], let oldOwner = archive[id]?.message.uint(2),
                      var entry = ownerEntries.first(where: { $0.uint(1) == oldOwner }) else { continue }
                copy.ownerIDs[oldOwner] = ownerID
                entry.set(1, uint: ownerID)
                entry.modify([2], copy.replaceWords)
                owners.append(1, message: entry)
                ownerID += 1
                var newRef = reference
                newRef.set(1, uint: newID)
                tracker.append(6, message: newRef)
                references[Self.engine, default: []].append(newID)
            }
            let paths = try copy.components(components, updating: &updated)
            for id in localIDs {
                guard let object = archive[id], let newID = ids[id], var info = archive.messageInfo(for: id) else {
                    throw IWAArchive.Failure.corrupt
                }
                var message = Self.sized(object.message, id: id, sheet: sheet)
                copy.remap(&message, id: id, index: index)
                let targets = info.uints(5).map { ids[$0] ?? $0 }
                info.set(5, targets.map { .varint($0) })
                infos[newID] = info
                let path = paths[id] ?? object.path
                additions[path, default: []].append((newID, object.type, message))
            }
            try appendReference(to: Self.document, field: 1, ids: ids)
            try appendReference(to: Self.sidebar, field: 2, ids: ids)
            try addHeaderPrecedent(copy, row: index + 1)
        }
        tracker.set(3, message: owners)
        tracker.set(5, uint: (tracker.uint(5) ?? 0) + UInt64(sheets.count - 1) * 4)
        engine.set(2, message: tracker)
        changes[Self.engine] = engine
        metadata.set(1, uint: nextID - 1)
        metadata.set(3, messages: updated)
        changes[Self.metadata] = metadata
    }

    private mutating func appendReference(to id: UInt64, field: Int, ids: [UInt64: UInt64]) throws {
        var message = try changes[id] ?? original(id)
        guard var reference = message.messages(field).first, let target = reference.uint(1),
              let newID = ids[target] else { throw IWAArchive.Failure.corrupt }
        reference.set(1, uint: newID)
        message.append(field, message: reference)
        references[id, default: []].append(newID)
        changes[id] = message
    }

    private mutating func addHeaderPrecedent(_ copy: SheetCopy, row: Int) throws {
        var manager = try changes[Self.headerManager] ?? original(Self.headerManager)
        guard var table = manager.messages(3).first else { throw IWAArchive.Failure.corrupt }
        table.modify([1], copy.replaceUUID)
        table.modify([2]) { $0.set(3, uint: UInt64(row)) }
        manager.append(3, message: table)
        changes[Self.headerManager] = manager
        var owner = try changes[Self.headerOwner] ?? original(Self.headerOwner)
        var tile = try changes[Self.headerTile] ?? original(Self.headerTile)
        guard var records = owner.message(4), var cell = records.messages(1).first(where: { $0.uint(1) == 1 }) else {
            throw IWAArchive.Failure.corrupt
        }
        cell.set(2, uint: UInt64(row))
        records.append(1, message: cell)
        owner.set(4, message: records)
        tile.append(4, message: cell)
        changes[Self.headerOwner] = owner
        changes[Self.headerTile] = tile
    }

    private static func sized(_ original: Message, id: UInt64, sheet: Worksheet) -> Message {
        var message = original
        switch id {
        case 904475:
            message.set(1, bytes: Array(sheet.name.utf8))
        case model:
            message.set(6, uint: UInt64(sheet.rowCount))
            message.set(7, uint: UInt64(sheet.columnCount))
            let top = max(0, min(5, sheet.frozenRows, sheet.rowCount - 1))
            let left = max(0, min(5, sheet.frozenColumns, sheet.columnCount - 1))
            message.set(9, uint: UInt64(top))
            message.set(10, uint: UInt64(left))
            message.set(12, bool: top > 0)
            message.set(13, bool: left > 0)
        case 904546:
            NumbersWriter.resizeIdentifiers(&message, rows: Array(repeating: nil, count: sheet.rowCount),
                                            columns: Array(repeating: nil, count: sheet.columnCount))
        case 904616:
            message.set(2, uint: UInt64(sheet.columnCount))
            message.set(3, uint: UInt64(sheet.rowCount))
        default: break
        }
        return message
    }

    func entries(from template: [(path: String, data: Data)]) -> [(path: String, data: Data)] {
        let paths = Set(additions.keys).union(changes.keys.compactMap { archive[$0]?.path })
        var result = template.filter { !paths.contains($0.path) }
        for path in paths.sorted() {
            result.append((path, archive.data(for: path, changing: changes, adding: additions[path] ?? [],
                                              references: references, messageInfo: infos)))
        }
        return result
    }
}

private extension ProtobufMessage {
    mutating func modify(_ path: ArraySlice<Int>, _ change: (inout ProtobufMessage) -> Void) {
        guard let field = path.first else { change(&self); return }
        var children = messages(field)
        guard !children.isEmpty else { return }
        for index in children.indices { children[index].modify(path.dropFirst(), change) }
        set(field, messages: children)
    }
}

private struct SheetCopy {
    typealias Message = ProtobufMessage
    let ids: [UInt64: UInt64]
    let base: MergeOwners.UUID
    let uuid = UUID()
    var ownerIDs: [UInt64: UInt64] = [:]

    private var newBase: MergeOwners.UUID {
        withUnsafeBytes(of: uuid.uuid) { bytes in
            MergeOwners.UUID(lower: UInt64(littleEndian: bytes.loadUnaligned(as: UInt64.self)),
                             upper: UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)))
        }
    }

    func replaceUUID(_ message: inout Message) {
        guard let old = MergeOwners.UUID(message), old.upper == base.upper else { return }
        message.set(1, uint: newBase.lower &+ (old.lower &- base.lower))
        message.set(2, uint: newBase.upper)
    }

    func replaceWords(_ message: inout Message) {
        guard let old = MergeOwners.UUID(words: message), old.upper == base.upper else { return }
        let lower = newBase.lower &+ (old.lower &- base.lower)
        for (offset, word) in [lower, lower >> 32, newBase.upper, newBase.upper >> 32].enumerated() {
            message.set(offset + 2, uint: word & 0xffff_ffff)
        }
    }

    private func remap(_ message: inout Message, field: Int, using map: [UInt64: UInt64]) {
        if let old = message.uint(field), let new = map[old] { message.set(field, uint: new) }
    }

    func components(_ originals: [Message], updating components: inout [Message]) throws -> [UInt64: String] {
        var paths: [UInt64: String] = [:]
        for (index, component) in originals.enumerated() {
            guard let old = component.uint(1) else { continue }
            if let new = ids[old] {
                guard let prefix = component.string(2), prefix.hasPrefix("Tables/") else { throw IWAArchive.Failure.corrupt }
                let locator = "\(prefix)-\(new)"
                var added = component
                added.set(1, uint: new)
                added.set(3, bytes: Array(locator.utf8))
                components.append(added)
                paths[old] = "Index/\(locator).iwa"
                continue
            }
            for var ref in component.messages(6) {
                guard ids[ref.uint(1) ?? 0] != nil || ids[ref.uint(2) ?? 0] != nil else { continue }
                remap(&ref, field: 1, using: ids)
                remap(&ref, field: 2, using: ids)
                components[index].append(6, message: ref)
            }
            for var entry in component.messages(11) {
                guard let id = entry.uint(1), let new = ids[id] else { continue }
                entry.set(1, uint: new)
                entry.modify([2]) {
                    $0.set(1, uint: UInt64.random(in: .min ... .max))
                    $0.set(2, uint: UInt64.random(in: .min ... .max))
                }
                components[index].append(11, message: entry)
            }
        }
        return paths
    }

    func remap(_ message: inout Message, id: UInt64, index: Int) {
        func reference(_ value: inout Message) { remap(&value, field: 1, using: ids) }
        func store(_ value: inout Message) {
            value.modify([1, 2], reference)
            value.modify([3, 1, 2], reference)
            for field in [2, 4, 5, 6, 11, 12, 16, 17, 18, 19, 20, 21, 22] { value.modify([field], reference) }
        }
        switch id {
        case 904475:
            for field in [2, 17, 18, 19] { message.modify([field], reference) }
        case 904538:
            message.set(1, bytes: Array(uuid.uuidString.utf8))
            message.set(8, bytes: Array("Table \(index + 1)".utf8))
            message.modify([4], store)
            for field in [34, 35, 38, 46, 49, 86] { message.modify([field], reference) }
            message.modify([45, 1], reference)
            for field in [2, 3] {
                message.modify([70, 2, field, 8], reference)
                message.modify([70, 2, field, 1], replaceUUID)
            }
            message.modify([70, 1], replaceUUID)
            message.modify([70, 2, 1], replaceUUID)
            message.modify([81, 2, 1], replaceUUID)
            message.modify([84, 1], replaceUUID)
            message.modify([39], replaceWords)
            message.modify([47, 1], replaceWords)
            message.modify([82, 1], replaceWords)
        case 904556:
            for field in [1, 3, 5] { message.modify([field], reference) }
            message.modify([2], store)
            message.modify([4], replaceUUID)
        case 904611: message.modify([9, 1, 2], reference)
        case 904639, 904667, 904813: message.modify([1], replaceWords)
        case 904710:
            message.modify([1], replaceUUID)
            message.modify([18], reference)
        case 904712:
            for field in [2, 10, 11] { message.modify([1, field], reference) }
            for field in [2, 4, 5] { message.modify([field], reference) }
            for field in [7, 8] { message.modify([field], replaceUUID) }
        case 904726, 904837, 904923:
            message.modify([1], reference)
            if id == 904726 { message.modify([2], reference) }
        case 904983...904993:
            message.modify([1], replaceUUID)
            remap(&message, field: 2, using: ownerIDs)
            message.modify([4, 1, 6]) { remap(&$0, field: 5, using: ownerIDs) }
            message.modify([11], reference)
            message.modify([12], replaceUUID)
            message.modify([13, 1], reference)
        case 905005, 905006:
            remap(&message, field: 1, using: ownerIDs)
            message.modify([4, 6]) { remap(&$0, field: 5, using: ownerIDs) }
        case 907016:
            message.modify([1, 1, 1, 2], reference)
            message.modify([1, 2], reference)
            message.modify([1, 4], reference)
            message.modify([2], reference)
        case 907024, 907025:
            message.modify([2], reference)
            message.modify([3], reference)
        default: break
        }
    }
}
