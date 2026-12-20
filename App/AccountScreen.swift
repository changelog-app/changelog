import AuthenticationServices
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
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .body) private var signInHeight = Pebble.Size.AppleButton.height
  @State private var confirmation: AccountConfirmation?
  @State private var confirmedAction: AccountAction?
  @State private var busyLabel: String?
  @State private var result: AccountNotice?
  @State private var successCount = 0
  @State private var failureCount = 0

  var body: some View {
    SettingsPage(title: "Account", spacing: Pebble.Size.accountBlockGap) {
      VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
        AccountStatusCard(state: account.state)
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
    case .notConfigured: EmptyView()
    case .signedOut:
      VStack(spacing: Pebble.Spacing.screenMargin) {
        if typeSize.isAccessibilitySize {
          appleSignIn
          accountInfo
        } else {
          accountInfo
          appleSignIn
        }
      }
    case .signedIn:
      let caption = "If you sign out, your journal stays on this iPhone."
      AccountActionRow(
        title: "Sign out", symbol: "rectangle.portrait.and.arrow.right",
        identifier: "accountSignOut",
        caption: caption, hint: caption
      ) { run(.signOut) }
      deleteButton(allowErase: true, retrying: false)
    case .deletionRecovery(let confirmed, let eraseRequested, let canRetryRemote):
      recovery(confirmed: confirmed, eraseRequested: eraseRequested, canRetryRemote: canRetryRemote)
    case .recoveryUnavailable:
      AccountCaption(
        text:
          "If this keeps showing, copy diagnostics in Settings and include them when you report it."
      )
    }
  }

  private var accountInfo: some View {
    AccountInfoTray(title: "What an account does") {
      AccountInfoRow(
        symbol: "person.2", title: "Needed for sharing, later",
        subtitle: "Sharing the log with a partner comes in a later update.")
      AccountInfoSeparator()
      AccountInfoRow(
        symbol: "iphone", title: "Your journal stays on this iPhone",
        subtitle: "Signing out or deleting your account keeps it, unless you choose to erase it.")
      AccountInfoSeparator()
      AccountInfoRow(
        symbol: "eye.slash", title: "No name or email",
        subtitle: "Changelog doesn't ask Apple for them.")
    }
  }

  private var appleSignIn: some View {
    let height = min(
      Pebble.Size.AppleButton.maxHeight, max(Pebble.Size.AppleButton.minHeight, signInHeight))
    return VStack(spacing: Pebble.Size.captionGap) {
      AppleSignInControl(style: mode == .light ? .black : .white, cornerRadius: height / 2) {
        run(.signIn)
      }
      .id(mode == .light)
      .frame(maxWidth: .infinity)
      .frame(height: height)
      AccountCaption(text: "You can sign out or delete your account at any time.", centered: true)
    }
  }

  private func deleteButton(allowErase: Bool, retrying: Bool) -> some View {
    AccountActionRow(
      title: retrying ? "Retry account deletion" : "Delete account", symbol: "trash",
      identifier: retrying ? "retryAccountDelete" : "accountDelete", destructive: true,
      caption: retrying
        ? "Apple will ask you to confirm it's you."
        : "Deletes your account and any shared logs you own.",
      hint: "Opens a summary before anything is deleted"
    ) { confirmation = .delete(allowErase: allowErase, retrying: retrying) }
  }

  @ViewBuilder private func recovery(
    confirmed: Bool, eraseRequested: Bool, canRetryRemote: Bool
  ) -> some View {
    if !confirmed && canRetryRemote {
      deleteButton(allowErase: eraseRequested, retrying: true)
      AccountActionRow(
        title: "Sign out on this iPhone", symbol: "rectangle.portrait.and.arrow.right",
        identifier: "recoverySignOut"
      ) { run(.recoverySignOut) }
    } else {
      let detail = "This step does not erase or restore journal entries."
      AccountActionRow(
        title: "Clear account data", symbol: "iphone",
        identifier: "accountKeepJournals",
        caption: confirmed
          ? detail : "\(detail) Apple will ask you to verify the account that asked for deletion."
      ) { run(.finishLocally(erase: false, remoteConfirmed: confirmed)) }
    }
    if eraseRequested {
      AccountActionRow(
        title: "Erase the journal from this iPhone", symbol: "trash",
        identifier: "accountLocalErase",
        destructive: true, caption: "You asked to erase it when you deleted your account."
      ) { confirmation = .localErase(remoteConfirmed: confirmed) }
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
      busy = false
      busyLabel = nil
      withAnimation(mode.isStill(reduceMotion: reduceMotion) ? nil : .easeOut(duration: 0.2)) {
        result = notice
      }
      AccessibilityNotification.Announcement(notice?.message ?? "Signed in with Apple.").post()
    }
  }
}

private struct AccountStatusCard: View {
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
      "You can log without an account. Signing in doesn't upload entries or turn on sharing yet."
    case .signedIn:
      "Sharing with a partner comes in a later update. Until then, your entries stay on this iPhone."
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
    VStack(alignment: .leading, spacing: Pebble.Size.AccountStatusCard.bodyTopGap) {
      AccountChipLabel(symbol: symbol, size: Pebble.Size.AccountStatusCard.chip) {
        Text(state.statusText)
          .font(Pebble.TypeStyle.cardTitle)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("accountStatus")
      }
      Text(detail).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
    }
    .padding(Pebble.Size.AccountStatusCard.padding)
    .pebbleRecessed(radius: Pebble.Size.AccountStatusCard.radius)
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
