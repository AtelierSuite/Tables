import Foundation

/// Opens and closes the password lock on an Office Open XML package: the
/// "agile" encryption Excel has used since 2010, kept in a compound file.
public enum OfficeEncryption {
    public enum Failure: Error, Equatable, Sendable {
        /// The file is locked and no password was given.
        case passwordNeeded
        case wrongPassword
        /// Locked some way other than agile encryption with AES.
        case unsupported
        case damaged
    }

    /// Whether the compound file is a locked package rather than a legacy workbook.
    public static func isEncrypted(_ data: Data) -> Bool {
        guard let file = try? CompoundFile(data: data) else { return false }
        return isEncrypted(file)
    }

    public static func isEncrypted(_ file: CompoundFile) -> Bool {
        file.root.stream(named: "EncryptedPackage") != nil && file.root.stream(named: "EncryptionInfo") != nil
    }

    private struct Key {
        var saltSize = 16
        var blockSize = 16
        var keyBits = 256
        var hashSize = 64
        var hashName = "SHA512"
        var salt: [UInt8] = []

        init() {}

        init?(_ element: XMLElement) {
            guard element.attribute("cipherAlgorithm") == "AES",
                  element.attribute("cipherChaining") == "ChainingModeCBC",
                  let name = element.attribute("hashAlgorithm"), let digest = Self.digestSize(named: name),
                  let bits = element.attribute("keyBits").flatMap(Int.init), [128, 192, 256].contains(bits),
                  let block = element.attribute("blockSize").flatMap(Int.init), block == 16,
                  let size = element.attribute("hashSize").flatMap(Int.init), size == digest,
                  let salt = element.attribute("saltValue").flatMap({ Data(base64Encoded: $0) }) else { return nil }
            keyBits = bits
            blockSize = block
            hashSize = size
            hashName = name
            saltSize = salt.count
            self.salt = [UInt8](salt)
        }

        /// How many bytes a hash comes to, which is what a file must say it keeps of one.
        static func digestSize(named name: String) -> Int? {
            switch name {
            case "SHA1": return 20
            case "SHA256": return 32
            case "SHA384": return 48
            case "SHA512": return 64
            default: return nil
            }
        }

        /// The block a hash works through at a time, which its keyed form pads keys to.
        var hashBlockSize: Int { hashName == "SHA384" || hashName == "SHA512" ? 128 : 64 }

        static func hash(named name: String) -> (([UInt8]) -> [UInt8])? {
            switch name {
            case "SHA1": return SHA1Digest.hash
            case "SHA256": return { SHA256Digest.hash(Data($0)) }
            case "SHA384": return SHA512Digest.hash384
            case "SHA512": return { SHA512Digest.hash($0) }
            default: return nil
            }
        }

        var hash: ([UInt8]) -> [UInt8] { Self.hash(named: hashName) ?? { SHA512Digest.hash($0) } }

        /// A hash cut or padded to a length, as keys and initial vectors are.
        func fitted(_ bytes: [UInt8], to count: Int) -> [UInt8] {
            bytes.count >= count ? Array(bytes[..<count]) : bytes + [UInt8](repeating: 0x36, count: count - bytes.count)
        }

        var attributes: String {
            """
            saltSize="\(saltSize)" blockSize="\(blockSize)" keyBits="\(keyBits)" hashSize="\(hashSize)" \
            cipherAlgorithm="AES" cipherChaining="ChainingModeCBC" hashAlgorithm="\(hashName)" \
            saltValue="\(Data(salt).base64EncodedString())"
            """
        }
    }

    /// The most rounds of hashing a file may ask for: ten times what Excel writes.
    static let maximumSpinCount = 1_000_000

