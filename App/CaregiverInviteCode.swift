import CoreImage.CIFilterBuiltins
import SwiftUI

struct CaregiverInviteCode: View {
  let invite: MembershipInvite
  let renew: () -> Void

  var body: some View {
    let image = Self.image(code: invite.code)
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let seconds = max(0, Int(ceil(invite.expiresAt.timeIntervalSince(context.date))))
      VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
        SettingsTray(title: "Invite partner") {
          if seconds == 0 {
            SettingsRow(title: "Code expired", symbol: "clock") {}
              .accessibilityIdentifier("caregiverExpired")
          } else if let image {
            let minutes = (seconds + 59) / 60
            let unit = minutes == 1 ? "minute" : "minutes"
            Image(
              image, scale: 1,
              label: Text("Invite code for your partner, expires in \(minutes) \(unit)")
            )
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .padding(32)
            .background(.white)
            .frame(maxWidth: 250)
            .padding(.vertical, Pebble.Size.SettingsGroup.gap)
            .accessibilityIdentifier("caregiverQR")
          } else {
            SettingsRow(title: "Couldn’t show this code.", symbol: "exclamationmark.circle") {}
          }
          settingsButton("New code", symbol: "arrow.clockwise", action: renew)
            .accessibilityIdentifier("caregiverNewCode")
        }
        if seconds > 0, image != nil {
          SettingsFootnote {
            Text(String(format: "Expires in %d:%02d", seconds / 60, seconds % 60))
              .monospacedDigit()
              .accessibilityHidden(true)
          }
          SettingsFootnote {
            Text(
              "Anyone who scans this code and signs in with Apple can read the log. It works once.")
          }
        }
      }
    }
  }

  private static func image(code: String) -> CGImage? {
    guard MembershipInvite.validCode(code) else { return nil }
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(code.utf8)
    guard let output = filter.outputImage else { return nil }
    return CIContext().createCGImage(output, from: output.extent)
  }
}
