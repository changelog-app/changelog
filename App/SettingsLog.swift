import SwiftUI

/// Log from + on Settings. Outside the page: a link that starts Settings again leaves the drawer and its input alone.
struct SettingsLog: ViewModifier {
  let store: QuickLogStore
  let routing: MainScreenRouting
  let note: NoteDraft
  @State private var sheet: QuickLogSheet?

  func body(content: Content) -> some View {
    content
      .onChange(of: routing.addRequests[.settings]) { sheet = .picker }
      .onChange(of: sheet != nil) { routing.settingsLogOpen = $1 }
      .onChange(of: store.eraseGeneration) { sheet = nil }
      .routedLogSheet(item: $sheet, content: sheetContent)
  }

  @ViewBuilder private func sheetContent(_ route: QuickLogSheet) -> some View {
    switch route {
    case .picker: LogPicker(store: store) { sheet = .log($0, over: sheet, in: store) }
    case .log(let draft): LogDestination(store: store, draft: draft, note: note)
    case .edit, .estimateDetails: EmptyView()
    }
  }
}
