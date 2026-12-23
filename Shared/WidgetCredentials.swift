import CryptoKit
import Foundation
import Security

enum WidgetCredentials {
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

  private static func stagingFile() throws -> URL {
    guard
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { throw CocoaError(.fileNoSuchFile) }
    return container.appending(path: "Library/Application Support/WidgetRegistration/token.json")
  }

  static func stage(token: Data?) throws {
    let file = try stagingFile()
    var directory = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    try JSONEncoder().encode(StagedToken(revision: UUID(), token: token)).write(
      to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  static func staged() throws -> StagedToken? {
    do {
      return try JSONDecoder().decode(StagedToken.self, from: Data(contentsOf: stagingFile()))
    } catch CocoaError.fileReadNoSuchFile { return nil }
  }

  static func eraseStaged() throws {
    do { try FileManager.default.removeItem(at: stagingFile()) } catch CocoaError.fileNoSuchFile {}
  }
}
