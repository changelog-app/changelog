import Core
import SwiftUI

@main
struct ChangelogApp: App {
  @State private var store = QuickLogStore(
    journal: Journal(
      url: URL.applicationSupportDirectory.appending(path: "CareJournal/events.jsonl"))
  )

  var body: some Scene {
    WindowGroup {
      PebbleRoot(store: store)
    }
  }

  init() {
    let appearance = UINavigationBarAppearance()
    appearance.configureWithTransparentBackground()
    let title = UIFont.systemFont(ofSize: 34, weight: .bold)
    if let rounded = title.fontDescriptor.withDesign(.rounded) {
      appearance.largeTitleTextAttributes = [.font: UIFont(descriptor: rounded, size: 0)]
    }
    UINavigationBar.appearance().scrollEdgeAppearance = appearance
  }
}

private struct PebbleRoot: View {
  let store: QuickLogStore
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("nightPalette") private var nightSetting = NightSetting.automatic

  var body: some View {
    TimelineView(.everyMinute) { context in
      let hour = Calendar.current.component(.hour, from: context.date)
      let mode = nightSetting.mode(system: colorScheme, hour: hour)
      let palette = Pebble.palette(for: mode)
      NavigationStack {
        QuickLogView(store: store, now: context.date)
          .background { PebbleBackground().ignoresSafeArea() }
          .toolbarForegroundStyle(palette.textPrimary, for: .navigationBar)
      }
      .fontDesign(.rounded)
      .tint(palette.textPrimary)
      .environment(\.pebbleMode, mode)
      .environment(\.pebblePalette, palette)
      .preferredColorScheme(mode == .night ? .dark : nil)
    }
  }
}

extension NightSetting {
  func mode(system: ColorScheme, hour: Int) -> PebbleMode {
    if self == .on || (self == .automatic && (hour >= 22 || hour < 6)) { return .night }
    return system == .dark ? .dark : .light
  }
}
