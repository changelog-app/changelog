import AuthenticationServices
import SwiftUI

struct MoreScreen: View {
  let store: QuickLogStore
  @Binding var account: (any AccountService)?

  var body: some View {
    SettingsPage(title: "More") {
      if let account {
        row("Caregivers", symbol: "person.2", id: "moreCaregivers") {
          if let directory = store.accountFiles?.directory {
            CaregiversScreen(store: store, account: account, directory: directory)
          } else {
            SettingsPage(title: "Caregivers") {
              if store.syncEnabled {
                Text(
                  "You and Partner share this practice journal. Your own journal stays separate.")
              } else {
                Text("Sharing isn't available for this journal.")
              }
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
    case .deletionRecovery(let confirmed, _, _):
      confirmed ? "Local cleanup pending" : "Deletion not confirmed"
    case .recoveryUnavailable: "Can't verify the deletion request"
    }
  }
}

struct SettingsPage<Content: View>: View {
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
  private enum Confirmation: Hashable, Identifiable {
    case delete(allowErase: Bool, retrying: Bool)
    case localErase(remoteConfirmed: Bool)
    var id: Self { self }
  }

  private enum ConfirmedAction {
    case delete(erase: Bool)
    case localErase(remoteConfirmed: Bool)
  }

  @State private var confirmation: Confirmation?
  @State private var confirmedAction: ConfirmedAction?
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
        deleteButton(allowErase: true, retrying: false)
      case .deletionRecovery(let confirmed, let eraseRequested, let canRetryRemote):
        recovery(
          confirmed: confirmed, eraseRequested: eraseRequested, canRetryRemote: canRetryRemote)
      case .recoveryUnavailable:
        Text("Changelog can't verify the account for this request. Local cleanup is unavailable.")
      }
      if busy { ProgressView("Please wait") }
      if let result {
        Text(result).accessibilityIdentifier("accountResult")
      }
    }
    .disabled(busy)
    .navigationBarBackButtonHidden(busy)
    .sheet(item: $confirmation, onDismiss: finishConfirmation) { sheet in
      switch sheet {
      case .delete(let allowErase, let retrying):
        DeleteAccountSheet(allowErase: allowErase, retrying: retrying) { erase in
          confirmedAction = .delete(erase: erase)
          confirmation = nil
        }
      case .localErase(let remoteConfirmed):
        LocalEraseSheet(remoteConfirmed: remoteConfirmed) {
          confirmedAction = .localErase(remoteConfirmed: remoteConfirmed)
          confirmation = nil
        }
      }
    }
  }

  private func deleteButton(allowErase: Bool, retrying: Bool) -> some View {
    Button(retrying ? "Retry account deletion" : "Delete account", role: .destructive) {
      result = nil
      confirmation = .delete(allowErase: allowErase, retrying: retrying)
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .accessibilityIdentifier(retrying ? "retryAccountDelete" : "accountDelete")
  }

  @ViewBuilder private func recovery(
    confirmed: Bool, eraseRequested: Bool, canRetryRemote: Bool
  ) -> some View {
    if !confirmed && canRetryRemote {
      Text(
        "Changelog didn't receive confirmation from the server. You can try deleting your account again."
      )
      deleteButton(allowErase: eraseRequested, retrying: true)
      Button("Sign out and keep journals") {
        run(
          success: "Signed out on this iPhone. Server deletion wasn't confirmed.",
          failure: "Couldn't finish signing out. Try again."
        ) {
          try await account.finishDeletionLocally(eraseThisIPhone: false)
        }
      }
      .buttonStyle(.bordered)
      .controlSize(.large)
      .accessibilityIdentifier("recoverySignOut")
    } else {
      if confirmed {
        Text("Your account was deleted. Choose what to keep on this iPhone.")
      } else {
        Text(
          "Changelog can't confirm whether your account was deleted. These choices affect only this iPhone."
        )
        Text("Apple will ask you to verify the account that requested deletion.")
      }
      Button("Clear account data and keep journals") {
        finishLocally(erase: false, remoteConfirmed: confirmed)
      }
      .buttonStyle(.bordered)
      .controlSize(.large)
      .accessibilityIdentifier("accountKeepJournals")
    }
    if eraseRequested {
      Button("Erase journals from this iPhone", role: .destructive) {
        result = nil
        confirmation = .localErase(remoteConfirmed: confirmed)
      }
      .buttonStyle(.bordered)
      .controlSize(.large)
      .accessibilityIdentifier("accountLocalErase")
    }
  }

  private func finishConfirmation() {
    guard let action = confirmedAction else { return }
    confirmedAction = nil
    switch action {
    case .delete(let erase):
      run(
        success: erase
          ? "Account deleted. The journal was erased from this iPhone."
          : "Account deleted. Your journal is still on this iPhone.",
        failure: "Couldn't finish deleting your account. Try again."
      ) {
        try await account.deleteAccount(eraseThisIPhone: erase)
      }
    case .localErase(let remoteConfirmed):
      finishLocally(erase: true, remoteConfirmed: remoteConfirmed)
    }
  }

  private func finishLocally(erase: Bool, remoteConfirmed: Bool) {
    let localResult =
      erase
      ? "Journals erased from this iPhone."
      : "Account data cleared. No journal entries were erased in this step."
    let success = remoteConfirmed ? localResult : localResult + " Server deletion wasn't confirmed."
    run(success: success, failure: "Couldn't finish clearing data on this iPhone. Try again.") {
      try await account.finishDeletionLocally(eraseThisIPhone: erase)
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
  let allowErase: Bool
  let retrying: Bool
  let confirm: (Bool) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @State private var erase = false

  var body: some View {
    NavigationStack {
      SettingsPage(title: "Delete account?") {
        Text(
          "This deletes your account and any shared logs you own. You'll leave any logs you joined."
        )
        Text("Other caregivers keep the entries already on their phones.")
        if allowErase {
          Text("Your journal stays on this iPhone unless you choose to erase it.")
          Toggle("Also erase this iPhone", isOn: $erase)
            .accessibilityIdentifier("eraseThisIPhone")
        } else {
          Text("Your journal stays on this iPhone.")
        }
        if erase {
          Text("This permanently erases your journal and any practice journal from this iPhone.")
          if retrying { Text("This includes entries added since your first request.") }
        }
        Text("Apple will ask you to confirm it's you.")
        Button(role: .destructive) {
          confirm(erase)
        } label: {
          Text("Delete account").font(Pebble.TypeStyle.logButtonLabel)
            .foregroundStyle(palette.stopColors.label)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Pebble.Spacing.cardPaddingHorizontal)
            .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetPrimary.height)
        }
        .buttonStyle(PebbleButtonStyle(stop: true))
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

private struct LocalEraseSheet: View {
  let remoteConfirmed: Bool
  let confirm: () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      SettingsPage(title: "Erase local journals?") {
        Text(
          "This permanently erases your journal and any practice journal from this iPhone."
        )
        Text("This includes entries added since your deletion request.")
        Text("Other caregivers keep the entries on their phones.")
        if !remoteConfirmed {
          Text("This doesn't delete your account on the server.")
          Text("Apple will ask you to verify the account that requested deletion.")
        }
        Button("Erase journals from this iPhone", role: .destructive, action: confirm)
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .accessibilityIdentifier("confirmLocalErase")
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("cancelLocalErase")
        }
      }
    }
  }
}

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
