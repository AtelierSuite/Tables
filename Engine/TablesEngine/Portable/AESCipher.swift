import Foundation

/// AES in plain Swift, chained block to block, for reading and writing
/// password-protected workbooks on platforms without a system cipher.
struct AESCipher {
    private static let box: [UInt8] = {
        // The substitution box, built from inverses in GF(2^8) rather than written out.
        var box = [UInt8](repeating: 0, count: 256)
        var p: UInt8 = 1, q: UInt8 = 1
        repeat {
            p = p ^ (p << 1) ^ (p & 0x80 != 0 ? 0x1B : 0)
            q ^= q << 1
            q ^= q << 2
            q ^= q << 4
            if q & 0x80 != 0 { q ^= 0x09 }
            let x = q ^ (q << 1 | q >> 7) ^ (q << 2 | q >> 6) ^ (q << 3 | q >> 5) ^ (q << 4 | q >> 4)
            box[Int(p)] = x ^ 0x63
        } while p != 1
        box[0] = 0x63
        return box
    }()

    private static let inverseBox: [UInt8] = {
        var inverse = [UInt8](repeating: 0, count: 256)
        for (index, value) in box.enumerated() { inverse[Int(value)] = UInt8(index) }
        return inverse
    }()

    private static func times(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var a = a, b = b, product: UInt8 = 0
        while b != 0 {
            if b & 1 != 0 { product ^= a }
            a = (a << 1) ^ (a & 0x80 != 0 ? 0x1B : 0)
            b >>= 1
        }
        return product
    }

    private static let by2 = (0..<256).map { times(UInt8($0), 2) }
    private static let by3 = (0..<256).map { times(UInt8($0), 3) }
    private static let by9 = (0..<256).map { times(UInt8($0), 9) }
    private static let by11 = (0..<256).map { times(UInt8($0), 11) }
    private static let by13 = (0..<256).map { times(UInt8($0), 13) }
    private static let by14 = (0..<256).map { times(UInt8($0), 14) }

    private let roundKeys: [UInt8]
    private let rounds: Int

    /// Nil unless the key is 16, 24 or 32 bytes.
    init?(key: [UInt8]) {
        guard [16, 24, 32].contains(key.count) else { return nil }
        let words = key.count / 4
        rounds = words + 6
        var expanded = key
        var constant: UInt8 = 1
        while expanded.count < 16 * (rounds + 1) {
            var word = Array(expanded[(expanded.count - 4)...])
            let index = expanded.count / 4
            if index % words == 0 {
                word = [Self.box[Int(word[1])] ^ constant, Self.box[Int(word[2])], Self.box[Int(word[3])], Self.box[Int(word[0])]]
                constant = Self.times(constant, 2)
            } else if words > 6, index % words == 4 {
                word = word.map { Self.box[Int($0)] }
            }
            for offset in 0..<4 { expanded.append(expanded[expanded.count - key.count] ^ word[offset]) }
        }
        roundKeys = expanded
    }

    private func encrypt(_ state: inout [UInt8]) {
        func add(_ round: Int) { for index in 0..<16 { state[index] ^= roundKeys[round * 16 + index] } }
        add(0)
        for round in 1...rounds {
            var next = [UInt8](repeating: 0, count: 16)
            for column in 0..<4 {
                for row in 0..<4 { next[column * 4 + row] = Self.box[Int(state[((column + row) % 4) * 4 + row])] }
            }
            if round < rounds {
                for column in 0..<4 {
                    let a = Int(next[column * 4]), b = Int(next[column * 4 + 1])
                    let c = Int(next[column * 4 + 2]), d = Int(next[column * 4 + 3])
                    state[column * 4] = Self.by2[a] ^ Self.by3[b] ^ UInt8(c) ^ UInt8(d)
                    state[column * 4 + 1] = UInt8(a) ^ Self.by2[b] ^ Self.by3[c] ^ UInt8(d)
                    state[column * 4 + 2] = UInt8(a) ^ UInt8(b) ^ Self.by2[c] ^ Self.by3[d]
                    state[column * 4 + 3] = Self.by3[a] ^ UInt8(b) ^ UInt8(c) ^ Self.by2[d]
                }
            } else {
                state = next
            }
            add(round)
        }
    }

    private func decrypt(_ state: inout [UInt8]) {
        func add(_ round: Int) { for index in 0..<16 { state[index] ^= roundKeys[round * 16 + index] } }
        add(rounds)
        for round in stride(from: rounds - 1, through: 0, by: -1) {
            var next = [UInt8](repeating: 0, count: 16)
            for column in 0..<4 {
                for row in 0..<4 { next[((column + row) % 4) * 4 + row] = Self.inverseBox[Int(state[column * 4 + row])] }
            }
            state = next
            add(round)
            guard round > 0 else { break }
            for column in 0..<4 {
                let a = Int(state[column * 4]), b = Int(state[column * 4 + 1])
                let c = Int(state[column * 4 + 2]), d = Int(state[column * 4 + 3])
                state[column * 4] = Self.by14[a] ^ Self.by11[b] ^ Self.by13[c] ^ Self.by9[d]
                state[column * 4 + 1] = Self.by9[a] ^ Self.by14[b] ^ Self.by11[c] ^ Self.by13[d]
                state[column * 4 + 2] = Self.by13[a] ^ Self.by9[b] ^ Self.by14[c] ^ Self.by11[d]
                state[column * 4 + 3] = Self.by11[a] ^ Self.by13[b] ^ Self.by9[c] ^ Self.by14[d]
            }
        }
    }

    /// `bytes`, a whole number of blocks, encrypted with each block chained to the one before.
    func encrypted(_ bytes: [UInt8], iv: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var previous = iv
        for start in stride(from: 0, to: bytes.count - 15, by: 16) {
            var block = Array(bytes[start..<(start + 16)])
            for index in 0..<16 { block[index] ^= previous[index] }
            encrypt(&block)
            out += block
            previous = block
        }
        return out
    }

    func decrypted(_ bytes: [UInt8], iv: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var previous = iv
        for start in stride(from: 0, to: bytes.count - 15, by: 16) {
            let cipher = Array(bytes[start..<(start + 16)])
            var block = cipher
            decrypt(&block)
            for index in 0..<16 { block[index] ^= previous[index] }
            out += block
            previous = cipher
        }
        return out
    }
}
