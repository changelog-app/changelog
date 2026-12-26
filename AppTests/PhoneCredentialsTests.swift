import Foundation
import Security
import Testing

struct PhoneCredentialsTests {
  private struct Item: Hashable {
    let group: String
    let service: String

    init(group: String, service: String) {
      self.group = group
      self.service = service
    }

    init?(_ query: CFDictionary) {
      let attributes = query as NSDictionary
      guard let group = attributes[kSecAttrAccessGroup] as? String,
        let service = attributes[kSecAttrService] as? String,
        attributes[kSecClass] as? String == kSecClassGenericPassword as String
      else { return nil }
      self.init(group: group, service: service)
    }
  }

  @Test func eraseRemovesAllCredentialClassesAndVerifiesAbsence() throws {
    let group = "test-private"
    let widget = Item(group: WidgetCredentials.group, service: WidgetCredentials.service)
    var items: Set<Item> = [
      .init(group: group, service: PhoneCredentials.authService),
      .init(group: group, service: PhoneCredentials.deviceService),
      widget,
    ]
    func copy(_ query: CFDictionary) -> OSStatus {
      guard let entry = Item(query) else { return errSecParam }
      return items.contains(entry) ? errSecSuccess : errSecItemNotFound
    }
    func delete(_ query: CFDictionary) -> OSStatus {
      guard let entry = Item(query) else { return errSecParam }
      return items.remove(entry) != nil ? errSecSuccess : errSecItemNotFound
    }
    #expect(throws: AccountRequestError.self) {
      try PhoneCredentials.erase(group: group) { query in
        Item(query) == widget ? errSecInteractionNotAllowed : delete(query)
      }
    }
    #expect(items == [widget])
    #expect(throws: AccountRequestError.self) {
      try PhoneCredentials.verifyAbsent(group: group, copy: copy)
    }
    try PhoneCredentials.erase(group: group, delete: delete)
    try PhoneCredentials.verifyAbsent(group: group, copy: copy)
    #expect(items.isEmpty)
  }
}
