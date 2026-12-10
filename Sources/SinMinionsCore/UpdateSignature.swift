import Foundation
import CryptoKit

/// Подпись архива обновления офлайн-ключом Ed25519.
///
/// Подпись кода (`SigningIdentity`) делается в CI, и ключ от неё живёт в секретах GitHub.
/// Эта подпись — второй, независимый от GitHub замок: закрытый ключ хранится вне GitHub,
/// и архив подписывается им после сборки (`scripts/sign-release.sh`). Чтобы подсунуть
/// обновление, нужно завладеть обоими ключами.
///
/// Как и у отпечатков сертификата, ключей может быть несколько: при смене ключа выходит
/// переходная версия с двумя, после чего старый убирается.
public enum UpdateSignature {
    /// Ed25519, 32 байта открытого ключа в base64.
    public static let publicKeys: [String] = [
        "TDGYoQCy3SE7VWm6P/ALZ4efcgyYLkfcxtjBwNlc6Zs=",
    ]

    /// Имя файла подписи рядом с архивом в релизе.
    public static let fileName = ReleaseFeed.archiveName + ".sig"
    /// Предел размера архива: проверка подписи читает его целиком.
    public static let maxArchiveBytes: Int64 = 100 * 1024 * 1024
    public static let maxSignatureBytes = 1024

    public static var trustedKeys: [Curve25519.Signing.PublicKey] {
        publicKeys
            .compactMap { Data(base64Encoded: $0) }
            .compactMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
    }

    /// Подпись из файла `.sig`: 64 байта в base64, пробелы и переводы строк по краям допустимы.
    public static func parse(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: trimmed), data.count == 64 else { return nil }
        return data
    }

    public static func isValid(
        signature: Data, for archive: Data, keys: [Curve25519.Signing.PublicKey] = trustedKeys
    ) -> Bool {
        keys.contains { $0.isValidSignature(signature, for: archive) }
    }

    public static func isValid(signature: Data, forArchiveAt url: URL) throws -> Bool {
        isValid(signature: signature, for: try Data(contentsOf: url, options: .mappedIfSafe))
    }
}
