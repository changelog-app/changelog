import Foundation
import Supabase

@MainActor
enum AccountServices {
  static func make(cleanup: @escaping AccountCleanup) -> any AccountService {
    #if DEBUG && targetEnvironment(simulator)
      let arguments = ProcessInfo.processInfo.arguments
      if QAHooks.enabled {
        return fake(arguments: arguments, cleanup: cleanup)
      }
      if SyntheticSaveScenario.current != nil
        || arguments.contains(where: {
          $0.hasPrefix("--fake-account-")
        })
      {
        return disabled()
      }
    #endif
    #if DEBUG
      if PracticeLaunch.requested { return disabled() }
    #endif
    guard let client = SyncClient.shared else { return disabled() }
    let service = SessionAccountService(
      state: client.auth.currentSession == nil ? .signedOut : .signedIn,
      authenticate: {
        let credential = try await AppleAccountAuthorization.signInCredential()
        try Task.checkCancellation()
        _ = try await client.auth.signInWithIdToken(
          credentials: .init(
            provider: .apple, idToken: credential.token, nonce: credential.rawNonce))
      },
      logout: {
        do {
          try await client.auth.signOut(scope: .local)
        } catch {
          // The SDK removes the Keychain session before contacting the logout endpoint.
          guard client.auth.currentSession == nil else { throw error }
        }
        guard client.auth.currentSession == nil else { throw AccountRequestError.unavailable }
      },
      deleteRemote: {
        let code = try await AppleAccountAuthorization.deletionCode()
        try Task.checkCancellation()
        do {
          try await client.functions.invoke(
            "delete-account", options: .init(body: ["authorizationCode": code]))
        } catch FunctionsError.httpError(let status, _) {
          throw AccountRequestError.deletionStatus(status)
        }
      }, cleanup: cleanup)
    service.observeSession(changes: client.auth.authStateChanges) {
      client.auth.currentSession != nil
    }
    return service
  }

  private static func disabled() -> any AccountService {
    SessionAccountService(
      state: .notConfigured, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
  }

  #if DEBUG && targetEnvironment(simulator)
    private static func fake(arguments: [String], cleanup: @escaping AccountCleanup)
      -> any AccountService
    {
      if arguments.contains("--fake-account-signed-out") {
        return SessionAccountService(
          state: .signedOut, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: cleanup)
      }
      let fails = arguments.contains("--fake-account-delete-failure")
      let cancels = arguments.contains("--fake-account-delete-cancel")
      guard fails || cancels || arguments.contains("--fake-account-signed-in") else {
        return disabled()
      }
      return SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {},
        deleteRemote: {
          if cancels { throw CancellationError() }
          if fails { throw AccountRequestError.deletionStatus(503) }
        }, cleanup: cleanup)
    }
  #endif
}
