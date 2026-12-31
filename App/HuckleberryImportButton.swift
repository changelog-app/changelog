import SwiftUI
import UniformTypeIdentifiers

struct HuckleberryImportButton: View {
  let store: QuickLogStore
  var imported: (() -> Void)?
  @State private var choosingCSV = false
  @State private var sheet: Selection?

  private struct Selection: Identifiable {
    let id = UUID()
    let source: HuckleberrySource
  }

  var body: some View {
    Button(action: choose) {
      SettingsRow(title: "Import from Huckleberry", symbol: "square.and.arrow.down") {
        SettingsChevron()
      }
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityLabel("Import from Huckleberry")
    .accessibilityIdentifier("huckleberryImport")
    .fileImporter(isPresented: $choosingCSV, allowedContentTypes: [.commaSeparatedText]) {
      switch $0 {
      case .success(let url): sheet = Selection(source: .file(url))
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          sheet = Selection(source: .unreadable)
        }
      }
    }
    .sheet(item: $sheet) { sheet in
      HuckleberryImportSheet(store: store, source: sheet.source, imported: imported)
    }
  }

  private func choose() {
    #if DEBUG && targetEnvironment(simulator)
      if let fixture = QAHooks.importFixture {
        sheet = Selection(source: .fixture(fixture))
        return
      }
    #endif
    choosingCSV = true
  }
}
