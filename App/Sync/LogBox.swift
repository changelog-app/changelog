import CryptoKit
import Foundation

/// Sealing, and opening with the log's key. The app only.
extension LogBox {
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
    try open(box, as: purpose, in: key.logID, using: value(for: purpose, of: key))
  }

  private static func value(for purpose: Purpose, of key: LogKey) -> SymmetricKey {
    if case .widget = purpose { return key.widgetValue }
    return key.logValue
  }
}
