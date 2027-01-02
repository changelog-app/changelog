import Core
import SwiftUI

typealias ErasePhoneAction = @MainActor @Sendable () async throws -> PhoneRemoval

extension EnvironmentValues {
  @Entry var erasePhone: ErasePhoneAction?
}

struct ErasePhoneStatus: View {
  let busy: Bool
  let result: String?

  var body: some View {
    if busy { ProgressView("Erasing this iPhone") }
    if let result { Text(result).accessibilityIdentifier("erase-phone-result") }
  }
}

struct ErasePhoneControl<Content: View>: View {
  let flow: CaregiverFlow?
  @ViewBuilder let content: ((() -> Void)?, Bool, String?) -> Content
  @Environment(\.erasePhone) private var erase
  @State private var confirming = false
  @State private var busy = false
  @State private var result: String?
  private let interrupted = "Couldn't finish erasing this iPhone. Try again."

  private var request: (() -> Void)? {
    guard erase != nil else { return nil }
    return { requestConfirmation() }
  }

  var body: some View {
    content(request, busy, result ?? (!busy && PhoneErase.blocked ? interrupted : nil))
      .confirmationDialog(
        "Erase this iPhone?", isPresented: $confirming, titleVisibility: .visible
      ) {
        Button("Erase this iPhone", role: .destructive, action: eraseConfirmed)
          .accessibilityIdentifier("confirm-erase-phone")
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          """
          All entries, sync settings and widget data are deleted from this iPhone only. \
          Your other iPhones and the shared log stay as they are. Older iPhone backups may still hold entries.
          """
        )
      }
  }

  private func requestConfirmation() {
    confirming = true
  }

  private func eraseConfirmed() {
    guard let erase else { return }
    let owner = flow?.ownerBeforeErase
    result = nil
    busy = true
    Task {
      let message: String
      do {
        let removal = try await erase()
        message = removal.message(isOwner: owner)
      } catch AccountRequestError.finishAccountRecovery {
        message =
          "Open Settings > Account to resolve the account deletion request before erasing this iPhone."
      } catch {
        Report.problem(.erasePhone, error)
        message = interrupted
      }

      result = message
      busy = false
      AccessibilityNotification.Announcement(message).post()
    }
  }
}

extension CaregiverFlow {
  var ownerBeforeErase: Bool? {
    guard !accountChanged, !sharingEnded else { return nil }
    if let member = sharingRoster?.first(where: \.isSelf) { return member.isOwner }
    switch page {
    case .owner: return true
    case .joined: return false
    default:
      // A second phone signed in as the owner didn't create the log.
      let cached = try? scope().file.read()
      return cached?.wasOwner == true ? true : nil
    }
  }
}
