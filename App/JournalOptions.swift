import SwiftUI
import UniformTypeIdentifiers

struct JournalOptions: ViewModifier {
  let store: QuickLogStore
  @Environment(\.scenePhase) private var scenePhase
  @State private var choosingCSV = false
  @State private var sheet: Sheet?

  private enum Sheet: Identifiable {
    case backup
    case huckleberry(HuckleberrySource)

    var id: String {
      switch self {
      case .backup: "backup"
      case .huckleberry: "huckleberry"
      }
    }
  }

  func body(content: Content) -> some View {
    content
      .toolbar {
        if scenePhase == .active {
          ToolbarItem(placement: .topBarLeading) {
            Menu {
              Button("Journal backup", systemImage: "externaldrive") { sheet = .backup }
                .accessibilityIdentifier("backupSettings")
              if !store.syncEnabled {
                Button(
                  "Import from Huckleberry", systemImage: "square.and.arrow.down", action: choose
                )
                .accessibilityIdentifier("huckleberryImport")
              }
            } label: {
              Label("Journal options", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("journalMenu")
          }
        }
      }
      .fileImporter(isPresented: $choosingCSV, allowedContentTypes: [.commaSeparatedText]) {
        switch $0 {
        case .success(let url): sheet = .huckleberry(.file(url))
        case .failure(let error):
          if (error as? CocoaError)?.code != .userCancelled { sheet = .huckleberry(.unreadable) }
        }
      }
      .sheet(item: $sheet) { sheet in
        switch sheet {
        case .backup: BackupView(store: store)
        case .huckleberry(let source): HuckleberryImportSheet(store: store, source: source)
        }
      }
  }

  private func choose() {
    #if DEBUG && targetEnvironment(simulator)
      if let fixture = QAHooks.importFixture {
        sheet = .huckleberry(.fixture(fixture))
        return
      }
    #endif
    choosingCSV = true
  }
}
