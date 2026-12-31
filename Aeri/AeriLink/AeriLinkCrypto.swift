import Foundation
import CryptoKit
import Security

/// Exact Swift port of Aeri Link v1 cryptography matching:
/// - `grapedjuice/aeri`: `src/airplay/pair.rs`, `src/aerilink.rs`
/// - `grapedjuice/aeri-mobile`: `LinkCrypto.kt`
enum AeriLinkCrypto {
    static let publicBytes = 384
    static let user = Data("aeri-link".utf8)
    static let magic = Data([0x41, 0x45, 0x52, 0x49, 0x01]) // "AERI\x01"

    private static let nHex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
        "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
        "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F" +
        "83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B" +
        "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510" +
        "15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7" +
        "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C" +
        "BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF"

    static let N: BigUInt = BigUInt(hex: nHex)!
    static let G: BigUInt = BigUInt(5)
    static let K: BigUInt = BigUInt(bigEndian: sha512(N.bigEndianData, G.paddedBigEndianData(length: publicBytes)))

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for i in 0..<count { bytes[i] = UInt8.random(in: 0...255) }
        }
        return Data(bytes)
    }

    static func newDeviceId() -> String {
        randomBytes(8).map { String(format: "%02x", $0) }.joined()
    }

    static func isValidDeviceId(_ id: String) -> Bool {
        guard id.count == 16 else { return false }
        return id.utf8.allSatisfy { b in (b >= 48 && b <= 57) || (b >= 97 && b <= 102) }
    }

    static func sha512(_ parts: Data...) -> Data {
        var hasher = SHA512()
        for p in parts { hasher.update(data: p) }
        return Data(hasher.finalize())
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    static func hkdf32(ikm: Data, salt: Data, info: Data) -> Data {
        let derived = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: salt,
            info: info,
            outputByteCount: 32
        )
        return derived.withUnsafeBytes { Data($0) }
    }

    static func verifier(pin: String, salt: Data) -> BigUInt {
        let inner = sha512(user, Data(":".utf8), Data(pin.utf8))
        let x = BigUInt(bigEndian: sha512(salt, inner))
        return G.modPow(x, N)
    }

    static func srpProof(salt: Data, aBytes: Data, bBytes: Data, key: Data) -> Data {
        let hn = sha512(N.bigEndianData)
        let hg = sha512(G.bigEndianData)
        var both = Data(count: hn.count)
        for i in 0..<hn.count {
            both[i] = hn[i] ^ hg[i]
        }
        return sha512(both, sha512(user), salt, aBytes, bBytes, key)
    }

    static func pairKey(srpKey: Data, phoneId: String, desktopId: String) -> Data {
        hkdf32(
            ikm: srpKey,
            salt: Data((phoneId + desktopId).utf8),
            info: Data("aeri-link pair".utf8)
        )
    }

    static func sessionKeys(
        pairKey: Data,
        dh: Data,
        phoneNonce: Data,
        desktopNonce: Data,
        phonePublic: Data,
        desktopPublic: Data
    ) -> (toDesktop: Data, toPhone: Data) {
        let ikm = pairKey + dh
        let salt = phoneNonce + desktopNonce
        let toDesktop = hkdf32(ikm: ikm, salt: salt, info: Data("aeri-link p2d".utf8) + phonePublic + desktopPublic)
        let toPhone = hkdf32(ikm: ikm, salt: salt, info: Data("aeri-link d2p".utf8) + phonePublic + desktopPublic)
        return (toDesktop, toPhone)
    }
}

/// Phone half of SRP-6a pairing (server role).
final class AeriPairServer: @unchecked Sendable {
    let salt: Data
    let publicBytes: Data
    private let b: BigUInt
    private let v: BigUInt

    struct Proven {
        let answerM2: Data
        let key: Data
    }

    init(code: String, salt: Data = AeriLinkCrypto.randomBytes(16), secret: Data = AeriLinkCrypto.randomBytes(32)) {
        self.salt = salt
        self.b = BigUInt(bigEndian: secret)
        self.v = AeriLinkCrypto.verifier(pin: code, salt: salt)
        let pub = (AeriLinkCrypto.K * v + AeriLinkCrypto.G.modPow(b, AeriLinkCrypto.N)).modulo(AeriLinkCrypto.N)
        self.publicBytes = pub.bigEndianData
    }

