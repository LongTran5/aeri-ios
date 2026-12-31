import XCTest
@testable import Aeri

final class AeriLinkCryptoTests: XCTestCase {
    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// Cross-language deterministic vector verified against Aeri Desktop (Rust) & Aeri Link reference.
    func testSrp6aAndSessionKeysMatchDesktopVectors() {
        let salt = Data(repeating: 0x11, count: 16)
        let secretB = Data(repeating: 0x22, count: 32)
        let secretA = Data(repeating: 0x33, count: 32)

        // Check K multiplier prefix
        XCTAssertTrue(hex(AeriLinkCrypto.K.bigEndianData).hasPrefix("a9c2e2559bf0ebb53f0cbbf62282906b"))

        // Phone side (SRP server)
        let server = AeriPairServer(code: "654321", salt: salt, secret: secretB)
        XCTAssertTrue(hex(server.publicBytes).hasPrefix("e3bddf0df194f742d76fc447e964dbb0"))

        // Desktop side (SRP client)
        let n = AeriLinkCrypto.N
        let g = AeriLinkCrypto.G
        let bNum = BigUInt(bigEndian: server.publicBytes)
        let aSecret = BigUInt(bigEndian: secretA)
        let aPub = g.modPow(aSecret, n)
        XCTAssertTrue(hex(aPub.bigEndianData).hasPrefix("4f59ab71730a7106dea9b34bf12afbec"))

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

        XCTAssertEqual(
            hex(m1),
            "85344e0c267df004bb210ec4600fe87d760f5427f44084a39b7d5054c83e713764a6400f15750cb4fd014ab0ddd0a659b73b831ed53c683866ddcf0685e9a8e7"
        )

        let proven = server.prove(desktopA: aPub.bigEndianData, desktopM1: m1)
        XCTAssertNotNil(proven)
        XCTAssertEqual(proven?.key, clientKey)
        XCTAssertEqual(
            hex(proven!.answerM2),
            "14d89f56c69395e8fe1d526e11175f9f3385359a6805375aa00071eff30a00b8a1967bfbe85014df0abda743ea23c9d2c304f83032a01472516008d07f3a21a1"
        )

        // Pair key & Session keys
        let pKey = AeriLinkCrypto.pairKey(srpKey: proven!.key, phoneId: "0123456789abcdef", desktopId: "fedcba9876543210")
        XCTAssertEqual(hex(pKey), "29155d96769a8faf7c8480e237c9cc4783cac2877effc29c39fc4a7ed2e1cf25")

        let dh1 = AeriOneTimeDH(secret: Data(repeating: 0x44, count: 32))
        let dh2 = AeriOneTimeDH(secret: Data(repeating: 0x55, count: 32))
        let shared = dh1.agree(theirs: dh2.publicBytes)
        XCTAssertNotNil(shared)

        let sk = AeriLinkCrypto.sessionKeys(
            pairKey: pKey,
            dh: shared!,
            phoneNonce: Data(repeating: 0x66, count: 32),
            desktopNonce: Data(repeating: 0x77, count: 32),
            phonePublic: dh1.publicBytes,
            desktopPublic: dh2.publicBytes
        )
        XCTAssertEqual(hex(sk.toDesktop), "5796c7fddece48eb2f59bb12832b386bdfbb97b6dd6f0e4896fcb247b0fe11da")
        XCTAssertEqual(hex(sk.toPhone), "bea23876d102d44642aec390889edb088804953c0e6ee60cc0c8d2150cdef07f")
    }

    func testBlockCipherMultiBlockAndTamperDetection() throws {
        let key = AeriLinkCrypto.randomBytes(32)
        let enc = AeriBlockCipher(keyData: key)
        let dec = AeriBlockCipher(keyData: key)

        let payload = Data(repeating: 0x41, count: 2500) + Data("Aeri Link!".utf8)
        let sealed = try enc.seal(payload)

        var offset = 0
        var recovered = Data()
        while offset < sealed.count {
            let header = sealed.subdata(in: offset..<(offset + 2))
            let size = Int(header[0]) | (Int(header[1]) << 8)
            let body = sealed.subdata(in: (offset + 2)..<(offset + 2 + size + AeriBlockCipher.tagSize))
            let opened = dec.openBlock(header: header, sealedWithTag: body)
            XCTAssertNotNil(opened)
            recovered.append(opened!)
            offset += 2 + size + AeriBlockCipher.tagSize
        }
        XCTAssertEqual(recovered, payload)

        // Tamper test
        var sealed2 = try enc.seal(Data("hello".utf8))
        sealed2[3] ^= 0xFF
        XCTAssertNil(dec.openBlock(header: sealed2.prefix(2), sealedWithTag: sealed2.dropFirst(2)))
    }

