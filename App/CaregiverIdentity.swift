import CryptoKit
import Foundation

enum CaregiverIdentity {
  static var project: String {
    guard case .configured(let url, _) = SyncConfig.current else { return "unconfigured" }
    return SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }
      .joined()
  }

  /// Never send the journal's persistent local marker or reuse its recovery nonce in another account.
  static func recoveryKey(marker: UUID, user: UUID, project: String) -> UUID {
    let key = SymmetricKey(data: Data(marker.uuidString.utf8))
    let digest = HMAC<SHA256>.authenticationCode(
      for: Data("membership-v1:\(project):\(user.uuidString)".utf8), using: key)
    return digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }
}
