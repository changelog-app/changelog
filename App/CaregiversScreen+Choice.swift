import Core
import SwiftUI

extension CaregiversScreen {
  func historyTray(summary: JoinSummary?, saved: JoinChoice? = nil) -> some View {
    let title = summary?.historyTitle() ?? "Entries on this iPhone"
    let others = summary?.includesOthers == true
    return VStack(alignment: .leading, spacing: Size.headerGap) {
      SettingsHeading(title: "\(title)")
        .accessibilityLabel(title)
        .accessibilityIdentifier("caregiverSummary")
      VStack(spacing: 0) {
        if let saved {
          let subtitle = saved.subtitle(includesOthers: others)
          SettingsRow(title: "\(saved.title)", symbol: saved.symbol, subtitle: subtitle) {}
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(saved.title)
            .accessibilityValue(subtitle)
            .accessibilityIdentifier("caregiverResumeChoice")
        } else {
          historyButton(.add, includesOthers: others)
        }
        if let saved {
          settingsButton("Continue", symbol: "arrow.right") { Task { await flow.choose(saved) } }
            .accessibilityIdentifier("caregiverResume")
        } else {
          historyButton(.archive, includesOthers: others)
        }
      }
    }
  }

  private func historyButton(_ choice: JoinChoice, includesOthers: Bool) -> some View {
    let subtitle = choice.subtitle(includesOthers: includesOthers)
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

  func subtitle(includesOthers: Bool) -> String {
    switch self {
    case .add where includesOthers:
      """
      Share with your partner, including entries and notes other people logged in an earlier \
      shared log. Entries you already removed stay on this iPhone.
      """
    case .add:
      "Share with your partner. Entries you already removed stay on this iPhone."
    case .archive:
      "Keep for export only. These won’t appear in the timeline."
    }
  }
}