    func prove(desktopA: Data, desktopM1: Data) -> Proven? {
        guard !desktopA.isEmpty, desktopA.count <= AeriLinkCrypto.publicBytes, desktopM1.count == 64 else {
            return nil
        }
        let n = AeriLinkCrypto.N
        let theirs = BigUInt(bigEndian: desktopA)
        guard !theirs.modulo(n).isZero else { return nil }
        let bNum = BigUInt(bigEndian: publicBytes)
        let u = BigUInt(bigEndian: AeriLinkCrypto.sha512(
            theirs.paddedBigEndianData(length: AeriLinkCrypto.publicBytes),
            bNum.paddedBigEndianData(length: AeriLinkCrypto.publicBytes)
        ))
        guard !u.isZero else { return nil }
        let base = (theirs * v.modPow(u, n)).modulo(n)
        let s = base.modPow(b, n)
        let key = AeriLinkCrypto.sha512(s.bigEndianData)
        let aBytes = theirs.bigEndianData
        let expectedM1 = AeriLinkCrypto.srpProof(salt: salt, aBytes: aBytes, bBytes: publicBytes, key: key)
        guard AeriLinkCrypto.constantTimeEqual(expectedM1, desktopM1) else { return nil }
        let m2 = AeriLinkCrypto.sha512(aBytes, desktopM1, key)
        return Proven(answerM2: m2, key: key)
    }
}

/// Ephemeral 3072-bit Diffie-Hellman exchange per session.
final class AeriOneTimeDH: @unchecked Sendable {
    private var r: BigUInt?
    let publicBytes: Data

    init(secret: Data = AeriLinkCrypto.randomBytes(32)) {
        let mine = BigUInt(bigEndian: secret)
        self.r = mine
        self.publicBytes = AeriLinkCrypto.G.modPow(mine, AeriLinkCrypto.N)
            .paddedBigEndianData(length: AeriLinkCrypto.publicBytes)
    }

    func agree(theirs: Data) -> Data? {
        guard let mine = r else { return nil }
        r = nil
        guard theirs.count == AeriLinkCrypto.publicBytes else { return nil }
        let n = AeriLinkCrypto.N
        let e = BigUInt(bigEndian: theirs).modulo(n)
        guard !e.isZero, e != .one, e != (n - .one) else { return nil }
        return e.modPow(mine, n).paddedBigEndianData(length: AeriLinkCrypto.publicBytes)
    }
}

/// ChaCha20-Poly1305 1024-byte block stream cipher matching Aeri Desktop's `airplay::pair::Cipher`.
final class AeriBlockCipher {
    static let blockSize = 1024
    static let tagSize = 16

    private let key: SymmetricKey
    private var counter: UInt64 = 0

    init(keyData: Data) {
        self.key = SymmetricKey(data: keyData)
    }

    private func nextNonce() throws -> ChaChaPoly.Nonce {
        var bytes = Data(repeating: 0, count: 12)
        var le = counter.littleEndian
        withUnsafeBytes(of: &le) { ptr in
            bytes.replaceSubrange(4..<12, with: ptr)
        }
        counter &+= 1
        return try ChaChaPoly.Nonce(data: bytes)
    }

    func seal(_ plain: Data) throws -> Data {
        var out = Data()
        out.reserveCapacity(plain.count + ((plain.count + Self.blockSize - 1) / Self.blockSize) * (2 + Self.tagSize))
        var offset = 0
        while offset < plain.count {
            let size = min(Self.blockSize, plain.count - offset)
            let chunk = plain.subdata(in: offset..<(offset + size))
            var lenLE = UInt16(size).littleEndian
            let aad = withUnsafeBytes(of: &lenLE) { Data($0) }
            let sealed = try ChaChaPoly.seal(chunk, using: key, nonce: nextNonce(), authenticating: aad)
            out.append(aad)
            out.append(sealed.ciphertext)
            out.append(sealed.tag)
            offset += size
        }
        return out
    }

    func openBlock(header: Data, sealedWithTag: Data) -> Data? {
        guard header.count == 2 else { return nil }
        let size = Int(header[header.startIndex]) | (Int(header[header.startIndex + 1]) << 8)
        guard size >= 1, size <= Self.blockSize, sealedWithTag.count == size + Self.tagSize else { return nil }
        let ciphertext = sealedWithTag.prefix(size)
        let tag = sealedWithTag.suffix(Self.tagSize)
        do {
            let box = try ChaChaPoly.SealedBox(nonce: nextNonce(), ciphertext: ciphertext, tag: tag)
            return try ChaChaPoly.open(box, using: key, authenticating: header)
        } catch {
            return nil
        }
    }
}
