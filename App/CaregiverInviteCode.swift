import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct CaregiverInviteCode: View {
  let invite: MembershipInvite
  let renew: () -> Void
  /// After a long lock the first frame may still carry the tick from before.
  @State private var returned = Date.distantPast

  var body: some View {
    let image = Self.image(code: invite.code)
    let returning = NotificationCenter.default.publisher(
      for: UIApplication.willEnterForegroundNotification)
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let now = max(context.date, returned)
      let seconds = max(0, Int(ceil(invite.expiresAt.timeIntervalSince(now))))
      SettingsTray(title: "Invite partner") {
        if seconds == 0 {
          SettingsRow(title: "Code expired", symbol: "clock") {}
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("caregiverExpired")
        } else if let image {
          VStack(spacing: Pebble.Size.SettingsGroup.gap) {
            let time = String(format: "%d:%02d", seconds / 60, seconds % 60)
            Text("One use · Expires in \(time)")
              .font(Pebble.TypeStyle.rowTitle)
              .monospacedDigit()
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityHidden(true)
            Image(image, scale: 1, label: Text(MembershipInvite.label(seconds: seconds)))
              .interpolation(.none)
              .resizable()
              .scaledToFit()
              .padding(32)
              .background(.white)
              .frame(maxWidth: 250)
              .accessibilityIdentifier("caregiverQR")
          }
          .padding(Pebble.Size.SettingsGroup.rowPadding)
          .frame(maxWidth: .infinity)
        } else {
          SettingsRow(title: "Couldn’t show this code.", symbol: "exclamationmark.circle") {}
        }
        settingsButton("Show a new code", symbol: "arrow.clockwise", action: renew)
          .accessibilityIdentifier("caregiverNewCode")
      }
      .onChange(of: context.date >= invite.expiresAt) { _, expired in
        if expired { AccessibilityNotification.Announcement("Code expired").post() }
      }
    }
    .onReceive(returning) { _ in returned = .now }
  }

  private static func image(code: String) -> CGImage? {
    guard MembershipInvite.validCode(code) else { return nil }
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(code.utf8)
    guard let output = filter.outputImage else { return nil }
    return CIContext().createCGImage(output, from: output.extent)
  }
}
