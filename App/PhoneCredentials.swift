import Foundation
import Security
import Supabase

enum PhoneCredentials {
  // Push registration can provision these later. Never synthesize an ID during erase.
  static let deviceService = "com.kivarsha.changelog.device"
  static let widgetService = "com.kivarsha.changelog.widget"
  static let authService = "supabase.gotrue.swift"

  private static func privateGroup() throws -> String {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "ChangelogKeychainGroup") as? String,
      !group.isEmpty
    else { throw AccountRequestError.unavailable }
    return group
  }

  static func registeredDevice() throws -> UUID? {
    let device = try KeychainLocalStorage(service: deviceService, accessGroup: privateGroup())
    guard let bytes = try device.retrieve(key: "deviceID"),
      let text = String(data: bytes, encoding: .utf8)
    else { return nil }
    return UUID(uuidString: text)
  }

  static func erase() throws {
    // SDK currentSession also returns nil for undecodable or inaccessible Keychain items.
    // Check OSStatus directly, including sessions belonging to a previous project configuration.
    let group = try privateGroup()
    for (service, accessGroup) in [
      (authService, group), (deviceService, group), (widgetService, "group.com.kivarsha.changelog"),
    ] {
      let query =
        [
          kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
          kSecAttrAccessGroup as String: accessGroup,
        ] as CFDictionary
      let status = SecItemDelete(query)
      guard status == errSecSuccess || status == errSecItemNotFound,
        SecItemCopyMatching(query, nil) == errSecItemNotFound
      else { throw AccountRequestError.unavailable }
    }
  }
}
