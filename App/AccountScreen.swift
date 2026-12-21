import AuthenticationServices
import Core
import SwiftUI

struct SettingsPage<Content: View>: View {
  let title: String
  var spacing = Pebble.Spacing.cardPaddingHorizontal
  @ViewBuilder let content: () -> Content
  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: spacing) { content() }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Pebble.Spacing.screenMargin)
    }
    .background { PebbleBackground() }
    .foregroundStyle(palette.textPrimary)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .pebbleInlineTitleColor()
    .accessibilityHidden(scenePhase != .active)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
  }
}

struct AccountScreen: View {
  let account: any AccountService
  @Binding var busy: Bool
  var onSignIn: ((Bool) async -> Void)?
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.SettingsGroup
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .body) private var signInHeight = Pebble.Size.AppleButton.height
  @State private var confirmation: AccountConfirmation?
  @State private var confirmedAction: AccountAction?
  @State private var busyLabel: String?
  @State private var result: AccountNotice?
  @State private var successCount = 0
  @State private var failureCount = 0

  var body: some View {
    SettingsPage(title: "Account", spacing: Size.sectionGap) {
      VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
        AccountStatusSection(state: account.state)
        if let busyLabel {
          HStack(spacing: Pebble.Size.BusyRow.gap) {
            ProgressView().accessibilityHidden(true)
            Text(busyLabel)
          }
          .font(Pebble.TypeStyle.rowSubtitle.weight(.semibold))
          .foregroundStyle(palette.textSecondary)
          .frame(minHeight: Pebble.Size.BusyRow.minHeight)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("accountBusy")
        } else if let result {
          AccountResultBanner(notice: result).transition(.opacity)
        }
      }
      stateContent.disabled(busy)
    }
    .navigationBarBackButtonHidden(busy)
    .sensoryFeedback(.success, trigger: successCount)
    .sensoryFeedback(.warning, trigger: failureCount)
    .sheet(item: $confirmation, onDismiss: finishConfirmation) { sheet in
      AccountConfirmationSheet(sheet: sheet) { action in
        confirmedAction = action
        confirmation = nil
      }
    }
  }

  @ViewBuilder private var stateContent: some View {
    switch account.state {
    case .notConfigured, .recoveryUnavailable: EmptyView()
    case .signedOut:
      accountInfo
      appleSignIn
    case .signedIn:
      let caption = "If you sign out, your journal stays on this iPhone."
      actionSection("On this iPhone", caption: caption) {
        settingsButton("Sign out", symbol: "rectangle.portrait.and.arrow.right") { run(.signOut) }
          .accessibilityHint(caption)
          .accessibilityIdentifier("accountSignOut")
      }
      deleteButton(allowErase: true, retrying: false)
    case .deletionRecovery(let confirmed, let eraseRequested, let canRetryRemote):
      recovery(confirmed: confirmed, eraseRequested: eraseRequested, canRetryRemote: canRetryRemote)
    }
  }

  private var accountInfo: some View {
    SettingsTray(title: "What an account does") {
      SettingsRow(
        title: "Share with a partner", symbol: "person.2",
        subtitle: SyncPolicy.realDataEnabled
          ? "Sign in to create or join a shared log."
          : "Sign in to create or join a practice log. Today stays private."
      ) {}
      .accessibilityElement(children: .combine)
      SettingsRow(
        title: "Your journal stays on this iPhone", symbol: "iphone",
        subtitle: "Signing out or deleting your account keeps it, unless you choose to erase it."
      ) {}
      .accessibilityElement(children: .combine)
      SettingsRow(
        title: "No name or email", symbol: "eye.slash",
        subtitle: "Changelog doesn't ask Apple for them."
      ) {}
      .accessibilityElement(children: .combine)
    }
  }

  private var appleSignIn: some View {
    let height = min(
      Pebble.Size.AppleButton.maxHeight, max(Pebble.Size.AppleButton.minHeight, signInHeight))
    return VStack(alignment: .leading, spacing: Size.footnoteGap) {
      AppleSignInControl(style: mode == .light ? .black : .white, cornerRadius: height / 2) {
        run(.signIn)
      }
      .id(mode == .light)
      .frame(maxWidth: .infinity)
      .frame(height: height)
      SettingsFootnote { Text("You can sign out or delete your account at any time.") }
    }
  }

  private func actionSection<Rows: View>(
    _ title: LocalizedStringKey, caption: String, @ViewBuilder rows: @escaping () -> Rows
  ) -> some View {
    VStack(alignment: .leading, spacing: Size.footnoteGap) {
      SettingsTray(title: title, rows: rows)
      SettingsFootnote { Text(caption) }
    }
  }

  private func deleteButton(allowErase: Bool, retrying: Bool) -> some View {
    actionSection(
      "Account deletion",
      caption: retrying
        ? "Apple will ask you to confirm it's you."
        : "Deletes your account and any shared logs you own."
    ) {
      settingsButton(
        retrying ? "Retry account deletion" : "Delete account", symbol: "trash", destructive: true
      ) { confirmation = .delete(allowErase: allowErase, retrying: retrying) }
      .accessibilityHint("Opens a summary before anything is deleted")
      .accessibilityIdentifier(retrying ? "retryAccountDelete" : "accountDelete")
    }
  }

  @ViewBuilder private func recovery(
    confirmed: Bool, eraseRequested: Bool, canRetryRemote: Bool
  ) -> some View {
    if !confirmed && canRetryRemote {
      deleteButton(allowErase: eraseRequested, retrying: true)
      SettingsTray(title: "On this iPhone") {
        settingsButton("Sign out on this iPhone", symbol: "rectangle.portrait.and.arrow.right") {
          run(.recoverySignOut)
        }
        .accessibilityIdentifier("recoverySignOut")
      }
    } else {
      let detail = "This step does not erase or restore journal entries."
      actionSection(
        "On this iPhone",
        caption: confirmed
          ? detail : "\(detail) Apple will ask you to verify the account that asked for deletion."
      ) {
        settingsButton("Clear account data", symbol: "iphone") {
          run(.finishLocally(erase: false, remoteConfirmed: confirmed))
        }
        .accessibilityIdentifier("accountKeepJournals")
      }
    }
    if eraseRequested {
      actionSection("Journal", caption: "You asked to erase it when you deleted your account.") {
        settingsButton("Erase the journal from this iPhone", symbol: "trash", destructive: true) {
          confirmation = .localErase(remoteConfirmed: confirmed)
        }
        .accessibilityHint("Asks before erasing the journal from this iPhone")
        .accessibilityIdentifier("accountLocalErase")
      }
    }
  }

  private func finishConfirmation() {
    guard let action = confirmedAction else { return }
    confirmedAction = nil
    run(action)
  }

  private func run(_ action: AccountAction) {
    guard !busy else { return }
    busy = true
    busyLabel = action.busyLabel
    result = nil
    AccessibilityNotification.Announcement(action.busyLabel).post()
    Task {
      let notice: AccountNotice?
      do {
        try await action.perform(using: account)
        notice = action.success
        successCount += 1
      } catch is CancellationError {
        notice = action.cancellation
      } catch {
        notice = action.failure
      }
      if notice?.kind == .failure { failureCount += 1 }
      if case .signIn = action { await onSignIn?(notice == nil && account.state == .signedIn) }
      busy = false
      busyLabel = nil
      withAnimation(mode.isStill(reduceMotion: reduceMotion) ? nil : .easeOut(duration: 0.2)) {
        result = notice
      }
      AccessibilityNotification.Announcement(notice?.message ?? "Signed in with Apple.").post()
    }
  }
}

