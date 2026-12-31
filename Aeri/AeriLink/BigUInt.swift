import Foundation

/// Pure-Swift unsigned arbitrary-precision integer (base 2^32, little-endian limbs)
/// designed specifically for RFC 5054 3072-bit SRP-6a and Diffie-Hellman in Aeri Link.
/// Zero external package dependencies.
struct BigUInt: Equatable, Comparable, Sendable {
    /// Little-endian 32-bit limbs (`limbs[0]` is least significant). Normalized: no trailing zeros.
    private(set) var limbs: [UInt32]

    static let zero = BigUInt(limbs: [])
    static let one = BigUInt(limbs: [1])

    init(limbs: [UInt32]) {
        var trimmed = limbs
        while let last = trimmed.last, last == 0 {
            trimmed.removeLast()
        }
        self.limbs = trimmed
    }

    init(_ value: UInt64) {
        if value == 0 {
            self.limbs = []
        } else {
            let lo = UInt32(truncatingIfNeeded: value)
            let hi = UInt32(truncatingIfNeeded: value >> 32)
            self.limbs = hi == 0 ? [lo] : [lo, hi]
        }
    }

    init(bigEndian data: Data) {
        var bytes = Array(data)
        while let first = bytes.first, first == 0 {
            bytes.removeFirst()
        }
        if bytes.isEmpty {
            self.init(limbs: [])
            return
        }
        var result: [UInt32] = []
        result.reserveCapacity((bytes.count + 3) / 4)
        var i = bytes.count
        while i > 0 {
            let start = max(0, i - 4)
            var word: UInt32 = 0
            for j in start..<i {
                word = (word << 8) | UInt32(bytes[j])
            }
            result.append(word)
            i = start
        }
        self.init(limbs: result)
    }

    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            self = .zero
            return
        }
        let padded = cleaned.count % 2 == 1 ? "0" + cleaned : cleaned
        var bytes: [UInt8] = []
        bytes.reserveCapacity(padded.count / 2)
        var idx = padded.startIndex
        while idx < padded.endIndex {
            let next = padded.index(idx, offsetBy: 2)
            guard let b = UInt8(padded[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        self.init(bigEndian: Data(bytes))
    }

    var isZero: Bool { limbs.isEmpty }

    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    /// Minimal big-endian bytes without leading zero (matches Rust `BigUint::to_bytes_be()` and `LinkCrypto.bytes`).
    var bigEndianData: Data {
        if limbs.isEmpty { return Data([0]) }
        var out: [UInt8] = []
        out.reserveCapacity(limbs.count * 4)
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let w = limbs[i]
            out.append(UInt8((w >> 24) & 0xFF))
            out.append(UInt8((w >> 16) & 0xFF))
            out.append(UInt8((w >> 8) & 0xFF))
            out.append(UInt8(w & 0xFF))
        }
        while out.count > 1 && out.first == 0 {
            out.removeFirst()
        }
        return Data(out)
    }

    /// Big-endian left-padded with zeros to `length` bytes.
    func paddedBigEndianData(length: Int) -> Data {
        let raw = bigEndianData
        if raw.count >= length {
            return raw.suffix(length)
        }
        return Data(repeating: 0, count: length - raw.count) + raw
    }

    // MARK: - Comparison

    static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count < rhs.limbs.count
        }
        for i in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
            if lhs.limbs[i] != rhs.limbs[i] {
                return lhs.limbs[i] < rhs.limbs[i]
            }
        }
        return false
    }

    // MARK: - Arithmetic

    static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        let n = max(lhs.limbs.count, rhs.limbs.count)
        var out: [UInt32] = []
        out.reserveCapacity(n + 1)
        var carry: UInt64 = 0
        for i in 0..<n {
            let a = i < lhs.limbs.count ? UInt64(lhs.limbs[i]) : 0
            let b = i < rhs.limbs.count ? UInt64(rhs.limbs[i]) : 0
            let sum = a + b + carry
            out.append(UInt32(truncatingIfNeeded: sum))
            carry = sum >> 32
        }
        if carry > 0 {
            out.append(UInt32(truncatingIfNeeded: carry))
        }
        return BigUInt(limbs: out)
    }

    /// Unsigned subtraction assuming `lhs >= rhs`. Returns `.zero` if `lhs <= rhs`.
    static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        guard lhs > rhs else { return .zero }
        var out = lhs.limbs
        var borrow: Int64 = 0
        for i in 0..<out.count {
            let a = Int64(out[i])
            let b = i < rhs.limbs.count ? Int64(rhs.limbs[i]) : 0
            var diff = a - b - borrow
            if diff < 0 {
                diff += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            out[i] = UInt32(truncatingIfNeeded: diff)
        }
        return BigUInt(limbs: out)
    }

    mutating func subtractInPlace(_ rhs: BigUInt) {
        var borrow: Int64 = 0
        for i in 0..<limbs.count {
            let a = Int64(limbs[i])
            let b = i < rhs.limbs.count ? Int64(rhs.limbs[i]) : 0
            var diff = a - b - borrow
            if diff < 0 {
                diff += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            limbs[i] = UInt32(truncatingIfNeeded: diff)
        }
        while let last = limbs.last, last == 0 {
            limbs.removeLast()
        }
    }

    static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        if lhs.isZero || rhs.isZero { return .zero }
        var out = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            let a = UInt64(lhs.limbs[i])
            if a == 0 { continue }
            var carry: UInt64 = 0
            for j in 0..<rhs.limbs.count {
                let prod = a * UInt64(rhs.limbs[j]) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: prod)
                carry = prod >> 32
            }
            var k = i + rhs.limbs.count
            while carry > 0 {
                let sum = UInt64(out[k]) + carry
                out[k] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
                k += 1
            }
        }
        return BigUInt(limbs: out)
    }

    func shiftedLeft(by bits: Int) -> BigUInt {
        if isZero || bits <= 0 { return self }
        let wordShift = bits / 32
        let bitShift = bits % 32
        var out = [UInt32](repeating: 0, count: wordShift + limbs.count + (bitShift > 0 ? 1 : 0))
        if bitShift == 0 {
            for i in 0..<limbs.count {
                out[i + wordShift] = limbs[i]
            }
        } else {
            var carry: UInt32 = 0
            for i in 0..<limbs.count {
                let w = limbs[i]
                out[i + wordShift] = (w << bitShift) | carry
                carry = w >> (32 - bitShift)
            }
            out[limbs.count + wordShift] = carry
        }
        return BigUInt(limbs: out)
    }

    mutating func shiftRightOneInPlace() {
        if limbs.isEmpty { return }
        var carry: UInt32 = 0
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let w = limbs[i]
            limbs[i] = (w >> 1) | (carry << 31)
            carry = w & 1
        }
        while let last = limbs.last, last == 0 {
            limbs.removeLast()
        }
    }

    private static func shiftLeftSmall(_ a: [UInt32], by bits: Int) -> [UInt32] {
        guard bits > 0, !a.isEmpty else { return a }
        var out = [UInt32](repeating: 0, count: a.count + 1)
        var carry: UInt32 = 0
        for i in 0..<a.count {
            let w = a[i]
            out[i] = (w << bits) | carry
            carry = w >> (32 - bits)
        }
        out[a.count] = carry
        while let last = out.last, last == 0 { out.removeLast() }
        return out
    }

    private static func shiftRightSmall(_ a: [UInt32], by bits: Int) -> [UInt32] {
        guard bits > 0, !a.isEmpty else { return a }
        var out = [UInt32](repeating: 0, count: a.count)
        var carry: UInt32 = 0
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            let w = a[i]
            out[i] = (w >> bits) | carry
            carry = w << (32 - bits)
        }
        while let last = out.last, last == 0 { out.removeLast() }
        return out
    }

    /// Exact unsigned remainder `self % modulus` using 32-bit word Knuth Algorithm D (30x faster than bit-by-bit).
    func modulo(_ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero, "Division by zero")
        if self < modulus { return self }

        let n = modulus.limbs.count
        if n == 1 {
            let d = UInt64(modulus.limbs[0])
            var rem: UInt64 = 0
            for i in stride(from: limbs.count - 1, through: 0, by: -1) {
                rem = ((rem << 32) | UInt64(limbs[i])) % d
            }
            return rem == 0 ? .zero : BigUInt(limbs: [UInt32(truncatingIfNeeded: rem)])
        }

        let s = modulus.limbs[n - 1].leadingZeroBitCount
        let v = Self.shiftLeftSmall(modulus.limbs, by: s)
        var u = Self.shiftLeftSmall(limbs, by: s)
        let m = u.count - n
        if u.count < m + n + 1 {
            u.append(contentsOf: repeatElement(0, count: (m + n + 1) - u.count))
        }

        let base: UInt64 = 1 << 32
        let vn1 = UInt64(v[n - 1])
        let vn2 = UInt64(v[n - 2])

        for j in stride(from: m, through: 0, by: -1) {
            let ujn = UInt64(u[j + n])
            let ujn1 = UInt64(u[j + n - 1])
            let ujn2 = UInt64(u[j + n - 2])

            let num = (ujn << 32) | ujn1
            var qhat = num / vn1
            var rhat = num % vn1

            while qhat >= base || qhat * vn2 > (rhat << 32) + ujn2 {
                qhat -= 1
                rhat += vn1
                if rhat >= base { break }
            }

            var borrow: Int64 = 0
            for i in 0..<n {
                let p = qhat * UInt64(v[i])
                let pLo = Int64(p & 0xFFFF_FFFF)
                let pHi = Int64(p >> 32)
                let t = Int64(u[j + i]) - pLo - borrow
                u[j + i] = UInt32(truncatingIfNeeded: t)
                borrow = pHi - (t >> 32)
            }
            let tLast = Int64(u[j + n]) - borrow
            u[j + n] = UInt32(truncatingIfNeeded: tLast)

            if tLast < 0 {
                var carry: UInt64 = 0
                for i in 0..<n {
                    let sum = UInt64(u[j + i]) + UInt64(v[i]) + carry
                    u[j + i] = UInt32(truncatingIfNeeded: sum)
                    carry = sum >> 32
                }
                u[j + n] = UInt32(truncatingIfNeeded: UInt64(u[j + n]) + carry)
            }
        }

        var remLimbs = Array(u.prefix(n))
        while let last = remLimbs.last, last == 0 { remLimbs.removeLast() }
        return BigUInt(limbs: Self.shiftRightSmall(remLimbs, by: s))
    }

    /// Modular exponentiation `(self ^ exponent) mod modulus` via binary square-and-multiply.
    func modPow(_ exponent: BigUInt, _ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero, "Modulus must be non-zero")
        if modulus == .one { return .zero }
        var result = BigUInt.one
        var base = self.modulo(modulus)
        let totalBits = exponent.bitWidth
        for bitIdx in 0..<totalBits {
            let limb = exponent.limbs[bitIdx / 32]
            if ((limb >> (bitIdx % 32)) & 1) == 1 {
                result = (result * base).modulo(modulus)
            }
            if bitIdx + 1 < totalBits {
                base = (base * base).modulo(modulus)
            }
        }
        return result
    }
}
