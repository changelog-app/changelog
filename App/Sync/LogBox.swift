import CryptoKit
import Foundation

/// What leaves the phone of a shared log (ADR 0028, "Box"): only the log's key opens it, and only
/// as what it was sealed for.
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
  private static let lengthBytes = 4
  /// Version, nonce and tag.
  private static let overhead = 1 + 12 + 16

  /// Lines as they go into an upload, verbatim.
  static func content(of lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }

  static func size(for length: Int, as purpose: Purpose) throws(Failure) -> Int {
    guard let size = purpose.sizes.first(where: { length <= $0 - lengthBytes }) else {
      throw .tooLong
    }
    return size
  }

  static func seal(_ content: Data, as purpose: Purpose, with key: LogKey) throws -> Data {
    let size = try size(for: content.count, as: purpose)
    var padded = withUnsafeBytes(of: UInt32(content.count).bigEndian) { Data($0) }
    padded.append(content)
    padded.append(Data(count: size - padded.count))
    let sealed = try AES.GCM.seal(
      padded, using: value(for: purpose, of: key), authenticating: bound(purpose, to: key.logID))
    guard let combined = sealed.combined else { throw Failure.damaged }
    return [version] + combined
  }

  static func open(_ box: Data, as purpose: Purpose, with key: LogKey) throws(Failure) -> Data {
    guard let first = box.first else { throw .damaged }
    guard first == version else { throw .unknownVersion }
    guard purpose.sizes.contains(box.count - overhead),
      let sealed = try? AES.GCM.SealedBox(combined: box.dropFirst()),
      let padded = try? AES.GCM.open(
        sealed, using: value(for: purpose, of: key), authenticating: bound(purpose, to: key.logID))
    else { throw .damaged }
    let length = padded.prefix(lengthBytes).reduce(0) { $0 << 8 | Int($1) }
    let rest = padded.dropFirst(lengthBytes)
    guard length <= rest.count, rest.dropFirst(length).allSatisfy({ $0 == 0 }) else {
      throw .damaged
    }
    return Data(rest.prefix(length))
  }

  private static func value(for purpose: Purpose, of key: LogKey) -> SymmetricKey {
    if case .widget = purpose { return key.widgetValue }
    return key.logValue
  }

  private static func bound(_ purpose: Purpose, to logID: UUID) -> Data {
    Data("changelog".utf8) + [version, purpose.number] + logID.bytes + purpose.context.bytes
  }
}
