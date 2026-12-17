import AuthenticationServices
import CryptoKit
import Security
import UIKit

@MainActor
final class AppleAccountAuthorization: NSObject, ASAuthorizationControllerDelegate {
  private struct Credential: Sendable {
    let subject: String
    let identityToken: Data?
    let authorizationCode: Data?
  }

  private let anchor: ASPresentationAnchor
  private var controller: ASAuthorizationController?
  private var continuation: CheckedContinuation<Credential, any Error>?

  private init(anchor: ASPresentationAnchor) {
    self.anchor = anchor
  }

  static func signInCredential() async throws -> (token: String, rawNonce: String) {
    var bytes = [UInt8](repeating: 0, count: 32)
    let status = bytes.withUnsafeMutableBytes { buffer in
      SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
    }
    guard status == errSecSuccess else { throw AccountRequestError.unavailable }
    let raw = hex(bytes)
    let credential = try await request(nonce: hex(SHA256.hash(data: Data(raw.utf8))))
    guard let data = credential.identityToken,
      let token = String(data: data, encoding: .utf8), !token.isEmpty
    else { throw AccountRequestError.incompleteAuthorization }
    return (token, raw)
  }

  static func deletionCredential() async throws -> (subject: String, code: String) {
    let credential = try await request(nonce: nil)
    guard let data = credential.authorizationCode,
      let code = String(data: data, encoding: .utf8), !code.isEmpty
    else { throw AccountRequestError.incompleteAuthorization }
    guard !credential.subject.isEmpty else { throw AccountRequestError.incompleteAuthorization }
    return (credential.subject, code)
  }

  private static func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  private static func request(nonce: String?) async throws -> Credential {
    try Task.checkCancellation()
    guard
      let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil })?.keyWindow
    else { throw AccountRequestError.unavailable }
    let flow = AppleAccountAuthorization(anchor: window)
    // Both controller delegates are weak.
    defer { withExtendedLifetime(flow) {} }
    let request = ASAuthorizationAppleIDProvider().createRequest()
    request.requestedScopes = []
    request.nonce = nonce
    return try await withCheckedThrowingContinuation { continuation in
      flow.continuation = continuation
      let controller = ASAuthorizationController(authorizationRequests: [request])
      flow.controller = controller
      controller.delegate = flow
      controller.presentationContextProvider = flow
      controller.performRequests()
    }
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
      complete(.failure(AccountRequestError.incompleteAuthorization))
      return
    }

    complete(
      .success(
        Credential(
          subject: credential.user, identityToken: credential.identityToken,
          authorizationCode: credential.authorizationCode))
    )
  }

  func authorizationController(
    controller: ASAuthorizationController, didCompleteWithError error: any Error
  ) {
    if (error as? ASAuthorizationError)?.code == .canceled {
      complete(.failure(CancellationError()))
    } else {
      complete(.failure(AccountRequestError.incompleteAuthorization))
    }
  }

  private func complete(_ result: Result<Credential, any Error>) {
    continuation?.resume(with: result)
    continuation = nil
    controller = nil
  }
}

extension AppleAccountAuthorization: ASAuthorizationControllerPresentationContextProviding {
  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    anchor
  }
}
