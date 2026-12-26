import Core
import CryptoKit
import Foundation
import Supabase

@MainActor
enum AccountServices {
  static func make(
    storeURLs: [URL], stopSync: @escaping @MainActor () async -> Void,
    drainWrites: @escaping @MainActor () async -> Void,
    devices: PushDevices, cleanup: @escaping AccountCleanup
  ) -> any AccountService {
    #if DEBUG
      let localOnly = UnconfiguredAccountService(
        storeURLs: storeURLs, stopSync: stopSync, drainWrites: drainWrites, cleanup: cleanup,
        checkRecovery: {}, verifyCredentials: {})
      #if targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        if QAHooks.enabled {
          return fake(
            cleanup: cleanup, storeURLs: storeURLs, stopSync: stopSync, drainWrites: drainWrites,
            fallback: localOnly)
        }
        let fakeRequested = arguments.contains { $0.hasPrefix("--fake-account-") }
        if SyntheticSaveScenario.current != nil || fakeRequested { return localOnly }
      #endif
      if PracticeLaunch.requested { return localOnly }
    #endif
    let phone = PhoneErase(
      devices: devices, fenceSession: { SyncClient.current.fence() },
      logout: {
        if let client = SyncClient.shared { try await logout(client) }
      }, clear: PhoneCredentials.erase)
    guard let client = SyncClient.shared,
      case .configured(let url, let key) = SyncConfig.current
    else {
      return UnconfiguredAccountService(
        storeURLs: storeURLs, stopSync: stopSync, drainWrites: drainWrites, cleanup: cleanup,
        checkRecovery: checkRecovery, verifyCredentials: PhoneCredentials.verifyAbsent, phone: phone
      )
    }
    let service = SessionAccountService(
      deletion: deletion(url: url, key: key),
      authenticate: {
        let credential = try await AppleAccountAuthorization.signInCredential()
        try Task.checkCancellation()
        SyncClient.current.prepareSignIn()
        guard let client = SyncClient.shared else { throw AccountRequestError.unavailable }
        _ = try await client.auth.signInWithIdToken(
          credentials: .init(
            provider: .apple, idToken: credential.token, nonce: credential.rawNonce))
      },
      logout: {
        guard let client = SyncClient.shared else { throw AccountRequestError.unavailable }
        try await logout(client)
      }, cleanup: cleanup, storeURLs: storeURLs, stopSync: stopSync, drainWrites: drainWrites,
      phone: phone,
      verifyCredentials: PhoneCredentials.verifyAbsent)
    SyncClient.current.account = service
    if !PhoneErase.blocked { service.observeSession(changes: client.auth.authStateChanges) }
    return service
  }

  private static func checkRecovery() throws {
    let intent = URL.applicationSupportDirectory.appending(path: "AccountRecovery/deletion.json")
    guard (try? LocalErase.isAbsent(intent)) == true else {
      throw AccountRequestError.finishAccountRecovery
    }
  }

  private static func logout(_ client: SupabaseClient) async throws {
    do {
      try await client.auth.signOut(scope: .local)
    } catch {
      // The SDK removes the Keychain session before contacting the logout endpoint.
      guard client.auth.currentSession == nil else { throw error }
    }
    guard client.auth.currentSession == nil else { throw AccountRequestError.unavailable }
  }

  private static func deletion(url: URL, key: String) -> AccountDeletion {
    let store = AccountDeletionStore(
      url: URL.applicationSupportDirectory.appending(path: "AccountRecovery/deletion.json"))
    // SupabaseClient.functions replaces authorization with the latest session at send time.
    // Pin each request to the original account, even if SDK auth changes mid-request.
    let functions = FunctionsClient(
      url: url.appending(path: "functions/v1"), headers: ["apikey": key])
    return AccountDeletion(
      project: digest(url.absoluteString), store: store,
      session: {
        guard let session = SyncClient.shared?.auth.currentSession else { return nil }
        return DeletionSession(
          id: session.user.id, appleSubjects: subjects(of: session.user),
          canInvoke: session.expiresAt > Date.now.timeIntervalSince1970
            || !session.refreshToken.isEmpty)
      },
      authorize: {
        let apple = try await AppleAccountAuthorization.deletionCredential()
        return (digest(apple.subject), apple.code)
      },
      verifyLink: { id, subject in
        guard let client = SyncClient.shared else { throw AccountRequestError.unavailable }
        let jwt = try await token(client: client, id: id)
        let user = try await client.auth.user(jwt: jwt)
        guard user.id == id, subjects(of: user).contains(subject) else {
          throw AccountRequestError.incompleteAuthorization
        }
      },
      submit: { id, code in
        guard let client = SyncClient.shared else { throw AccountRequestError.unavailable }
        let jwt = try await token(client: client, id: id)
        do {
          try await functions.invoke(
            "delete-account",
            options: .init(
              headers: ["Authorization": ["Bearer", jwt].joined(separator: " ")],
              body: ["authorizationCode": code]))
        } catch FunctionsError.httpError(let status, _) {
          throw AccountRequestError.deletionStatus(status)
        }
      })
  }

  private static func subjects(of user: User) -> Set<String> {
    Set(
      (user.identities ?? []).compactMap { identity in
        guard identity.provider == "apple", identity.userId == user.id, !identity.id.isEmpty else {
          return nil
        }
        return digest(identity.id)
      })
  }

  private static func token(client: SupabaseClient, id: UUID) async throws -> String {
    guard let stored = client.auth.currentSession, stored.user.id == id else {
      throw AccountRequestError.unavailable
    }
    let session =
      stored.expiresAt > Date.now.timeIntervalSince1970 ? stored : try await client.auth.session
    guard session.user.id == id, client.auth.currentUser?.id == id else {
      throw AccountRequestError.unavailable
    }
    return session.accessToken
  }

  private static func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  #if DEBUG && targetEnvironment(simulator)
    private static func fake(
      cleanup: @escaping AccountCleanup, storeURLs: [URL],
      stopSync: @escaping @MainActor () async -> Void,
      drainWrites: @escaping @MainActor () async -> Void, fallback: any AccountService
    ) -> any AccountService {
      let arguments = ProcessInfo.processInfo.arguments
      guard let name = UserDefaults.standard.string(forKey: "qaJournal"),
        UUID(uuidString: name) != nil
      else { return fallback }
      let store = AccountDeletionStore(
        url: FileManager.default.temporaryDirectory.appending(
          path: "QATour/\(name)/AccountRecovery/deletion.json"))
      let signedOut = arguments.contains("--fake-account-signed-out")
      let fails = arguments.contains("--fake-account-delete-failure")
      let failsSignIn = arguments.contains("--fake-account-sign-in-failure")
      let failsLogout = arguments.contains("--fake-account-logout-failure")
      let slowDelete = arguments.contains("--fake-account-slow-delete")
      if arguments.contains("--fake-account-recovery-unavailable") {
        return unavailableRecovery(store: store, cleanup: cleanup)
      }
      let cancels = arguments.contains("--fake-account-delete-cancel")
      var failCleanup = arguments.contains("--fake-account-cleanup-failure")
      guard
        signedOut || fails || cancels || failCleanup
          || failsLogout || arguments.contains("--fake-account-signed-in")
      else {
        return fallback
      }
      return SessionAccountService(
        state: signedOut ? .signedOut : .signedIn,
        authenticate: {
          if failsSignIn {
            try await Task.sleep(for: .seconds(4))
            throw AccountRequestError.unavailable
          }
        },
        logout: {
          if failsLogout { throw AccountRequestError.unavailable }
        },
        deleteRemote: {
          if slowDelete { try await Task.sleep(for: .seconds(4)) }
          if fails { throw URLError(.timedOut) }
        },
        cleanup: { erase in
          if failCleanup {
            failCleanup = false
            throw AccountRequestError.unavailable
          }
          try await cleanup(erase)
        }, store: store, cancelAuthorization: cancels, storeURLs: storeURLs, stopSync: stopSync,
        drainWrites: drainWrites, phone: interruptedEraseFixture(),
        simulatedRemoval: arguments.contains("--fake-account-erase-unconfirmed")
          ? .unconfirmed : .notRegistered)
    }

    private static func interruptedEraseFixture() -> PhoneErase? {
      guard let directory = PhoneErase.fixtureDirectory else { return nil }
      return PhoneErase(
        flag: directory.appending(path: "erase-flag"),
        devices: PushDevices(
          load: { nil }, save: { _ in },
          connect: { _ in throw AccountRequestError.unavailable }
        ),
        fenceSession: {}, logout: {}, clear: {})
    }

    private static func unavailableRecovery(
      store: AccountDeletionStore, cleanup: @escaping AccountCleanup
    ) -> any AccountService {
      let deletion = AccountDeletion(
        project: "other-synthetic-build", store: store, session: { nil },
        authorize: { throw AccountRequestError.unavailable },
        submit: { _, _ in throw AccountRequestError.unavailable })
      return SessionAccountService(
        deletion: deletion, authenticate: { throw AccountRequestError.unavailable },
        logout: {}, cleanup: cleanup)
    }
  #endif
}
