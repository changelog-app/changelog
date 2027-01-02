import Core
import Foundation
import Security

/// Keeps a shared log's key on this iPhone and in iCloud Keychain (ADR 0028). Nothing here deletes:
/// `PhoneCredentials` removes the copy on this iPhone, and the one in iCloud stays.
struct LogKeychain {
  enum Place {
    case phone, iCloud

    private var service: String {
      switch self {
      case .phone: "com.kivarsha.changelog.logkey"
      case .iCloud: "com.kivarsha.changelog.logkey.icloud"
      }
    }

    fileprivate var accessible: CFString {
      switch self {
      case .phone: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      case .iCloud: kSecAttrAccessibleAfterFirstUnlock
      }
    }

    fileprivate var saving: ReportProblem { self == .phone ? .saveKey : .copyKeyToICloud }

    /// Names no access group: the default is the app's own, out of the widget's reach. Without the
    /// last attribute the system leaves synced items out.
    var query: [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrSynchronizable as String: self == .iCloud,
      ]
    }
  }

  struct Calls {
    var copy: (CFDictionary) -> (OSStatus, Data?)
    var add: (CFDictionary) -> OSStatus
    var update: (CFDictionary, CFDictionary) -> OSStatus

    static var system: Calls {
      Calls(
        copy: { query in
          var result: CFTypeRef?
          let status = SecItemCopyMatching(query, &result)
          return (status, result as? Data)
        },
        add: { SecItemAdd($0, nil) }, update: SecItemUpdate)
    }
  }

  enum Failure: Error, Equatable {
    /// Not now, like before the first unlock. Says nothing about whether there is a key.
    case notReadable
    case missing
    /// There is a key, but not this log's.
    case wrong
    case notSaved
  }

  enum Copy: Equatable {
    case fits(LogKey)
    case other
    case missing
    case notReadable(OSStatus)
  }

  var calls = Calls.system
  /// A write during an unfinished erase could bring the key back.
  var eraseUnfinished: () -> Bool = { PhoneErase.blocked }

  /// - Parameter check: The log's `key_check`. Only a key with this value fits.
  func look(for logID: UUID, check: Data) -> (phone: Copy, iCloud: Copy) {
    (look(in: .phone, for: logID, check: check), look(in: .iCloud, for: logID, check: check))
  }

  func read(for logID: UUID, check: Data) throws(Failure) -> LogKey {
    switch look(for: logID, check: check) {
    case (.fits(let key), _): return key
    case (_, .fits(let key)):
      // If it can't be saved here, the next read tries again.
      try? save(key)
      return key
    case (.notReadable, _), (_, .notReadable(errSecInteractionNotAllowed)): throw .notReadable
    case (.other, _), (_, .other): throw .wrong
    case (.missing, .missing), (.missing, .notReadable): throw .missing
    }
  }

  /// Saves the key on this iPhone and reads it back.
  func save(_ key: LogKey) throws(Failure) {
    if add(key, to: .phone) == errSecDuplicateItem {
      switch look(in: .phone, for: key.logID, check: key.check) {
      case .fits, .notReadable: break
      case .missing: _ = add(key, to: .phone)
      case .other:
        if update(key, in: .phone) == errSecItemNotFound { _ = add(key, to: .phone) }
      }
    }
    guard look(in: .phone, for: key.logID, check: key.check) == .fits(key) else {
      Report.problem(.saveKey)
      throw .notSaved
    }
    Report.note(.sharing, [.sharing: .key, .result: .done])
  }

  /// Puts this iPhone's key into iCloud Keychain if the one there is missing or doesn't fit. Changes
  /// it on every device, so only a key that fits the log goes there. A failure is no error: the
  /// next launch tries again.
  func repairICloud(for logID: UUID, check: Data) {
    guard case (.fits(let key), let copy) = look(for: logID, check: check) else { return }
    switch copy {
    case .fits, .notReadable: return
    case .other: _ = update(key, in: .iCloud)
    case .missing:
      guard add(key, to: .iCloud) == errSecDuplicateItem else { return }
      let arrived = look(in: .iCloud, for: logID, check: check)
      if arrived == .other { _ = update(key, in: .iCloud) }
    }
  }

  private func look(in place: Place, for logID: UUID, check: Data) -> Copy {
    var query = item(for: logID, in: place)
    query[kSecReturnData as String] = true
    let (status, bytes) = Report.timed(.readKey) { calls.copy(query as CFDictionary) }
    Report.keychain(.readKey, status, fine: errSecItemNotFound)
    if status == errSecItemNotFound { return .missing }
    guard status == errSecSuccess, let bytes else { return .notReadable(status) }
    guard let key = LogKey(logID: logID, bytes: bytes), key.check == check else { return .other }
    return .fits(key)
  }

  private func add(_ key: LogKey, to place: Place) -> OSStatus {
    guard !eraseUnfinished() else { return errSecNotAvailable }
    var item = item(for: key.logID, in: place)
    item[kSecValueData as String] = key.bytes
    item[kSecAttrAccessible as String] = place.accessible
    let status = calls.add(item as CFDictionary)
    Report.keychain(place.saving, status, fine: errSecDuplicateItem)
    return status
  }

  private func update(_ key: LogKey, in place: Place) -> OSStatus {
    guard !eraseUnfinished() else { return errSecNotAvailable }
    let change = [kSecValueData as String: key.bytes]
    let status = calls.update(
      item(for: key.logID, in: place) as CFDictionary, change as CFDictionary)
    Report.keychain(place.saving, status, fine: errSecItemNotFound)
    return status
  }

  private func item(for logID: UUID, in place: Place) -> [String: Any] {
    var query = place.query
    query[kSecAttrAccount as String] = logID.uuidString.lowercased()
    return query
  }
}
