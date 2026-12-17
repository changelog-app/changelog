import AuthenticationServices
import SwiftUI

struct MoreScreen: View {
  let store: QuickLogStore
  @Binding var account: (any AccountService)?

  var body: some View {
    SettingsPage(title: "More") {
      if let account {
        row("Caregivers", symbol: "person.2", id: "moreCaregivers") {
          SettingsPage(title: "Caregivers") {
            if store.syncEnabled {
              Text("You and Partner share this practice journal. Your own journal stays separate.")
            } else {
              Text("This journal isn't shared with another caregiver.")
            }
          }
        }
        row("Account", symbol: "person.crop.circle", id: "moreAccount") {
          AccountScreen(account: account)
        }
        row("Diagnostics", symbol: "stethoscope", id: "moreDiagnostics") {
          SettingsPage(title: "Diagnostics") {
            VStack(alignment: .leading, spacing: Pebble.Spacing.cardFooterTopGap) {
              Text("Account").font(.headline)
              Text(account.state.statusText)
            }
            .padding(Pebble.Spacing.cardPaddingHorizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pebbleRecessed(radius: Pebble.Radius.estimateBox)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Account")
            .accessibilityValue(account.state.statusText)
            .accessibilityIdentifier("diagnosticsAccount")
          }
        }
      } else {
        ProgressView("Opening settings")
      }
    }
    .task {
      guard account == nil else { return }
      account = AccountServices.make { erase in
        try await store.cleanUpAccount(eraseThisIPhone: erase)
      }
    }
  }

  private func row<Destination: View>(
    _ title: String, symbol: String, id: String,
    @ViewBuilder destination: @escaping () -> Destination
  ) -> some View {
    NavigationLink {
      destination()
    } label: {
      HStack(spacing: Pebble.Spacing.rowChipToText) {
        GlyphChip(image: Image(systemName: symbol))
        Text(title).font(.headline)
        Spacer()
        Image(systemName: "chevron.right").accessibilityHidden(true)
      }
      .padding(Pebble.Spacing.rowPaddingHorizontal)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
    .accessibilityIdentifier(id)
  }
}

extension AccountState {
  fileprivate var statusText: String {
    switch self {
    case .notConfigured: "Sync isn't set up in this build"
    case .signedOut: "Not signed in"
    case .signedIn: "Signed in with Apple"
    }
  }
}

private struct SettingsPage<Content: View>: View {
  let title: String
  @ViewBuilder let content: () -> Content
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.cardPaddingHorizontal) {
        content()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(Pebble.Spacing.screenMargin)
    }
    .background { PebbleBackground() }
    .foregroundStyle(palette.textPrimary)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
  }
}

private struct AccountScreen: View {
  let account: any AccountService
  @Environment(\.pebbleMode) private var mode
  @ScaledMetric(relativeTo: .body) private var signInHeight = Pebble.Size.minTapTarget
  @State private var showingDelete = false
  @State private var confirmedErase: Bool?
  @State private var busy = false
  @State private var result: String?

  var body: some View {
    SettingsPage(title: "Account") {
      Text(account.state.statusText)
        .font(.headline)
        .accessibilityIdentifier("accountStatus")
      switch account.state {
      case .notConfigured:
        EmptyView()
      case .signedOut:
        AppleSignInControl(style: mode == .light ? .black : .white) {
          run(success: "Signed in with Apple.", failure: "Couldn't sign in. Try again.") {
            try await account.signIn()
          }
        }
        .id(mode == .light)
        .frame(height: max(signInHeight, Pebble.Size.minTapTarget))
      case .signedIn:
        Text("If you sign out, your journal stays on this iPhone.")
        Button("Sign out") {
          run(success: "Signed out.", failure: "Couldn't finish signing out. Try again.") {
            try await account.signOut()
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityIdentifier("accountSignOut")
        Button("Delete account", role: .destructive) {
          result = nil
          showingDelete = true
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityIdentifier("accountDelete")
      }
      if busy { ProgressView("Please wait") }
      if let result {
        Text(result).accessibilityIdentifier("accountResult")
      }
    }
    .disabled(busy)
    .navigationBarBackButtonHidden(busy)
    .sheet(isPresented: $showingDelete, onDismiss: deleteIfConfirmed) {
      DeleteAccountSheet { erase in
        confirmedErase = erase
        showingDelete = false
      }
    }
  }

  private func deleteIfConfirmed() {
    guard let erase = confirmedErase else { return }
    confirmedErase = nil
    run(
      success: erase
        ? "Account deleted. The journal was erased from this iPhone."
        : "Account deleted. Your journal is still on this iPhone.",
      failure: "Couldn't finish deleting your account. Try again."
    ) {
      try await account.deleteAccount(eraseThisIPhone: erase)
    }
  }

  private func run(success: String, failure: String, operation: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    result = nil
    Task {
      let message: String
      do {
        try await operation()
        message = success
      } catch is CancellationError {
        message = "Canceled."
      } catch {
        message = failure
      }
      busy = false
      result = message
      AccessibilityNotification.Announcement(message).post()
    }
  }
}

private struct DeleteAccountSheet: View {
  let confirm: (Bool) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var erase = false

  var body: some View {
    NavigationStack {
      SettingsPage(title: "Delete account?") {
        Text(
          "This deletes your account and any shared logs you own. Other caregivers keep the entries already on their phones. You'll leave any logs you joined."
        )
        Text("Your journal stays on this iPhone unless you choose to erase it.")
        Toggle("Also erase this iPhone", isOn: $erase)
          .accessibilityIdentifier("eraseThisIPhone")
        if erase {
          Text("This permanently erases your journal and any practice journal from this iPhone.")
        }
        Text("Apple will ask you to confirm it's you.")
        Button("Delete account", role: .destructive) { confirm(erase) }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .accessibilityIdentifier("confirmAccountDelete")
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("cancelAccountDelete")
        }
      }
    }
  }
}

/// Keep Apple's button artwork and accessibility behavior while the service handles authorization.
private struct AppleSignInControl: UIViewRepresentable {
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
