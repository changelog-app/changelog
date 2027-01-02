import Foundation
import Security
import Testing

struct PhoneCredentialsTests {
  private struct Item: Hashable {
    /// What the signature of a TestFlight build allows. iOS takes the first for a query that names
    /// none, and refuses any other name.
    static let groups = ["ABCDEFGHIJ.com.kivarsha.changelog", WidgetCredentials.group]
    static let session = Item(service: PhoneCredentials.authService)

    let group: String
    let service: String
    let synced: Bool

    init(group: String = groups[0], service: String, synced: Bool = false) {
      self.group = group
      self.service = service
      self.synced = synced
    }

    init?(_ query: CFDictionary) {
      let attributes = query as NSDictionary
      let group = attributes[kSecAttrAccessGroup] as? String ?? Self.groups[0]
      guard Self.groups.contains(group), let service = attributes[kSecAttrService] as? String,
        attributes[kSecClass] as? String == kSecClassGenericPassword as String
      else { return nil }
      self.init(
        group: group, service: service,
        synced: attributes[kSecAttrSynchronizable] as? Bool ?? false)
    }
  }

  private final class SignedKeychain {
    var items: Set<Item>

    init(_ items: Set<Item>) { self.items = items }

    func copy(_ query: CFDictionary) -> OSStatus {
      guard let entry = Item(query) else { return errSecMissingEntitlement }
      return items.contains(entry) ? errSecSuccess : errSecItemNotFound
    }

    func delete(_ query: CFDictionary) -> OSStatus {
      guard let entry = Item(query) else { return errSecMissingEntitlement }
      return items.remove(entry) != nil ? errSecSuccess : errSecItemNotFound
    }
  }

  @Test func eraseRemovesAllCredentialClassesAndVerifiesAbsence() throws {
    let widget = Item(group: WidgetCredentials.group, service: WidgetCredentials.service)
    // Deleting this one would delete it on every device.
    let iCloudKey = Item(service: "com.kivarsha.changelog.logkey.icloud", synced: true)
    let keychain = SignedKeychain([
      .session, .init(service: PhoneCredentials.deviceService),
      .init(service: "com.kivarsha.changelog.logkey"), iCloudKey, widget,
    ])
    #expect(throws: AccountRequestError.self) {
      try PhoneCredentials.erase { query in
        Item(query) == widget ? errSecInteractionNotAllowed : keychain.delete(query)
      }
    }
    #expect(keychain.items == [iCloudKey, widget])
    #expect(throws: AccountRequestError.self) {
      try PhoneCredentials.verifyAbsent(copy: keychain.copy)
    }
    try PhoneCredentials.erase(delete: keychain.delete)
    try PhoneCredentials.verifyAbsent(copy: keychain.copy)
    #expect(keychain.items == [iCloudKey])
  }

  /// TestFlight builds up to 3634 left starts behind that wait for the Keychain, with Today open.
  @MainActor
  @Test(arguments: [FirstRunGate.Log.absent, .empty, .entries], [false, true])
  func aStartThatWaitedGoesOn(_ log: FirstRunGate.Log, signedInSince: Bool) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FirstRunFile(directory: directory)
    try file.write(FirstRunState(signsOut: true))
    let keychain = SignedKeychain(signedInSince ? [.session] : [])
    let progress = FirstRunProgress(
      phone: .init(
        file: file, blocked: { false }, log: { log }, usUnits: { false }, defaults: defaults,
        forgetSession: { try PhoneCredentials.erase(delete: keychain.delete) }))
    progress.decide()
    #expect(progress.screen == (log == .entries ? .today : .page(.welcome)))
    #expect(keychain.items.isEmpty)
  }
}
