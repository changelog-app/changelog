import SwiftUI

extension EnvironmentValues {
  @Entry var erasePhone: (@MainActor @Sendable () async throws -> Void)?
}

struct ErasePhoneButton: View {
  @Environment(\.erasePhone) private var erase
  @State private var confirming = false
  @State private var busy = false
  @State private var result: String?

  var body: some View {
    if let erase {
      Button("Erase this iPhone", role: .destructive) {
        result = nil
        confirming = true
      }
      .buttonStyle(.bordered)
      .controlSize(.large)
      .disabled(busy)
      .accessibilityIdentifier("erase-phone")
      .confirmationDialog(
        "Erase this iPhone?", isPresented: $confirming, titleVisibility: .visible
      ) {
        Button("Erase this iPhone", role: .destructive) {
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
      if busy { ProgressView("Erasing this iPhone") }
      if let result { Text(result).accessibilityIdentifier("erase-phone-result") }
    }
  }
}
