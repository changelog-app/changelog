import Core
import SwiftUI

extension CaregiversScreen {
  func historyTray(summary: JoinSummary) -> some View {
    let title = summary.historyTitle()
    let empty = summary.count == 0
    return VStack(alignment: .leading, spacing: Size.headerGap) {
      SettingsHeading(title: "\(title)")
        .accessibilityLabel(title)
        .accessibilityIdentifier("caregiverSummary")
      VStack(spacing: 0) {
        historyButton(.add, empty: empty)
        historyButton(.archive, empty: empty)
      }
    }
  }

  private func historyButton(_ choice: JoinChoice, empty: Bool) -> some View {
    let subtitle = choice.subtitle(empty: empty)
    return Button {
      Task { await flow.choose(choice) }
    } label: {
      SettingsRow(title: "\(choice.title)", symbol: choice.symbol, subtitle: subtitle) {
        SettingsChevron()
      }
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityLabel(choice.title)
    .accessibilityValue(subtitle)
    .accessibilityIdentifier(choice == .add ? "caregiverAdd" : "caregiverArchive")
  }
}

extension JoinChoice {
  fileprivate var title: String { self == .add ? "Add to the log" : "Archive on this iPhone" }
  fileprivate var symbol: String { self == .add ? "plus" : "archivebox" }

  fileprivate func subtitle(empty: Bool) -> String {
    switch self {
    case .add where empty:
      "Share with your partner. Entries you already removed stay on this iPhone."
    case .add:
      """
      Share with your partner. This may include entries and notes from earlier shared logs. \
      Entries you already removed stay on this iPhone.
      """
    case .archive:
      "Keep for export only. These won’t appear in the timeline."
    }
  }
}
