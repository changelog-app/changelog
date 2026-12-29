#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  /// The shipped faces once the estimate's time has passed, in the order of
  /// `docs/design/mockups/around-now/ring-widgets-light.png`.
  struct QAAroundNowBoard: View {
    let now: Date
    let light: Bool

    private var snapshot: WidgetSnapshot {
      SyntheticWidget.idle.snapshot(now: now, intervalMinutes: 120)
    }
    private var palette: PebblePalette { light ? .light : .dark }

    var body: some View {
      VStack(spacing: 8) {
        HStack(spacing: 8) {
          home(.systemSmall, id: "small")
          VStack(spacing: 8) {
            lock("care-times") {
              CareWidgetFace(
                content: .ready(snapshot), now: now, family: .accessoryRectangular,
                palette: palette)
            }
            lock("next-feed") { NextFeedAccessoryFace(content: .ready(snapshot), now: now) }
          }
        }
        home(.systemMedium, id: "medium")
        home(.systemLarge, id: "large")
      }
      .padding(8)
      .fixedSize()
      .background(palette.background)
      .environment(\.dynamicTypeSize, .large)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("around-now-board")
    }

    private func home(_ family: WidgetFamily, id: String) -> some View {
      let (frame, margins) = QAWidgetReference().home(family)
      let palette = PebblePalette.widget(
        light ? .light : .dark, family: family, mode: .fullColor, showsBackground: true)
      return CareWidgetFace(
        content: .ready(snapshot), now: now, family: family, palette: palette, margins: margins
      )
      .padding(margins)
      .frame(width: frame.width, height: frame.height)
      .background(palette.surfaceRaised)
      .clipShape(RoundedRectangle(cornerRadius: 20))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("around-now-\(id)")
    }

    private func lock(_ id: String, @ViewBuilder face: () -> some View) -> some View {
      let size = QAWidgetReference().rectangularContent
      let wallpaper: [Color] =
        light
        ? [Color(red: 0.98, green: 0.89, blue: 0.86), Color(red: 0.84, green: 0.74, blue: 0.76)]
        : [Color(red: 0.39, green: 0.12, blue: 0.21), Color(red: 0.14, green: 0.05, blue: 0.10)]
      return face()
        .foregroundStyle(light ? Color.black : Color.white)
        .frame(width: size[0], height: size[1])
        .accessibilityIdentifier("around-now-\(id)")
        .frame(width: size[0] + 14, height: size[1] + 14)
        .background(
          LinearGradient(colors: wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing),
          in: RoundedRectangle(cornerRadius: 20))
    }
  }
#endif
