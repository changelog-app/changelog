import CryptoKit
import Foundation

/// What leaves the phone of a shared log (ADR 0028, "Box"): only the log's key opens it, and only
/// as what it was sealed for.
///
/// The widget extension has this file, but none that knows the key.
enum LogBox {
  /// With what the box is bound to besides its log.
  enum Purpose: Equatable, Sendable {
    case upload(id: UUID)
    case name(account: UUID)
    case widget(through: UUID)

    /// Fixed content sizes, with the length in front.
    var sizes: [Int] {
      switch self {
      case .upload: [2, 8, 32, 128, 512].map { $0 * 1024 }
      case .name: [256]
      case .widget: [8 * 1024]
      }
    }

    fileprivate var number: UInt8 {
      switch self {
      case .upload: 1
      case .name: 2
      case .widget: 3
      }
    }

    fileprivate var context: UUID {
      switch self {
      case .upload(let id), .name(let id), .widget(let id): id
      }
    }
  }

  enum Failure: Error, Equatable {
    case tooLong
    /// Sealed by a newer app: an update can open it.
    case unknownVersion
    case damaged
  }

  static let version: UInt8 = 1
  static let lengthBytes = 4
  /// Version, nonce and tag.
  private static let overhead = 1 + 12 + 16

  /// - Parameter value: The one for this purpose: `LogKey.widgetValue` or `logValue`.
  static func open(
    _ box: Data, as purpose: Purpose, in logID: UUID, using value: SymmetricKey
  ) throws(Failure) -> Data {
    guard let first = box.first else { throw .damaged }
    guard first == version else { throw .unknownVersion }
    guard purpose.sizes.contains(box.count - overhead),
      let sealed = try? AES.GCM.SealedBox(combined: box.dropFirst()),
      let padded = try? AES.GCM.open(
        sealed, using: value, authenticating: bound(purpose, to: logID))
    else { throw .damaged }
    let length = padded.prefix(lengthBytes).reduce(0) { $0 << 8 | Int($1) }
    let rest = padded.dropFirst(lengthBytes)
    guard length <= rest.count, rest.dropFirst(length).allSatisfy({ $0 == 0 }) else {
      throw .damaged
    }
    return Data(rest.prefix(length))
  }

  static func bound(_ purpose: Purpose, to logID: UUID) -> Data {
    Data("changelog".utf8) + [version, purpose.number] + logID.bytes + purpose.context.bytes
  }
}

extension UUID {
  var bytes: Data { withUnsafeBytes(of: uuid) { Data($0) } }
}

/// Bytes as Postgres writes them in JSON: `\x` and hex.
struct LogBytes: Decodable, Equatable, Sendable {
  let data: Data

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let data = Self.read(text) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid bytes")
    }
    self.data = data
  }

  static func read(_ text: String) -> Data? {
    guard text.hasPrefix("\\x"), text.utf8.count.isMultiple(of: 2) else { return nil }
    var data = Data(capacity: text.utf8.count / 2)
    var high: UInt8?
    for digit in text.utf8.dropFirst(2) {
      let value: UInt8
      switch digit {
      case 0x30...0x39: value = digit - 0x30
      case 0x41...0x46: value = digit - 0x41 + 10
      case 0x61...0x66: value = digit - 0x61 + 10
      default: return nil
      }
      if let first = high {
        data.append(first << 4 | value)
        high = nil
      } else {
        high = value
      }
    }
    return data
  }

  static func text(_ data: Data) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var text = Array("\\x".utf8)
    text.reserveCapacity(2 + data.count * 2)
    for byte in data { text += [digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]] }
    return String(bytes: text, encoding: .utf8) ?? ""
  }
}
