import XCTest
import CryptoKit
@testable import SinMinionsCore

/// Офлайн-подпись обновления: второй замок поверх подписи кода.
final class UpdateSignatureTests: XCTestCase {
    func testEveryPinnedKeyParses() {
        XCTAssertFalse(UpdateSignature.publicKeys.isEmpty)
        XCTAssertEqual(UpdateSignature.trustedKeys.count, UpdateSignature.publicKeys.count)
    }

    /// Подпись сделана `openssl pkeyutl -sign -rawin` закрытым ключом релизов: проверяет,
    /// что формат scripts/sign-release.sh и CryptoKit совпадают и что зашит верный ключ.
    func testOpenSSLVectorVerifiesWithPinnedKey() throws {
        let message = Data("SinMinions update signature test vector".utf8)
        let signature = try XCTUnwrap(UpdateSignature.parse(
            "k7LK4nYQbVYG51XomnRP22OpRa2rsdUv9r6EsdPl2gv4TSnP/+1seVfrBHTOY09W2MfP3D9EUqdhkSzUsk82AA==\n"
        ))
        XCTAssertTrue(UpdateSignature.isValid(signature: signature, for: message))
        XCTAssertFalse(UpdateSignature.isValid(signature: signature, for: message + Data([0])))
    }

    func testForeignKeyIsRejected() throws {
        let foreign = Curve25519.Signing.PrivateKey()
        let archive = Data("архив".utf8)
        let signature = try foreign.signature(for: archive)
        XCTAssertFalse(UpdateSignature.isValid(signature: signature, for: archive))
        XCTAssertTrue(UpdateSignature.isValid(signature: signature, for: archive, keys: [foreign.publicKey]))
    }

    func testParseRejectsGarbage() {
        XCTAssertNil(UpdateSignature.parse(""))
        XCTAssertNil(UpdateSignature.parse("not base64!"))
        XCTAssertNil(UpdateSignature.parse(Data(repeating: 1, count: 32).base64EncodedString()))
        XCTAssertNotNil(UpdateSignature.parse(Data(repeating: 1, count: 64).base64EncodedString()))
    }

    func testFallbackReleasePointsAtSignature() throws {
        let release = try XCTUnwrap(ReleaseFeed.fallback(tag: "v1.2.3"))
        XCTAssertEqual(
            release.signatureURL?.absoluteString,
            "https://github.com/claudesiniakov/sinminions/releases/download/v1.2.3/SinMinions.zip.sig"
        )
    }
}
