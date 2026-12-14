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
      QuickLogView(store: store)
        .safeAreaInset(edge: .bottom) {
          let version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String
          let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
          if let version, let build {
            Text("Version \(version) (\(build))")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .padding()
          }
        }
    }
  }
}
