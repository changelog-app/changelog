import CoreImage.CIFilterBuiltins
import SwiftUI

struct CaregiverInviteCode: View {
  let invite: MembershipInvite
  let renew: () -> Void

  var body: some View {
    let image = Self.image(code: invite.code)
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let seconds = max(0, Int(ceil(invite.expiresAt.timeIntervalSince(context.date))))
      if seconds == 0 {
        Text("Code expired").font(.headline).accessibilityIdentifier("caregiverExpired")
        Button("New code", action: renew).accessibilityIdentifier("caregiverNewCode")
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
        .accessibilityIdentifier("caregiverQR")
        Text(String(format: "Expires in %d:%02d", seconds / 60, seconds % 60))
          .monospacedDigit()
          .accessibilityHidden(true)
        Text("Anyone who scans this code and signs in with Apple can read the log. It works once.")
        Button("New code", action: renew).accessibilityIdentifier("caregiverNewCode")
      } else {
        Text("Couldn’t show this code.")
        Button("New code", action: renew).accessibilityIdentifier("caregiverNewCode")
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