    private static let verifierInputBlock: [UInt8] = [0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79]
    private static let verifierValueBlock: [UInt8] = [0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E]
    private static let keyValueBlock: [UInt8] = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6]
    private static let integrityKeyBlock: [UInt8] = [0x5F, 0xB2, 0xAD, 0x01, 0x0C, 0xB9, 0xE1, 0xF6]
    private static let integrityValueBlock: [UInt8] = [0xA0, 0x67, 0x7F, 0x02, 0xB2, 0x2C, 0x84, 0x33]

    private static func little(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]
    }

    /// The password hashed with its salt, then over and over with a counter.
    private static func spun(_ password: String, key: Key, spinCount: Int) -> [UInt8] {
        var text: [UInt8] = []
        for unit in password.utf16 { text += [UInt8(unit & 0xFF), UInt8(unit >> 8)] }
        var hash = key.hash(key.salt + text)
        for round in 0..<spinCount { hash = key.hash(little(round) + hash) }
        return hash
    }

    private static func cipher(_ spun: [UInt8], block: [UInt8], key: Key) -> AESCipher? {
        AESCipher(key: key.fitted(key.hash(spun + block), to: key.keyBits / 8))
    }

    private static func padded(_ bytes: [UInt8]) -> [UInt8] {
        bytes + [UInt8](repeating: 0, count: (16 - bytes.count % 16) % 16)
    }

    // MARK: - Opening

    /// The package inside a locked compound file.
    public static func package(from data: Data, password: String?) throws -> Data {
        guard let file = try? CompoundFile(data: data) else { throw Failure.damaged }
        return try package(from: file, password: password)
    }

    public static func package(from file: CompoundFile, password: String?) throws -> Data {
        guard let info = file.root.stream(named: "EncryptionInfo"),
              let locked = file.root.stream(named: "EncryptedPackage") else {
            throw Failure.damaged
        }
        let header = [UInt8](info.prefix(8))
        guard header.count == 8, header[0] == 4, header[2] == 4, header[4] == 0x40 else { throw Failure.unsupported }
        guard let root = try? XMLLite.parse(Data(info.dropFirst(8))),
              let dataKey = root.firstChild(named: "keyData").flatMap(Key.init),
              let entry = root.firstChild(named: "keyEncryptors")?.children.lazy
                .compactMap({ $0.firstChild(named: "encryptedKey") }).first,
              let passwordKey = Key(entry),
              let spinCount = entry.attribute("spinCount").flatMap(Int.init), spinCount >= 0, spinCount <= maximumSpinCount
        else { throw Failure.unsupported }
        func bytes(_ name: String) -> [UInt8]? {
            entry.attribute(name).flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) }
        }
        guard let lockedInput = bytes("encryptedVerifierHashInput"), let lockedValue = bytes("encryptedVerifierHashValue"),
              let lockedKey = bytes("encryptedKeyValue") else { throw Failure.damaged }
        guard let password else { throw Failure.passwordNeeded }

        let spun = spun(password, key: passwordKey, spinCount: spinCount)
        let iv = passwordKey.fitted(passwordKey.salt, to: 16)
        guard let inputCipher = cipher(spun, block: verifierInputBlock, key: passwordKey),
              let valueCipher = cipher(spun, block: verifierValueBlock, key: passwordKey),
              let keyCipher = cipher(spun, block: keyValueBlock, key: passwordKey) else { throw Failure.unsupported }
        let input = Array(inputCipher.decrypted(lockedInput, iv: iv).prefix(passwordKey.saltSize))
        let value = valueCipher.decrypted(lockedValue, iv: iv).prefix(passwordKey.hashSize)
        guard Array(value) == Array(passwordKey.hash(input).prefix(passwordKey.hashSize)) else {
            throw Failure.wrongPassword
        }
        let secret = Array(keyCipher.decrypted(lockedKey, iv: iv).prefix(dataKey.keyBits / 8))
        guard let cipher = AESCipher(key: secret), locked.count >= 8, (locked.count - 8) % 16 == 0 else {
            throw Failure.damaged
        }

        let body = [UInt8](locked)
        // The keyed hash of the locked bytes, which shows whether they are the ones that were written.
        func integrity(_ name: String, _ block: [UInt8]) -> [UInt8]? {
            guard let sealed = root.firstChild(named: "dataIntegrity")?.attribute(name)
                .flatMap({ Data(base64Encoded: $0) }), !sealed.isEmpty, sealed.count % 16 == 0 else { return nil }
            let iv = dataKey.fitted(dataKey.hash(dataKey.salt + block), to: 16)
            let opened = cipher.decrypted([UInt8](sealed), iv: iv)
            return opened.count >= dataKey.hashSize ? Array(opened.prefix(dataKey.hashSize)) : nil
        }
        guard let integrityKey = integrity("encryptedHmacKey", integrityKeyBlock),
              let expected = integrity("encryptedHmacValue", integrityValueBlock),
              authentication(of: body, key: integrityKey, with: dataKey) == expected else { throw Failure.damaged }

        var length: UInt64 = 0
        for index in (0..<8).reversed() { length = length << 8 | UInt64(body[index]) }
        guard length <= UInt64(body.count - 8) else { throw Failure.damaged }
        let size = Int(length)
        var out: [UInt8] = []
        out.reserveCapacity(body.count)
        var segment = 0
        for start in stride(from: 8, to: body.count, by: 4096) {
            let iv = dataKey.fitted(dataKey.hash(dataKey.salt + little(segment)), to: 16)
            out += cipher.decrypted(Array(body[start..<min(body.count, start + 4096)]), iv: iv)
            segment += 1
        }
        guard out.count >= size else { throw Failure.damaged }
        return Data(out.prefix(size))
    }

    // MARK: - Locking

    /// The package locked with a password, as a compound file Excel opens.
    public static func locked(_ package: Data, password: String) throws -> Data {
        var generator = SystemRandomNumberGenerator()
        func random(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) } }
        var dataKey = Key()
        dataKey.salt = random(16)
        var passwordKey = Key()
        passwordKey.salt = random(16)
        let spinCount = 100_000
        let secret = random(32)
        let cipher = AESCipher(key: secret)!

        let plain = [UInt8](package)
        var body: [UInt8] = []
        var count = plain.count
        for _ in 0..<8 {
            body.append(UInt8(count & 0xFF))
            count >>= 8
        }
        var segment = 0
        for start in stride(from: 0, to: plain.count, by: 4096) {
            let iv = dataKey.fitted(dataKey.hash(dataKey.salt + little(segment)), to: 16)
            body += cipher.encrypted(padded(Array(plain[start..<min(plain.count, start + 4096)])), iv: iv)
            segment += 1
        }

        let spun = spun(password, key: passwordKey, spinCount: spinCount)
        let iv = passwordKey.salt
        let input = random(16)
        func sealed(_ bytes: [UInt8], _ block: [UInt8]) -> String {
            let cipher = Self.cipher(spun, block: block, key: passwordKey)!
            return Data(cipher.encrypted(padded(bytes), iv: iv)).base64EncodedString()
        }
        let integrityKey = random(64)
        func integrity(_ bytes: [UInt8], _ block: [UInt8]) -> String {
            let iv = dataKey.fitted(dataKey.hash(dataKey.salt + block), to: 16)
            return Data(cipher.encrypted(padded(bytes), iv: iv)).base64EncodedString()
        }
        let xml = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>\r
            <encryption xmlns="http://schemas.microsoft.com/office/2006/encryption" \
            xmlns:p="http://schemas.microsoft.com/office/2006/keyEncryptor/password" \
            xmlns:c="http://schemas.microsoft.com/office/2006/keyEncryptor/certificate">\
            <keyData \(dataKey.attributes)/>\
            <dataIntegrity encryptedHmacKey="\(integrity(integrityKey, integrityKeyBlock))" \
            encryptedHmacValue="\(integrity(authentication(of: body, key: integrityKey, with: dataKey), integrityValueBlock))"/>\
            <keyEncryptors><keyEncryptor uri="http://schemas.microsoft.com/office/2006/keyEncryptor/password">\
            <p:encryptedKey spinCount="\(spinCount)" \(passwordKey.attributes) \
            encryptedVerifierHashInput="\(sealed(input, verifierInputBlock))" \
            encryptedVerifierHashValue="\(sealed(passwordKey.hash(input), verifierValueBlock))" \
            encryptedKeyValue="\(sealed(secret, keyValueBlock))"/>\
            </keyEncryptor></keyEncryptors></encryption>
            """

        func named(_ text: String) -> [UInt8] {
            var bytes = little(text.utf16.count * 2)
            for unit in text.utf16 { bytes += [UInt8(unit & 0xFF), UInt8(unit >> 8)] }
            return bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4)
        }
        let versions = little(1) + little(1) + little(1)
        let map = little(8) + little(1) + little(0x68) + little(1) + little(0)
            + named("EncryptedPackage") + named("StrongEncryptionDataSpace")
        let transform = little(0x58) + little(1) + named("{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}")
            + named("Microsoft.Container.EncryptionTransform") + versions
            + little(0) + little(0) + little(0) + little(4)
        func stream(_ name: String, _ bytes: [UInt8]) -> CompoundFile.Stream { .init(name: name, data: Data(bytes)) }
        var spaceInfo = CompoundFile.Storage(name: "DataSpaceInfo")
        spaceInfo.streams = [stream("StrongEncryptionDataSpace", little(8) + little(1) + named("StrongEncryptionTransform"))]
        var strong = CompoundFile.Storage(name: "StrongEncryptionTransform")
        strong.streams = [stream("\u{6}Primary", transform)]
        var transforms = CompoundFile.Storage(name: "TransformInfo")
        transforms.storages = [strong]
        var spaces = CompoundFile.Storage(name: "\u{6}DataSpaces")
        spaces.streams = [stream("Version", named("Microsoft.Container.DataSpaces") + versions), stream("DataSpaceMap", map)]
        spaces.storages = [spaceInfo, transforms]
        var root = CompoundFile.Storage(name: "Root Entry")
        root.storages = [spaces]
        root.streams = [
            stream("EncryptionInfo", [4, 0, 4, 0, 0x40, 0, 0, 0] + Array(xml.utf8)),
            stream("EncryptedPackage", body),
        ]
        return try CompoundFile(root: root).data()
    }

    /// The keyed hash Excel checks a locked package against before opening
    /// it, made with the hash the package's own key names.
    private static func authentication(of message: [UInt8], key: [UInt8], with dataKey: Key) -> [UInt8] {
        let block = dataKey.hashBlockSize
        var key = key.count > block ? dataKey.hash(key) : key
        key += [UInt8](repeating: 0, count: block - key.count)
        let inner = dataKey.hash(key.map { $0 ^ 0x36 } + message)
        return dataKey.hash(key.map { $0 ^ 0x5C } + inner)
    }
}
