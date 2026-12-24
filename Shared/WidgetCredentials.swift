import Core
import CryptoKit
import Darwin
import Foundation
import Security

enum WidgetCredentials {
  static var eraseFlag: URL? { CareWidgetFile.container?.appending(path: "PhoneErase") }

  static var eraseBlocked: Bool {
    guard let eraseFlag else { return false }
    return (try? LocalErase.isAbsent(eraseFlag)) != true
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
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data else {
      throw CocoaError(.fileReadNoPermission)
    }
    let access = try JSONDecoder().decode(Access.self, from: bytes)
    guard access.key.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
    return access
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
    guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
      throw CocoaError(.fileWriteNoPermission)
    }
    return access
  }

  static func clear(device: UUID) throws {
    guard let current = try read(), current.device == device else { return }
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw CocoaError(.fileWriteNoPermission)
    }
  }

  struct StagedToken: Codable, Equatable {
    let revision: UUID
    let token: Data?
  }

  static var registrationURL: URL? {
    CareWidgetFile.container?.appending(path: "Library/Application Support/WidgetRegistration")
  }

  // WidgetKit stages tokens in a separate process. Lock a stable directory, not the
  // token file that atomic writes replace. A suspended writer must not hang erase.
  private static func withRegistrationLock(_ perform: (URL) throws -> Void) throws {
    guard let container = CareWidgetFile.container, let directory = registrationURL else {
      throw CocoaError(.fileNoSuchFile)
    }
    let descriptor = open(container.path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      throw CocoaError(.fileWriteUnknown)
    }
    try perform(directory)
  }

  static func stage(token: Data?) throws {
    try withRegistrationLock { directory in
      guard try read() != nil else { return }
      try stage(token: token, in: directory)
    }
  }

  private static func stage(token: Data?, in directory: URL) throws {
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
    guard !eraseBlocked, let directory = registrationURL else { return nil }
    do {
      return try JSONDecoder().decode(
        StagedToken.self, from: Data(contentsOf: directory.appending(path: "token.json")))
    } catch CocoaError.fileReadNoSuchFile { return nil }
  }

  static func eraseStaged() throws {
    try withRegistrationLock { try LocalErase.remove($0) }
  }
}
