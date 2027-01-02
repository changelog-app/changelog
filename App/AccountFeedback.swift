import Core
import SwiftUI

struct AccountNotice: Equatable {
  enum Kind { case success, failure, canceled }
  let kind: Kind
  let title: String
  let subtitle: String?

  init(_ kind: Kind, _ title: String, _ subtitle: String? = nil) {
    self.kind = kind
    self.title = title
    self.subtitle = subtitle
  }

  var message: String { [title, subtitle].compactMap { $0 }.joined(separator: " ") }

  var symbol: String {
    switch kind {
    case .success: "checkmark.circle"
    case .failure: "exclamationmark.circle"
    case .canceled: "info.circle"
    }
  }
}

enum AccountAction {
  case signIn, signOut, recoverySignOut
  case delete(erase: Bool, retrying: Bool)
  case finishLocally(erase: Bool, remoteConfirmed: Bool)

  var busyLabel: String {
    switch self {
    case .signIn: "Signing in"
    case .signOut, .recoverySignOut: "Signing out"
    case .delete: "Deleting your account"
    case .finishLocally(let erase, _): erase ? "Erasing the journal" : "Clearing account data"
    }
  }

  @MainActor
  func perform(using account: any AccountService) async throws {
    switch self {
    case .signIn: try await account.signIn()
    case .signOut: try await account.signOut()
    case .delete(let erase, _): try await account.deleteAccount(eraseThisIPhone: erase)
    case .recoverySignOut: try await account.finishDeletionLocally(eraseThisIPhone: false)
    case .finishLocally(let erase, _):
      try await account.finishDeletionLocally(eraseThisIPhone: erase)
    }
  }

  /// How reports name it.
  var step: ReportProblem {
    switch self {
    case .signIn: .signIn
    case .signOut, .recoverySignOut: .signOut
    case .delete, .finishLocally: .deleteAccount
    }
  }

  var success: AccountNotice? {
    let kept = "Your journal is still on this iPhone."
    let noErasure = "No journal entries were erased in this step."
    let unconfirmed = "Changelog couldn't confirm the server deleted your account."
    switch self {
    case .signIn: return nil
    case .signOut: return AccountNotice(.success, "Signed out.", kept)
    case .recoverySignOut: return AccountNotice(.success, "Signed out on this iPhone.", unconfirmed)
    case .delete(false, true): return AccountNotice(.success, "Account deleted.", noErasure)
    case .delete(let erase, _):
      return AccountNotice(
        .success, "Account deleted.", erase ? "The journal was erased from this iPhone." : kept)
    case .finishLocally(true, let confirmed):
      return AccountNotice(
        .success, "Journal erased from this iPhone.", confirmed ? nil : unconfirmed)
    case .finishLocally(false, let confirmed):
      return AccountNotice(
        .success, "Account data cleared.", confirmed ? noErasure : "\(noErasure) \(unconfirmed)")
    }
  }

  var failure: AccountNotice {
    let title =
      switch self {
      case .signIn: "Couldn't sign in."
      case .signOut, .recoverySignOut: "Couldn't finish signing out."
      case .delete: "Couldn't finish deleting your account."
      case .finishLocally: "Couldn't finish clearing data on this iPhone."
      }
    return AccountNotice(.failure, title, "Try again.")
  }

  var cancellation: AccountNotice {
    switch self {
    case .signIn: AccountNotice(.canceled, "Sign in canceled.", "Nothing changed.")
    case .delete(_, true):
      AccountNotice(.canceled, "Retry canceled.", "Nothing changed in this step.")
    case .delete: AccountNotice(.canceled, "Deletion canceled.", "Nothing was deleted.")
    case .finishLocally: AccountNotice(.canceled, "Canceled.", "Nothing changed.")
    case .signOut, .recoverySignOut: failure
    }
  }
}

struct AccountResultBanner: View {
  let notice: AccountNotice
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    HStack(spacing: Pebble.Spacing.cardHeaderGap) {
      Image(systemName: notice.symbol)
        .font(.system(size: 22))
        .accessibilityHidden(true)
      VStack(alignment: .leading) {
        Text(notice.title).font(Pebble.TypeStyle.bannerTitle)
        if let subtitle = notice.subtitle {
          Text(subtitle).font(Pebble.TypeStyle.bannerSubtitle).foregroundStyle(
            palette.textSecondary)
        }
      }
    }
    .pebbleBanner()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(notice.message)
    .accessibilityIdentifier("accountResult")
  }
}
