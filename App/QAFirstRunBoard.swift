#if DEBUG && targetEnvironment(simulator)
  import SwiftUI

  /// `-qaFirstRunBoard YES`: the lighthouse's four states, which pass too fast for a picture.
  struct QAFirstRunBoard: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      Grid(horizontalSpacing: 8, verticalSpacing: 24) {
        GridRow {
          state(.bottle, "Bottle")
          state(.diaper, "Diaper")
        }
        GridRow {
          state(.rest, "At rest")
          state(.still, "Reduce Motion")
        }
      }
      .padding(8)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background { PebbleBackground() }
      .environment(\.pebblePalette, scheme == .dark ? .dark : .light)
      .task { QAHooks.followAppearance() }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("qaFirstRunBoard")
    }

    private func state(_ light: LighthouseArt.Light, _ name: String) -> some View {
      VStack(spacing: 8) {
        LighthouseArt(light: light, travel: 0.4)
        Text(name).font(Pebble.TypeStyle.bannerSubtitle)
      }
    }
  }
#endif
