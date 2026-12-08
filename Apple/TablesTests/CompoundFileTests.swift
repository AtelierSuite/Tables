import Foundation
import Testing
@testable import Tables
@testable import TablesEngine
@testable import TablesMacros

@Suite("Compound files")
struct CompoundFileTests {
    @Test("A tree of storages and streams, small and large, survives a write and read")
    func roundTrip() throws {
        var vba = CompoundFile.Storage(name: "VBA")
        vba.streams = [
            .init(name: "dir", data: Data(repeating: 7, count: 100)),
            .init(name: "Module1", data: Data((0..<5000).map { UInt8($0 % 251) })),
            .init(name: "Empty", data: Data()),
        ]
        var root = CompoundFile.Storage(name: "Root Entry")
        root.streams = [.init(name: "PROJECT", data: Data("ID=\"{}\"".utf8))]
        root.storages = [vba]
        // Enough siblings that the tree has real depth.
        for index in 0..<20 {
            root.streams.append(.init(name: "S\(index)", data: Data(repeating: UInt8(index), count: index * 300)))
        }
        let file = CompoundFile(root: root)
        let reread = try CompoundFile(data: file.data())

        #expect(reread.stream(at: ["VBA", "Module1"]) == vba.streams[1].data)
        #expect(reread.stream(at: ["vba", "DIR"]) == vba.streams[0].data)
        #expect(reread.stream(at: ["VBA", "Empty"]) == Data())
        for index in 0..<20 {
            #expect(reread.root.stream(named: "S\(index)")?.count == index * 300)
        }
    }

    @Test("A file too large for the header to list its table sectors keeps a list of them in sectors of its own")
    func largeFile() throws {
        let huge = Data((0..<9_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        var root = CompoundFile.Storage(name: "Root Entry")
        root.streams = [.init(name: "Huge", data: huge), .init(name: "Note", data: Data([1, 2, 3]))]
        let reread = try CompoundFile(data: CompoundFile(root: root).data())
        #expect(reread.root.stream(named: "Huge") == huge)
        #expect(reread.root.stream(named: "Note") == Data([1, 2, 3]))
    }

    @Test("Things that are not compound files are refused")
    func rejectsGarbage() {
        #expect(throws: (any Error).self) { try CompoundFile(data: Data("PK".utf8)) }
        var truncated = [UInt8](repeating: 0, count: 512)
        truncated.replaceSubrange(0..<8, with: CompoundFile.signature)
        #expect(throws: (any Error).self) { try CompoundFile(data: Data(truncated)) }
    }

    private func sample() throws -> [UInt8] {
        var root = CompoundFile.Storage(name: "Root Entry")
        root.streams = [.init(name: "Big", data: Data(repeating: 7, count: 40_000))]
        for index in 0..<12 {
            root.streams.append(.init(name: "S\(index)", data: Data(repeating: UInt8(index), count: 5_000)))
        }
        return [UInt8](try CompoundFile(root: root).data())
    }

    private func put(_ value: UInt32, at offset: Int, in bytes: inout [UInt8]) {
        for index in 0..<4 { bytes[offset + index] = UInt8(value >> (8 * UInt32(index)) & 0xFF) }
    }

    @Test("A list of table sectors that loops back on itself is refused, however many it says there are")
    func loopingTableList() throws {
        var bytes = try sample()
        put(0x7FFF_FFFF, at: 0x2C, in: &bytes)
        #expect(try CompoundFile(data: Data(bytes)).root.stream(named: "Big")?.count == 40_000)
        // The first sector becomes a list sector whose next link names itself.
        put(0, at: 0x44, in: &bytes)
        put(1, at: 0x48, in: &bytes)
        put(0, at: 512 + 508, in: &bytes)
        #expect(throws: (any Error).self) { try CompoundFile(data: Data(bytes)) }
    }

    @Test("Streams that claim the same sectors over and over are refused")
    func aliasedStreams() throws {
        var bytes = try sample()
        func entries(named matches: (String) -> Bool) -> [Int] {
            stride(from: 512, to: bytes.count - 127, by: 128).filter { offset in
                let length = Int(ByteReader.uint16(bytes, offset + 64))
                guard (4...64).contains(length), bytes[offset + 66] == 2 else { return false }
                let units = stride(from: 0, to: length - 2, by: 2).map { ByteReader.uint16(bytes, offset + $0) }
                return matches(String(decoding: units, as: UTF16.self))
            }
        }
        let big = try #require(entries { $0 == "Big" }.first)
        let small = entries { $0.hasPrefix("S") }
        #expect(small.count == 12)
        for offset in small { bytes.replaceSubrange((offset + 116)..<(offset + 128), with: bytes[(big + 116)..<(big + 128)]) }
        #expect(throws: (any Error).self) { try CompoundFile(data: Data(bytes)) }
    }
}
