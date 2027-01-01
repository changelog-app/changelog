import Foundation
import Security

enum PhoneCredentials {
  static let deviceService = "com.kivarsha.changelog.device"
  static let authService = "supabase.gotrue.swift"

  /// Empty in a build without one: then nothing is found and nothing can be saved.
  static var keychainGroup: String { (try? privateGroup()) ?? "" }

  private static func privateGroup() throws -> String {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "ChangelogKeychainGroup") as? String,
      !group.isEmpty
    else { throw AccountRequestError.unavailable }
    return group
  }

  static func erase() throws {
    try erase(group: privateGroup(), delete: SecItemDelete)
  }

  static func erase(group: String, delete: (CFDictionary) -> OSStatus) throws {
    for query in queries(group: group) {
      let status = delete(query)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw AccountRequestError.unavailable
      }
    }
  }

  static func verifyAbsent() throws {
    try verifyAbsent(group: privateGroup()) { SecItemCopyMatching($0, nil) }
  }

  static func verifyAbsent(group: String, copy: (CFDictionary) -> OSStatus) throws {
    // SDK currentSession also returns nil for undecodable or inaccessible Keychain items.
    // Check OSStatus directly, including sessions belonging to a previous project configuration.
    for query in queries(group: group) {
      guard copy(query) == errSecItemNotFound else {
        throw AccountRequestError.unavailable
      }
    }
  }

  private static func queries(group: String) -> [CFDictionary] {
    let credentials = [
      (authService, group), (deviceService, group),
      (WidgetCredentials.service, WidgetCredentials.group),
    ].map { service, accessGroup in
      [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrAccessGroup as String: accessGroup,
      ] as CFDictionary
    }
    // The keys in iCloud Keychain stay: deleting one there deletes it on every device (ADR 0028).
    return [LogKeychain.Place.phone.query(group: group) as CFDictionary] + credentials
  }
}
