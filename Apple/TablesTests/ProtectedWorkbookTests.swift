import Foundation
import Testing
@testable import TablesEngine

@Suite("Password-protected workbooks")
struct ProtectedWorkbookTests {
    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    @Test("AES matches the standard's own examples at every key size")
    func cipher() throws {
        let plain = bytes("00112233445566778899aabbccddeeff")
        let zero = [UInt8](repeating: 0, count: 16)
        let cases = [
            ("000102030405060708090a0b0c0d0e0f", "69c4e0d86a7b0430d8cdb78070b4c55a"),
            ("000102030405060708090a0b0c0d0e0f1011121314151617", "dda97ca4864cdfe06eaf70a0ec0d7191"),
            ("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "8ea2b7ca516745bfeafc49904b496089"),
        ]
        for (key, expected) in cases {
            let cipher = try #require(AESCipher(key: bytes(key)))
            #expect(cipher.encrypted(plain, iv: zero) == bytes(expected))
            #expect(cipher.decrypted(bytes(expected), iv: zero) == plain)
        }
        #expect(AESCipher(key: [1, 2, 3]) == nil)

        // Chained: the second block depends on the first.
        let chained = try #require(AESCipher(key: bytes("2b7e151628aed2a6abf7158809cf4f3c")))
        let iv = bytes("000102030405060708090a0b0c0d0e0f")
        let message = bytes("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
        let sealed = bytes("7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2")
        #expect(chained.encrypted(message, iv: iv) == sealed)
        #expect(chained.decrypted(sealed, iv: iv) == message)
    }

    @Test("SHA-1 matches its published examples")
    func digest() {
        #expect(SHA1Digest.hash(Array("abc".utf8)) == bytes("a9993e364706816aba3e25717850c26c9cd0d89d"))
        #expect(SHA1Digest.hash([]) == bytes("da39a3ee5e6b4b0d3255bfef95601890afd80709"))
        #expect(SHA1Digest.hash(Array(String(repeating: "a", count: 1_000).utf8))
            == bytes("291e9a6c66994949b57ba5e650361e98fc36b1ba"))
    }

    @Test("A workbook locked with a password opens with it, and only with it")
    func lockAndUnlock() throws {
        var sheet = Worksheet(name: "Secret")
        sheet[CellAddress(row: 0, column: 0)] = Cell(value: .text("classified"))
        sheet[CellAddress(row: 1, column: 0)] = Cell(value: .number(42))
        let package = try XLSXWriter.data(from: Workbook(sheets: [sheet]))
        let locked = try OfficeEncryption.locked(package, password: "pässword 🔐")

        #expect(OfficeEncryption.isEncrypted(locked))
        #expect(!OfficeEncryption.isEncrypted(package))
        #expect(try OfficeEncryption.package(from: locked, password: "pässword 🔐") == package)
        #expect(throws: OfficeEncryption.Failure.passwordNeeded) { try OfficeEncryption.package(from: locked, password: nil) }
        #expect(throws: OfficeEncryption.Failure.wrongPassword) { try OfficeEncryption.package(from: locked, password: "password") }
        #expect(throws: OfficeEncryption.Failure.wrongPassword) { try OfficeEncryption.package(from: locked, password: "") }

        // Two locks of the same package share nothing: fresh salts and a fresh key each time.
        #expect(try OfficeEncryption.locked(package, password: "a") != OfficeEncryption.locked(package, password: "a"))
    }

    private func lockedPackage() throws -> (plain: Data, locked: CompoundFile) {
        var sheet = Worksheet(name: "Secret")
        sheet[CellAddress(row: 0, column: 0)] = Cell(value: .text("classified"))
        let package = try XLSXWriter.data(from: Workbook(sheets: [sheet]))
        return (package, try CompoundFile(data: OfficeEncryption.locked(package, password: "pw")))
    }

    /// The locked file with the description of its lock rewritten.
    private func relocked(_ file: CompoundFile, _ change: (String) -> String) throws -> CompoundFile {
        var file = file
        let info = try #require(file.root.stream(named: "EncryptionInfo"))
        let xml = change(String(decoding: info.dropFirst(8), as: UTF8.self))
        file.root.setStream(named: "EncryptionInfo", to: info.prefix(8) + Data(xml.utf8))
        return file
    }

    @Test("A locked package that was changed or cut short is refused rather than opened")
    func integrity() throws {
        let (plain, file) = try lockedPackage()
        #expect(try OfficeEncryption.package(from: file, password: "pw") == plain)
        let body = try #require(file.root.stream(named: "EncryptedPackage"))

        var flipped = file
        var changed = [UInt8](body)
        changed[changed.count / 2] ^= 0x01
        flipped.root.setStream(named: "EncryptedPackage", to: Data(changed))
        #expect(throws: OfficeEncryption.Failure.damaged) { try OfficeEncryption.package(from: flipped, password: "pw") }

        for cut in [16, 5] {
            var short = file
            short.root.setStream(named: "EncryptedPackage", to: body.dropLast(cut))
            #expect(throws: OfficeEncryption.Failure.damaged) { try OfficeEncryption.package(from: short, password: "pw") }
        }

        let unchecked = try relocked(file) { xml in
            let start = xml.range(of: "<dataIntegrity")!.lowerBound
            let end = xml.range(of: "/>", range: start..<xml.endIndex)!.upperBound
            return xml.replacingCharacters(in: start..<end, with: "")
        }
        #expect(throws: OfficeEncryption.Failure.damaged) { try OfficeEncryption.package(from: unchecked, password: "pw") }
    }

    @Test("A lock that checks its password by less than a whole hash, or spins it for too long, is refused")
    func weakLocks() throws {
        let (_, file) = try lockedPackage()
        let short = try relocked(file) { xml in
            let key = xml.range(of: "<p:encryptedKey")!.lowerBound
            return xml.replacingOccurrences(of: "hashSize=\"64\"", with: "hashSize=\"1\"", range: key..<xml.endIndex)
        }
        #expect(throws: OfficeEncryption.Failure.unsupported) { try OfficeEncryption.package(from: short, password: "pw") }
        let slow = try relocked(file) { $0.replacingOccurrences(of: "spinCount=\"100000\"", with: "spinCount=\"10000000\"") }
        #expect(throws: OfficeEncryption.Failure.unsupported) { try OfficeEncryption.package(from: slow, password: "pw") }
    }
}
