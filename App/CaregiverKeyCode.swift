import SwiftUI

/// The code that brings this log to another iPhone of someone who is already in it.
struct CaregiverKeyCode: View {
  let flow: CaregiverFlow
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    SettingsTray(title: "New iPhone") {
      if let code = flow.keyCode {
        if let image = KeyCodePicture.image(of: code) {
          VStack(spacing: Pebble.Size.SettingsGroup.gap) {
            Text(SharingTexts.codeForPhone)
              .font(Pebble.TypeStyle.rowTitle)
              .foregroundStyle(palette.textPrimary)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("caregiverKeyPurpose")
            QRPicture(image: image, label: "Code for a new iPhone")
              .accessibilityIdentifier("caregiverKeyQR")
            KeyCodeWarning()
          }
          .padding(Pebble.Size.SettingsGroup.rowPadding)
          .frame(maxWidth: .infinity)
        } else {
          SettingsRow(title: "Couldn’t show this code.", symbol: "exclamationmark.circle") {}
        }
        settingsButton("Hide code", symbol: "eye.slash") { flow.hideKeyCode() }
          .accessibilityIdentifier("caregiverHideKey")
      } else {
        settingsButton(
          "Show a code for a new iPhone", symbol: "iphone", subtitle: SharingTexts.codeForPhone
        ) { flow.showKeyCode() }
        .accessibilityIdentifier("caregiverShowKey")
      }
    }
    .onDisappear { flow.hideKeyCode() }
  }
}