    func testSemverComparison() {
        XCTAssertTrue(UpdateManager.isVersion("1.0.1", newerThan: "1.0.0"))
        XCTAssertTrue(UpdateManager.isVersion("1.2.0", newerThan: "1.1.9"))
        XCTAssertFalse(UpdateManager.isVersion("1.0.0", newerThan: "1.0.0"))
        XCTAssertFalse(UpdateManager.isVersion("0.9.9", newerThan: "1.0.0"))
    }

    func testHDArtworkUpgradesAndPlaylistCollageSafety() {
        XCTAssertEqual(
            Track.upgradeArtworkURL("https://yt3.googleusercontent.com/abc123=w120-h120-l90-rj"),
            "https://yt3.googleusercontent.com/abc123=w1200-h1200-l90-rj"
        )
        XCTAssertEqual(
            Track.upgradeArtworkURL("https://lh3.googleusercontent.com/xyz789=w60-h60-l90-rj"),
            "https://lh3.googleusercontent.com/xyz789=w1200-h1200-l90-rj"
        )
        XCTAssertEqual(
            Track.upgradeArtworkURL("https://yt3.ggpht.com/artist1=w120-h120-p-l90-rj"),
            "https://yt3.ggpht.com/artist1=w1200-h1200-p-l90-rj"
        )
        XCTAssertEqual(
            Track.upgradeArtworkURL("https://i.ytimg.com/vi/SqMVXoKijnU/hqdefault.jpg"),
            "https://i.ytimg.com/vi/SqMVXoKijnU/maxresdefault.jpg"
        )
        XCTAssertEqual(
            Track.upgradeArtworkURL("https://i1.sndcdn.com/artworks-SKF1B67ylKziZb6Y-DGcjzw-large.jpg"),
            "https://i1.sndcdn.com/artworks-SKF1B67ylKziZb6Y-DGcjzw-t500x500.jpg"
        )
        let collage = "https://yt3.googleusercontent.com/pl_c/ALED_signed_hash=w544-h544-l90-rj"
        XCTAssertEqual(Track.upgradeArtworkURL(collage), collage)

        let ytTrack = Track(
            id: "SqMVXoKijnU",
            title: "Wtf Bby I'm Lit",
            thumbs: [Thumb(url: "https://i.ytimg.com/vi/SqMVXoKijnU/hqdefault.jpg", width: 480, height: 360)]
        )
        XCTAssertEqual(ytTrack.artworkCandidates.first?.absoluteString, "https://i.ytimg.com/vi/SqMVXoKijnU/maxresdefault.jpg")
        XCTAssertTrue(ytTrack.artworkCandidates.contains { $0.absoluteString.contains("sddefault.jpg") })
    }

    func testSpotifyLinkDetectionAndSourceBadges() {
        let trackLink = ExternalCatalogService.detectSpotifyLink("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT?si=xyz")
        XCTAssertEqual(trackLink?.type, "track")
        XCTAssertEqual(trackLink?.id, "4cOdK2wGLETKBW3PvgPWqT")

        let plLink = ExternalCatalogService.detectSpotifyLink("https://open.spotify.com/intl-vi/playlist/37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(plLink?.type, "playlist")
        XCTAssertEqual(plLink?.id, "37i9dQZF1DXcBWIGoYBM5M")

        let albumUri = ExternalCatalogService.detectSpotifyLink("spotify:album:4aawyAB9vmqN3uQ7FjRGTy")
        XCTAssertEqual(albumUri?.type, "album")
        XCTAssertEqual(albumUri?.id, "4aawyAB9vmqN3uQ7FjRGTy")

        let scTrack = Track(id: "sc:461894841", title: "Khong Ten")
        XCTAssertTrue(scTrack.isSoundCloud)
        XCTAssertEqual(scTrack.sourceLabel, "SoundCloud")

        let spTrack = Track(id: "sp:4cOdK2wGLETKBW3PvgPWqT", title: "Never Gonna Give You Up")
        XCTAssertTrue(spTrack.isCatalogExternal)
        XCTAssertEqual(spTrack.sourceLabel, "Spotify")
    }
}
