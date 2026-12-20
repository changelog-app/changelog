import SwiftUI

extension EnvironmentValues {
  @Entry var erasePhone: (@MainActor @Sendable () async throws -> Void)?
}

struct ErasePhoneButton: View {
  var body: some View {
    ErasePhoneControl { erase, busy, result in
      if let erase {
        Button("Erase this iPhone", role: .destructive, action: erase)
          .buttonStyle(.bordered)
          .controlSize(.large)
          .disabled(busy)
          .accessibilityIdentifier("erase-phone")
        ErasePhoneStatus(busy: busy, result: result)
      }
    }
  }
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
  @ViewBuilder let content: ((() -> Void)?, Bool, String?) -> Content
  @Environment(\.erasePhone) private var erase
  @State private var confirming = false
  @State private var busy = false
  @State private var result: String?

  private var request: (() -> Void)? {
    guard erase != nil else { return nil }
    return { requestConfirmation() }
  }

  var body: some View {
    content(request, busy, result)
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
    result = nil
    confirming = true
  }

  private func eraseConfirmed() {
    guard let erase else { return }
    busy = true
    Task {
      let message: String
      do {
        try await erase()
        message = "Erased from this iPhone."
      } catch AccountRequestError.finishAccountRecovery {
        message =
          "Open Settings > Account to resolve the account deletion request before erasing this iPhone."
      } catch {
        message = "Couldn't finish erasing this iPhone. Try again."
      }
      result = message
      busy = false
      AccessibilityNotification.Announcement(message).post()
    }
  }
}
