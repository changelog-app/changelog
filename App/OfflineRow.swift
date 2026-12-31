import SwiftUI

/// In Today's footer while newer entries of the shared log may be missing.
struct OfflineRow: View {
  let open: () -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button(action: open) {
      HStack(spacing: Pebble.Spacing.cardHeaderGap) {
        Image(systemName: "icloud.slash")
          .font(.system(size: 17))
          .frame(width: 36, height: 36)
          .pebbleRaised(radius: 18)
        Text("Offline").font(Pebble.TypeStyle.pillLabel)
      }
      .foregroundStyle(palette.textPrimary)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .accessibilityLabel("Offline, newer entries may be missing")
    .accessibilityHint("Opens Caregivers")
    .accessibilityInputLabels(["Offline"])
    .accessibilityIdentifier("offlineSync")
  }
}
