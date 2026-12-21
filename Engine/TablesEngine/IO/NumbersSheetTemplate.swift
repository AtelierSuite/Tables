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
    private let template: IWAArchive
    private var changes: [UInt64: Message] = [:]
    private var additions: [String: [Addition]] = [:]
    private var infos: [UInt64: Message] = [:]
    private var references: [UInt64: [UInt64]] = [:]
    private var nextID: UInt64
    private let localIDs: [UInt64]

    init(archive: IWAArchive, destination: IWAArchive? = nil) {
        self.archive = destination ?? archive
        self.template = archive
        nextID = max(self.archive.largestIdentifier, self.archive[Self.metadata]?.message.uint(1) ?? 0) &+ 1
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

    private struct Globals {
        var engine = NumbersSheetTemplate.engine
        var sidebar = NumbersSheetTemplate.sidebar
        var manager = NumbersSheetTemplate.headerManager
        var owner = NumbersSheetTemplate.headerOwner
        var tile = NumbersSheetTemplate.headerTile
        var styles: [UInt64: UInt64] = [:]
    }

    private func destinationGlobals() throws -> Globals {
        func unique(_ type: Int, matching: (Message) -> Bool = { _ in true }) throws -> UInt64 {
            let candidates = archive.identifiers(ofType: type).filter { archive[$0].map { matching($0.message) } == true }
            guard candidates.count == 1, let id = candidates.first else { throw NumbersEditPolicy.Violation.structure }
            return id
        }
        let engine = try unique(4000)
        let sidebar = try unique(205) { !$0.has(3) && $0.has(2) }
        let manager = try unique(6366)
        let owner = try unique(4008) { $0.uint(3) == 200 }
        guard let tile = archive.messageInfo(for: owner)?.uints(5).first(where: { archive[$0]?.type == 4009 }),
              archive[engine]?.path.hasPrefix("Index/CalculationEngine") == true,
              archive[sidebar]?.path == template[Self.sidebar]?.path,
              archive[Self.document]?.message.messages(1).count == archive[sidebar]?.message.messages(2).count
        else { throw NumbersEditPolicy.Violation.structure }
        guard archive.patchedObjects.isDisjoint(with: [engine, sidebar, manager, owner, tile, Self.document, Self.metadata])
        else { throw NumbersEditPolicy.Violation.unmergedChanges }
        var globals = Globals(engine: engine, sidebar: sidebar, manager: manager, owner: owner, tile: tile)
        let locals = Set(localIDs)
        let external = Set(localIDs.flatMap { template.messageInfo(for: $0)?.uints(5) ?? [] }).subtracting(locals)
        func styleName(_ object: IWAArchive.Object) -> String? {
            let base = object.message.message(1)
            return object.type == 2025 ? base?.message(1)?.string(2) : base?.string(2)
        }
        var styles: [Int: [String: UInt64]] = [:]
        for (id, object) in archive.objects where [12050, 6003, 6004, 2022, 2023, 2025].contains(object.type) {
            guard let key = styleName(object) else { continue }
            styles[object.type, default: [:]][key] = min(id, styles[object.type]?[key] ?? id)
        }
        let presets = archive.identifiers(ofType: 6008).sorted()
        guard let stylesheet = template.identifiers(ofType: 401).first, let last = presets.last else {
            throw NumbersEditPolicy.Violation.structure
        }
        globals.styles[stylesheet] = try unique(401)
        for (index, id) in template.identifiers(ofType: 6008).sorted().enumerated() {
            globals.styles[id] = index < presets.count ? presets[index] : last
        }
        for id in external where globals.styles[id] == nil {
            guard let style = template[id], let key = styleName(style) ?? style.message.message(1)?.message(3)?.uint(1)
                .flatMap({ template[$0] }).flatMap(styleName), let target = styles[style.type]?[key]
            else { throw NumbersEditPolicy.Violation.structure }
            globals.styles[id] = target
        }
        return globals
    }

    mutating func populate(_ sheets: [Worksheet], version: String? = nil, emptySheets: Bool = false) throws {
        let globals = try version == nil ? destinationGlobals() : Globals()
        var metadata = try original(Self.metadata)
        if let version {
            guard var revision = metadata.message(2) else { throw IWAArchive.Failure.corrupt }
            revision.set(2, bytes: Array(version.utf8))
            metadata.set(2, message: revision)
        }
        let components = template[Self.metadata]?.message.messages(3) ?? []
        var updated = metadata.messages(3)
        var engine = try original(globals.engine)
        guard var tracker = engine.message(2), var owners = tracker.message(3),
              let base = MergeOwners.UUID(template[Self.tableOwner]?.message.message(1)),
              let seed = template[Self.engine]?.message.message(2), let seedOwners = seed.message(3),
              let document = archive[Self.document]?.message else { throw IWAArchive.Failure.corrupt }
        let ownerEntries = seedOwners.messages(1)
        let ownerRefs = seed.messages(6)
        let maxOwner = owners.messages(1).compactMap { $0.uint(1) }.max() ?? 0
        let firstRow = try original(globals.manager).messages(3).compactMap { $0.message(2)?.uint(3) }.max() ?? 0
        let existing = version == nil ? document.messages(1).count : 0
        let extra = sheets.count - (version == nil ? 0 : 1)
        guard extra >= 0, nextID > 0, nextID < UInt64.max - UInt64(localIDs.count * extra),
              maxOwner < UInt64(UInt32.max) - UInt64(ownerRefs.count * extra),
              firstRow < UInt64(UInt32.max) - UInt64(extra),
              (tracker.uint(5) ?? 0) <= UInt64(UInt32.max) - UInt64(extra * 4)
        else { throw NumbersEditPolicy.Violation.structure }
        var ownerID = maxOwner + 1
        var row = Int(firstRow)
        var names = Set(archive.identifiers(ofType: 6001).compactMap { archive[$0]?.message.string(8)?.lowercased() })
        for (offset, sheet) in sheets.enumerated() {
            let index = existing + offset
            if index == 0 {
                for id in [Self.model, 904475, 904546, 904616] {
                    changes[id] = Self.sized(try original(id), id: id, sheet: sheet)
                }
                continue
            }
            row += 1
            var number = index + 1
            while names.contains("table \(number)") { number += 1 }
            names.insert("table \(number)")
            var ids: [UInt64: UInt64] = [:]
            for id in localIDs where !emptySheets || (Self.sheetObjects.contains(id) && id != 907025) {
                ids[id] = nextID
                nextID += 1
            }
            var copy = SheetCopy(ids: ids, base: base, styles: globals.styles, uuid: version == nil ? sheet.id : UUID())
            for reference in ownerRefs {
                guard let id = reference.uint(1), let newID = ids[id], let oldOwner = template[id]?.message.uint(2),
                      var entry = ownerEntries.first(where: { $0.uint(1) == oldOwner }) else { continue }
                copy.ownerIDs[oldOwner] = ownerID
                entry.set(1, uint: ownerID)
                entry.modify([2], copy.replaceWords)
                owners.append(1, message: entry)
                ownerID += 1
                var newRef = reference
                newRef.set(1, uint: newID)
                tracker.append(6, message: newRef)
                references[globals.engine, default: []].append(newID)
            }
            let paths = try copy.components(components, updating: &updated, engine: globals.engine)
            for id in localIDs where ids[id] != nil {
                guard let object = template[id], let newID = ids[id], var info = template.messageInfo(for: id) else {
                    throw IWAArchive.Failure.corrupt
                }
                var message = Self.sized(object.message, id: id, sheet: sheet)
                copy.remap(&message, id: id, index: number - 1)
                let targets = info.uints(5).filter { !emptySheets || ($0 != 904712 && $0 != 907025) }.map { ids[$0] ?? globals.styles[$0] ?? $0 }
                if emptySheets && (id == 904475 || id == 907024) {
                    message.set(2, messages: [])
                }
                info.set(5, targets.map { .varint($0) })
                infos[newID] = info
                let path = paths[id] ?? (object.path == "Index/CalculationEngine.iwa"
                    ? archive[globals.engine]?.path ?? object.path : object.path)
                additions[path, default: []].append((newID, object.type, message))
            }
            try appendReference(from: Self.document, to: Self.document, field: 1, ids: ids)
            try appendReference(from: Self.sidebar, to: globals.sidebar, field: 2, ids: ids)
            if !emptySheets { try addHeaderPrecedent(copy, row: row, globals: globals) }
        }
        if !emptySheets {
            tracker.set(3, message: owners)
            tracker.set(5, uint: (tracker.uint(5) ?? 0) + UInt64(extra) * 4)
            engine.set(2, message: tracker)
            changes[globals.engine] = engine
        }
        var located: [String: Int] = [:]
        for (index, component) in updated.enumerated() {
            if let locator = component.string(3) ?? component.string(2) { located["Index/\(locator).iwa"] = index }
        }
        for (path, added) in additions.sorted(by: { $0.key < $1.key }) {
            guard let index = located[path] else { continue }
            var declared = Set(updated[index].messages(6).compactMap { $0.uint(2) ?? $0.uint(1) })
            for target in added.flatMap({ infos[$0.identifier]?.uints(5) ?? [] }) {
                guard let object = archive[target], object.path != path,
                      let owner = located[object.path].flatMap({ updated[$0].uint(1) }),
                      declared.insert(target).inserted else { continue }
                var link = Message()
                link.set(1, uint: owner)
                if owner != target { link.set(2, uint: target) }
                updated[index].append(6, message: link)
            }
        }
        metadata.set(1, uint: nextID - 1)
        metadata.set(3, messages: updated)
        changes[Self.metadata] = metadata
    }

    private mutating func appendReference(from seed: UInt64, to id: UInt64, field: Int, ids: [UInt64: UInt64]) throws {
        var message = try changes[id] ?? original(id)
        guard var reference = template[seed]?.message.messages(field).first, let target = reference.uint(1),
              let newID = ids[target] else { throw IWAArchive.Failure.corrupt }
        reference.set(1, uint: newID)
        message.append(field, message: reference)
        references[id, default: []].append(newID)
        changes[id] = message
    }

    private mutating func addHeaderPrecedent(_ copy: SheetCopy, row: Int, globals: Globals) throws {
        var manager = try changes[globals.manager] ?? original(globals.manager)
        guard var table = template[Self.headerManager]?.message.messages(3).first else { throw IWAArchive.Failure.corrupt }
        table.modify([1], copy.replaceUUID)
        table.modify([2]) { $0.set(3, uint: UInt64(row)) }
        manager.append(3, message: table)
        changes[globals.manager] = manager
        var owner = try changes[globals.owner] ?? original(globals.owner)
        var tile = try changes[globals.tile] ?? original(globals.tile)
        guard var records = owner.message(4), var cell = records.messages(1).first(where: { $0.uint(1) == 1 }) else {
            throw IWAArchive.Failure.corrupt
        }
        cell.set(2, uint: UInt64(row))
        records.append(1, message: cell)
        owner.set(4, message: records)
        tile.append(4, message: cell)
        changes[globals.owner] = owner
        changes[globals.tile] = tile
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

private extension ProtobufMessage {
    var referenceTarget: UInt64? {
        guard fields.count == 1, fields[0].number == 1, case .varint(let id) = fields[0].value else { return nil }
        return id
    }

    mutating func remapReferences(_ map: [UInt64: UInt64], depth: Int = 0) -> Bool {
        guard depth < 24 else { return false }
        var changed = false
        for number in Set(fields.map(\.number)) {
            var edited = false
            let values = fields.filter { $0.number == number }.map { field -> Value in
                guard case .bytes(let slice) = field.value, !slice.isEmpty, var child = try? ProtobufMessage(slice) else { return field.value }
                if let id = child.referenceTarget {
                    guard let target = map[id] else { return field.value }
                    child.set(1, uint: target)
                } else if !child.remapReferences(map, depth: depth + 1) {
                    return field.value
                }
                edited = true
                return .bytes(child.encoded()[...])
            }
            if edited {
                set(number, values)
                changed = true
            }
        }
        return changed
    }
}

private struct SheetCopy {
    typealias Message = ProtobufMessage
    let ids: [UInt64: UInt64]
    let base: MergeOwners.UUID
    let styles: [UInt64: UInt64]
    let uuid: UUID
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

    func components(_ originals: [Message], updating components: inout [Message], engine: UInt64) throws -> [UInt64: String] {
        var paths: [UInt64: String] = [:]
        for component in originals {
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
            if component.string(2)?.hasPrefix("Tables/") == true { continue }
            guard let index = components.firstIndex(where: { $0.string(2) == component.string(2) }) else {
                if component.string(2) == "ViewState" { continue }
                throw NumbersEditPolicy.Violation.structure
            }
            for var ref in component.messages(6) {
                guard ids[ref.uint(1) ?? 0] != nil || ids[ref.uint(2) ?? 0] != nil else { continue }
                if ref.uint(1) == 904977 { ref.set(1, uint: engine) }
                else { remap(&ref, field: 1, using: ids) }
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
        if !styles.isEmpty {
            _ = message.remapReferences(styles)
            let targets = Set(styles.values)
            let remaining = styles.filter { !targets.contains($0.key) }
            func style(_ value: inout Message) { remap(&value, field: 1, using: remaining) }
            switch id {
            case 904475: message.modify([22], style)
            case 904538:
                for field in [3, 18, 19, 20, 21, 24, 25, 26, 27, 30, 36, 87, 88, 89] + Array(60...69) + Array(71...80) {
                    message.modify([field], style)
                }
            case 904522, 904611, 904663, 904744, 904841, 904917, 907017:
                for field in [5, 7] { message.modify([field, 1, 2], style) }
            case 907016: message.modify([1, 1, 2], style)
            default: break
            }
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
