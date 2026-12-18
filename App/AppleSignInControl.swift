import AuthenticationServices
import SwiftUI

/// Keep Apple's button artwork and accessibility behavior while the service handles authorization.
struct AppleSignInControl: UIViewRepresentable {
  let style: ASAuthorizationAppleIDButton.Style
  let signIn: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(signIn: signIn) }

  func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
    let button = ASAuthorizationAppleIDButton(type: .signIn, style: style)
    button.accessibilityIdentifier = "accountSignIn"
    button.addTarget(
      context.coordinator, action: #selector(Coordinator.activate), for: .touchUpInside)
    return button
  }

  func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
    context.coordinator.signIn = signIn
    button.isEnabled = context.environment.isEnabled
  }

  @MainActor
  final class Coordinator: NSObject {
    var signIn: () -> Void

    init(signIn: @escaping () -> Void) { self.signIn = signIn }

    @objc func activate() { signIn() }
  }
}
