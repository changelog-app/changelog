import Foundation

/// The text of a shared log's QR code (ADR 0028): log ID, key and, to join, a one-time invite.
struct LogKeyCode: Equatable, Sendable, KeepsQuiet {
  /// The only part the server ever gets.
  struct Invite: Equatable, Sendable, KeepsQuiet {
    fileprivate let bytes: Data

    /// - Parameter serverCode: 32 lowercase hex characters, as the server makes them.
    init?(serverCode: String) {
      let digits = serverCode.utf8.compactMap { digit -> UInt8? in
        switch digit {
        case 0x30...0x39: digit - 0x30
        case 0x61...0x66: digit - 0x61 + 10
        default: nil
        }
      }
      guard digits.count == 32, serverCode.utf8.count == 32 else { return nil }
      bytes = Data(stride(from: 0, to: 32, by: 2).map { digits[$0] << 4 | digits[$0 + 1] })
    }

    fileprivate init(bytes: Data) { self.bytes = bytes }

    var serverCode: String {
      let digits = Array("0123456789abcdef")
      return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }
  }

  enum Failure: Error, Equatable {
    /// An invite from before logs had keys.
    case old
    case newerVersion
    case wrongLength
    case damaged
  }

  private static let family = "CL"
  private static let prefix = "CL1."
  private static let version: UInt8 = 1

  let key: LogKey
  let invite: Invite?

  init(key: LogKey, invite: Invite? = nil) {
    self.key = key
    self.invite = invite
  }

  /// The format has no checksum. A changed character can still read fine: then the key doesn't fit
  /// its log.
  init(text: String) throws(Failure) {
    guard text.hasPrefix(Self.prefix) else { throw Self.failure(of: text) }
    let encoded = String(text.dropFirst(Self.prefix.count))
    guard encoded.utf8.allSatisfy(Data.isBase64URL) else { throw .damaged }
    // Two characters hold the version byte.
    guard encoded.count >= 2, let version = Data(base64URL: encoded.prefix(2) + "AA")?.first
    else { throw .wrongLength }
    guard version >= Self.version else { throw .damaged }
    guard version == Self.version else { throw .newerVersion }
    guard encoded.count == 66 || encoded.count == 87 else { throw .wrongLength }
    // One code has one spelling: no stray bits at the end.
    guard let bytes = Data(base64URL: encoded), bytes.base64URL == encoded,
      let key = LogKey(logID: UUID(bytes: bytes[1..<17]), bytes: bytes[17..<49])
    else { throw .damaged }
    self.init(key: key, invite: bytes.count == 65 ? Invite(bytes: Data(bytes[49...])) : nil)
  }

  var text: String {
    let bytes =
      [Self.version] + key.logID.bytes + key.bytes + (invite?.bytes ?? Data())
    return Self.prefix + Data(bytes).base64URL
  }

  private static func failure(of text: String) -> Failure {
    let start = text.prefix { $0 != "." }
    if start.count < text.count, start.hasPrefix(family) {
      let number = start.dropFirst(family.count)
      if number.allSatisfy({ ("0"..."9").contains($0) }), let number = Int(number), number > 1 {
        return .newerVersion
      }
    }
    return MembershipInvite.validCode(text) ? .old : .damaged
  }
}

extension Data {
  fileprivate var base64URL: String {
    base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing(
      "=", with: "")
  }

  fileprivate static func isBase64URL(_ character: UInt8) -> Bool {
    switch character {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x5F: true
    default: false
    }
  }

  fileprivate init?(base64URL text: String) {
    let standard = text.replacing("-", with: "+").replacing("_", with: "/")
    self.init(base64Encoded: standard + String(repeating: "=", count: (4 - text.count % 4) % 4))
  }
}
