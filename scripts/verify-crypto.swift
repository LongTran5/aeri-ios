import Foundation

func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

func check(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

// 1. Cross-language deterministic RFC 5054 SRP-6a + DH + HKDF-SHA512 vectors (matched against Aeri Desktop Rust)
let salt = Data(repeating: 0x11, count: 16)
let secretB = Data(repeating: 0x22, count: 32)
let secretA = Data(repeating: 0x33, count: 32)

check(hex(AeriLinkCrypto.K.bigEndianData).hasPrefix("a9c2e2559bf0ebb53f0cbbf62282906b"), "K multiplier prefix")

let server = AeriPairServer(code: "654321", salt: salt, secret: secretB)
check(hex(server.publicBytes).hasPrefix("e3bddf0df194f742d76fc447e964dbb0"), "SRP server B prefix")

let n = AeriLinkCrypto.N
let g = AeriLinkCrypto.G
let bNum = BigUInt(bigEndian: server.publicBytes)
let aSecret = BigUInt(bigEndian: secretA)
let aPub = g.modPow(aSecret, n)
check(hex(aPub.bigEndianData).hasPrefix("4f59ab71730a7106dea9b34bf12afbec"), "SRP client A prefix")

let u = BigUInt(bigEndian: AeriLinkCrypto.sha512(
    aPub.paddedBigEndianData(length: AeriLinkCrypto.publicBytes),
    bNum.paddedBigEndianData(length: AeriLinkCrypto.publicBytes)
))
let x = BigUInt(bigEndian: AeriLinkCrypto.sha512(
    salt,
    AeriLinkCrypto.sha512(AeriLinkCrypto.user, Data(":".utf8), Data("654321".utf8))
))
let kgx = (AeriLinkCrypto.K * g.modPow(x, n)).modulo(n)
let base = ((bNum.modulo(n) + n) - kgx).modulo(n)
let s = base.modPow(aSecret + u * x, n)
let clientKey = AeriLinkCrypto.sha512(s.bigEndianData)
let m1 = AeriLinkCrypto.srpProof(salt: salt, aBytes: aPub.bigEndianData, bBytes: server.publicBytes, key: clientKey)

check(
    hex(m1) == "85344e0c267df004bb210ec4600fe87d760f5427f44084a39b7d5054c83e713764a6400f15750cb4fd014ab0ddd0a659b73b831ed53c683866ddcf0685e9a8e7",
    "SRP M1 matches exact desktop vector"
)

guard let proven = server.prove(desktopA: aPub.bigEndianData, desktopM1: m1) else {
    check(false, "server.prove returned nil")
    exit(1)
}
check(proven.key == clientKey, "SRP shared keys equal")
check(
    hex(proven.answerM2) == "14d89f56c69395e8fe1d526e11175f9f3385359a6805375aa00071eff30a00b8a1967bfbe85014df0abda743ea23c9d2c304f83032a01472516008d07f3a21a1",
    "SRP M2 matches exact desktop vector"
)

let pKey = AeriLinkCrypto.pairKey(srpKey: proven.key, phoneId: "0123456789abcdef", desktopId: "fedcba9876543210")
check(hex(pKey) == "29155d96769a8faf7c8480e237c9cc4783cac2877effc29c39fc4a7ed2e1cf25", "pairKey matches desktop vector")

let dh1 = AeriOneTimeDH(secret: Data(repeating: 0x44, count: 32))
let dh2 = AeriOneTimeDH(secret: Data(repeating: 0x55, count: 32))
guard let shared = dh1.agree(theirs: dh2.publicBytes) else {
    check(false, "DH agree returned nil")
    exit(1)
}

let sk = AeriLinkCrypto.sessionKeys(
    pairKey: pKey,
    dh: shared,
    phoneNonce: Data(repeating: 0x66, count: 32),
    desktopNonce: Data(repeating: 0x77, count: 32),
    phonePublic: dh1.publicBytes,
    desktopPublic: dh2.publicBytes
)
check(hex(sk.toDesktop) == "5796c7fddece48eb2f59bb12832b386bdfbb97b6dd6f0e4896fcb247b0fe11da", "session toDesktop key matches")
check(hex(sk.toPhone) == "bea23876d102d44642aec390889edb088804953c0e6ee60cc0c8d2150cdef07f", "session toPhone key matches")

// 2. ChaCha20-Poly1305 BlockCipher multi-block & tamper test
let key = AeriLinkCrypto.randomBytes(32)
let enc = AeriBlockCipher(keyData: key)
let dec = AeriBlockCipher(keyData: key)
let payload = Data(repeating: 0x41, count: 2500) + Data("Aeri Link!".utf8)
let sealed = try! enc.seal(payload)
var offset = 0
var recovered = Data()
while offset < sealed.count {
    let header = sealed.subdata(in: offset..<(offset + 2))
    let size = Int(header[0]) | (Int(header[1]) << 8)
    let body = sealed.subdata(in: (offset + 2)..<(offset + 2 + size + AeriBlockCipher.tagSize))
    guard let opened = dec.openBlock(header: header, sealedWithTag: body) else {
        check(false, "BlockCipher openBlock failed")
        exit(1)
    }
    recovered.append(opened)
    offset += 2 + size + AeriBlockCipher.tagSize
}
check(recovered == payload, "Multi-block ChaCha20-Poly1305 roundtrip matches")

var sealed2 = try! enc.seal(Data("hello".utf8))
sealed2[3] ^= 0xFF
check(dec.openBlock(header: sealed2.prefix(2), sealedWithTag: sealed2.dropFirst(2)) == nil, "Tampered block rejected")

print("ALL SWIFT AERI LINK CRYPTO VECTORS PASSED 100%!")
