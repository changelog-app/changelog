import Core
import Foundation
import Supabase

extension MembershipClient {
  static var live: Self {
    let group = PhoneCredentials.keychainGroup
    @Sendable func requests(_ client: SupabaseClient, _ user: UUID) -> EncryptedLogRequests {
      EncryptedLogRequests(client: client, accountID: user) {
        PushDevices.registeredDevice(account: user)
      }
    }
    return Self(
      currentUser: {
        guard !PhoneErase.blocked, let user = SyncClient.shared?.auth.currentUser,
          user.identities?.contains(where: { $0.userId == user.id && $0.provider == "apple" })
            == true
        else { return nil }
        return user.id
      },
      requests: { user in
        guard let client = SyncClient.shared else { throw MembershipError.unavailable }
        return requests(client, user)
      }, keychain: LogKeychain(group: group),
      transport: { scope, record, nonce in
        guard let client = SyncClient.shared else { return nil }
        let check = record.keyCheck
        return EncryptedLogTransport(
          requests: requests(client, scope.accountID), scope: scope, caregiverID: record.joinID,
          readNonce: nonce,
          readKey: { try LogKeychain(group: group).read(for: scope.logID, check: check) },
          check: check, ear: EncryptedLogTransport.ear(client: client, scope: scope))
      })
  }
}
