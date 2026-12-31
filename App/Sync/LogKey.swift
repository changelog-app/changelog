import CryptoKit
import Foundation

/// A shared log's secret (ADR 0028). Never `Codable`, never printed.
struct LogKey: Equatable, Sendable, KeepsQuiet {
  let logID: UUID
  private let secret: SymmetricKey

  /// The key of a new log. Its ID is made here too.
  init() {
    logID = UUID()
    secret = SymmetricKey(size: .bits256)
  }

  init?(logID: UUID, bytes: Data) {
    guard bytes.count == 32 else { return nil }
    self.logID = logID
    secret = SymmetricKey(data: bytes)
  }

  /// Only for the Keychain and the QR code.
  var bytes: Data { secret.withUnsafeBytes { Data($0) } }

  /// Opens uploads and names.
  var logValue: SymmetricKey { derived("changelog/1/log") }
  /// Opens the widget box. All the widget extension gets.
  var widgetValue: SymmetricKey { derived("changelog/1/widget") }
  private var uploadIDValue: SymmetricKey { derived("changelog/1/id") }
  /// The server has it too. Tells whether a key fits its log and nothing about the other values.
  var check: Data { derived("changelog/1/check").withUnsafeBytes { Data($0) } }

  /// The same content gives the same ID, so the server stores it once.
  /// - Parameters:
  ///   - content: The lines as they go into the box, see `LogBox.content`.
  ///   - attempt: One more only if this phone couldn't open the row with the earlier ID.
  func uploadID(of content: Data, attempt: UInt8 = 0) -> UUID {
    let code = HMAC<SHA256>.authenticationCode(for: [attempt] + content, using: uploadIDValue)
    return UUID(bytes: Data(code.prefix(16)))
  }

  private func derived(_ info: String) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: secret, salt: logID.bytes, info: Data(info.utf8), outputByteCount: 32)
  }
}

/// Prints and mirrors as its type name only: what it holds must not reach a log or an error text.
protocol KeepsQuiet: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension KeepsQuiet {
  var description: String { "\(Self.self)" }
  var debugDescription: String { description }
  var customMirror: Mirror { Mirror(self, children: []) }
}

extension UUID {
  var bytes: Data { withUnsafeBytes(of: uuid) { Data($0) } }

  /// - Parameter bytes: Exactly 16.
  init(bytes: Data) {
    precondition(bytes.count == 16)
    var id = UUID().uuid
    withUnsafeMutableBytes(of: &id) { $0.copyBytes(from: bytes) }
    self.init(uuid: id)
  }
}
