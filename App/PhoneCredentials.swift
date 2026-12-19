import Foundation
import Security

enum PhoneCredentials {
  static let deviceService = "com.kivarsha.changelog.device"
  static let authService = "supabase.gotrue.swift"

  private static func privateGroup() throws -> String {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "ChangelogKeychainGroup") as? String,
      !group.isEmpty
    else { throw AccountRequestError.unavailable }
    return group
  }

  static func erase() throws {
    // Only device revocation may remove a widget credential. An unconfigured build
    // must not erase the retry state for a still-registered key.
    guard try WidgetCredentials.read() == nil else { throw AccountRequestError.unavailable }
    for query in try queries() {
      let status = SecItemDelete(query)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw AccountRequestError.unavailable
      }
    }
  }

  static func verifyAbsent() throws {
    // SDK currentSession also returns nil for undecodable or inaccessible Keychain items.
    // Check OSStatus directly, including sessions belonging to a previous project configuration.
    for query in try queries() {
      guard SecItemCopyMatching(query, nil) == errSecItemNotFound else {
        throw AccountRequestError.unavailable
      }
    }
  }

  private static func queries() throws -> [CFDictionary] {
    let group = try privateGroup()
    return [
      (authService, group), (deviceService, group),
      (WidgetCredentials.service, WidgetCredentials.group),
    ].map { service, accessGroup in
      [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrAccessGroup as String: accessGroup,
      ] as CFDictionary
    }
  }
}
