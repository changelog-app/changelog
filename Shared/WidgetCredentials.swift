import Core
import CryptoKit
import Darwin
import Foundation
import Security

enum WidgetCredentials {
  static var eraseFlag: URL? { CareWidgetFile.container.map(eraseFlag(in:)) }

  static func eraseFlag(in container: URL) -> URL { container.appending(path: "PhoneErase") }

  static var eraseBlocked: Bool {
    CareWidgetFile.container.map(eraseBlocked(in:)) ?? false
  }

  private static func eraseBlocked(in container: URL) -> Bool {
    (try? LocalErase.isAbsent(eraseFlag(in: container))) != true
  }

  static let group = "group.com.kivarsha.changelog"
  static let service = "com.kivarsha.changelog.widget"

  struct Access: Codable, Equatable {
    let device: UUID
    let user: UUID
    let log: UUID
    let join: UUID
    let endpoint: URL
    let key: Data
    var real: Bool?
    /// Opens an encrypted log's widget box and nothing else (ADR 0028). Nil before the switch.
    var widgetValue: Data?
  }

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccessGroup as String: group,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "practice-summary",
    ]
  }

  static func read() throws -> Access? {
    guard !eraseBlocked else { throw CocoaError(.fileReadNoPermission) }
    return try readForErase()
  }

  static func readForErase() throws -> Access? {
    var match = query
    match[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(match as CFDictionary, &result)
    Report.keychain(.readWidgetKey, status, fine: errSecItemNotFound)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data else {
      throw CocoaError(.fileReadNoPermission)
    }
    return try access(from: bytes)
  }

  static func provision(
    device: UUID, user: UUID, log: UUID, join: UUID, endpoint: URL, practice: Bool = true
  ) throws -> Access {
    if let current = try read() {
      guard current.device == device, current.user == user, current.log == log,
        current.join == join, current.endpoint == endpoint, (current.real != true) == practice
      else { throw CocoaError(.fileWriteNoPermission) }
      return current
    }
    let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let access = Access(
      device: device, user: user, log: log, join: join, endpoint: endpoint, key: key,
      real: practice ? nil : true)
    var item = query
    item[kSecValueData as String] = try JSONEncoder().encode(access)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    Report.keychain(.saveWidgetKey, status)
    guard status == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
    return access
  }

  struct Calls {
    var copy: (CFDictionary) -> (OSStatus, Data?)
    var update: (CFDictionary, CFDictionary) -> OSStatus

    static var system: Calls {
      Calls(
        copy: { query in
          var result: CFTypeRef?
          let status = SecItemCopyMatching(query, &result)
          return (status, result as? Data)
        }, update: SecItemUpdate)
    }
  }

  /// Gives the item of this log its widget value, in place: the key the server knows stays.
  static func update(
    widgetValue: Data, log: UUID, calls: Calls = .system,
    eraseUnfinished: () -> Bool = { eraseBlocked }
  ) throws {
    guard widgetValue.count == 32 else { throw CocoaError(.coderInvalidValue) }
    guard !eraseUnfinished() else { throw CocoaError(.fileWriteNoPermission) }
    var match = query
    match[kSecReturnData as String] = true
    let (status, bytes) = calls.copy(match as CFDictionary)
    Report.keychain(.readWidgetKey, status)
    guard status == errSecSuccess, let bytes else { throw CocoaError(.fileReadNoPermission) }
    var access = try access(from: bytes)
    guard access.log == log else { throw CocoaError(.fileWriteNoPermission) }
    guard access.widgetValue != widgetValue else { return }
    access.widgetValue = widgetValue
    let change = [kSecValueData as String: try JSONEncoder().encode(access)]
    let saved = calls.update(query as CFDictionary, change as CFDictionary)
    Report.keychain(.saveWidgetKey, saved)
    guard saved == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
  }

  private static func access(from bytes: Data) throws -> Access {
    let access = try JSONDecoder().decode(Access.self, from: bytes)
    guard access.key.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
    return access
  }

  static func clear(device: UUID) throws {
    guard let current = try read(), current.device == device else { return }
    let status = SecItemDelete(query as CFDictionary)
    Report.keychain(.deleteKeys, status, fine: errSecItemNotFound)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw CocoaError(.fileWriteNoPermission)
    }
  }

  struct StagedToken: Codable, Equatable {
    let revision: UUID
    let token: Data?
  }

  static var registrationURL: URL? {
    CareWidgetFile.container.map(registrationURL(in:))
  }

  private static func registrationURL(in container: URL) -> URL {
    container.appending(path: "Library/Application Support/WidgetRegistration")
  }

  // WidgetKit stages tokens in a separate process. Lock a stable directory, not the
  // token file that atomic writes replace. A suspended writer must not hang erase.
  private static func withRegistrationLock(
    in container: URL, _ perform: (URL) throws -> Void
  ) throws {
    let descriptor = open(container.path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      throw CocoaError(.fileWriteUnknown)
    }
    try perform(registrationURL(in: container))
  }

  static func stage(token: Data?, in container: URL? = CareWidgetFile.container) throws {
    guard let container else { throw CocoaError(.fileNoSuchFile) }
    try withRegistrationLock(in: container) { directory in
      // WidgetKit can deliver the token before sharing provisions a key.
      guard !eraseBlocked(in: container) else { return }
      try write(token: token, in: directory)
    }
  }

  private static func write(token: Data?, in directory: URL) throws {
    var directory = directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    try JSONEncoder().encode(StagedToken(revision: UUID(), token: token)).write(
      to: directory.appending(path: "token.json"),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  static func staged() throws -> StagedToken? {
    guard let container = CareWidgetFile.container else { return nil }
    return try staged(in: container)
  }

  static func staged(in container: URL) throws -> StagedToken? {
    guard !eraseBlocked(in: container) else { return nil }
    let directory = registrationURL(in: container)
    do {
      return try JSONDecoder().decode(
        StagedToken.self, from: Data(contentsOf: directory.appending(path: "token.json")))
    } catch CocoaError.fileReadNoSuchFile { return nil }
  }

  static func eraseStaged() throws {
    guard let container = CareWidgetFile.container else { throw CocoaError(.fileNoSuchFile) }
    try withRegistrationLock(in: container) { try LocalErase.remove($0) }
  }
}
