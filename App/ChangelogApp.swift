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
          .background {
            PebbleBackground()
            NavigationTitleStyle(color: UIColor(palette.textPrimary))
              .frame(width: 0, height: 0)
              .accessibilityHidden(true)
          }
      }
      .fontDesign(.rounded)
      .tint(palette.textPrimary)
      .environment(\.pebbleMode, mode)
      .environment(\.pebblePalette, palette)
      .preferredColorScheme(mode == .night ? .dark : nil)
    }
  }
}

private struct NavigationTitleStyle: UIViewControllerRepresentable {
  let color: UIColor

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.titleColor = color
    controller.apply()
  }

  final class Controller: UIViewController {
    var titleColor = UIColor.label

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      apply()
    }

    func apply() {
      guard let item = navigationController?.topViewController?.navigationItem else { return }
      let appearance = UINavigationBarAppearance()
      appearance.configureWithTransparentBackground()
      let title = UIFont.systemFont(ofSize: 34, weight: .bold)
      let descriptor = title.fontDescriptor.withDesign(.rounded) ?? title.fontDescriptor
      appearance.largeTitleTextAttributes = [
        .font: UIFont(descriptor: descriptor, size: 0), .foregroundColor: titleColor,
      ]
      appearance.titleTextAttributes = [.foregroundColor: titleColor]
      item.scrollEdgeAppearance = appearance
      item.standardAppearance = appearance
    }
  }
}

extension NightSetting {
  func mode(system: ColorScheme, hour: Int) -> PebbleMode {
    if self == .on || (self == .automatic && (hour >= 22 || hour < 6)) { return .night }
    return system == .dark ? .dark : .light
  }
}