private struct AccountStatusSection: View {
  let state: AccountState
  @Environment(\.pebblePalette) private var palette

  private var symbol: String {
    switch state {
    case .notConfigured: "info.circle"
    case .signedOut: "person.crop.circle"
    case .signedIn: "person.crop.circle.badge.checkmark"
    case .deletionRecovery(true, _, _): "checkmark.circle"
    case .deletionRecovery, .recoveryUnavailable: "exclamationmark.circle"
    }
  }

  private var detail: String {
    switch state {
    case .notConfigured:
      "This build can't sign in. You can keep logging. Your journal is saved on this iPhone."
    case .signedOut:
      "You can log without an account. Signing in lets you set up sharing or resume a shared log."
    case .signedIn:
      SyncPolicy.realDataEnabled
        ? "Open Caregivers in Settings to manage sharing."
        : "Open Caregivers in Settings to manage your practice log. Today stays private."
    case .deletionRecovery(true, _, _): "Finish clearing account data from this iPhone."
    case .deletionRecovery(false, _, true):
      "Changelog didn't hear back from the server. You can try again or sign out on this iPhone."
    case .deletionRecovery(false, _, false):
      "Changelog can't tell whether your account was deleted. These choices only affect this iPhone."
    case .recoveryUnavailable:
      "A deletion request on this iPhone came from a different account or a different build of Changelog. "
        + "Nothing on this iPhone changes until it's resolved."
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
      SettingsTray(title: "Status") {
        SettingsRow(
          title: "Account", symbol: symbol, stackTrailing: true, titleIsDecorative: true
        ) {
          Text(state.statusText)
            .font(.body)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("accountStatus")
        }
      }
      SettingsFootnote { Text(detail) }
      if case .recoveryUnavailable = state {
        SettingsFootnote {
          Text(
            "If this keeps showing, copy diagnostics in Settings and include them when you report it."
          )
        }
      }
    }
  }
}

/// Keep Apple's button artwork and accessibility behavior while the service handles authorization.
struct AppleSignInControl: UIViewRepresentable {
  let style: ASAuthorizationAppleIDButton.Style
  var cornerRadius: CGFloat?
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
    if let cornerRadius { button.cornerRadius = cornerRadius }
    button.isEnabled = context.environment.isEnabled
    button.alpha = button.isEnabled ? 1 : CGFloat(Pebble.Size.disabledOpacity)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, uiView: ASAuthorizationAppleIDButton, context: Context
  ) -> CGSize? {
    guard cornerRadius != nil, let width = proposal.width, let height = proposal.height else {
      return nil
    }
    return CGSize(width: width, height: height)
  }

  @MainActor
  final class Coordinator: NSObject {
    var signIn: () -> Void

    init(signIn: @escaping () -> Void) { self.signIn = signIn }

    @objc func activate() { signIn() }
  }
}
