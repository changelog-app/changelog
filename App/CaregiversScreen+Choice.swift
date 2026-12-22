import Core
import SwiftUI

extension CaregiversScreen {
  func historyTray(summary: JoinSummary?, saved: JoinChoice? = nil) -> some View {
    let title = summary.map { Self.historyTitle($0) } ?? "Entries on this iPhone"
    return VStack(alignment: .leading, spacing: Size.headerGap) {
      Text(title)
        .textCase(.uppercase)
        .font(Pebble.TypeStyle.sectionHeader)
        .tracking(Pebble.TypeStyle.sectionHeaderTracking)
        .foregroundStyle(palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, Size.headerLeading)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(title)
        .accessibilityIdentifier("caregiverSummary")
      VStack(spacing: 0) {
        if let saved {
          SettingsRow(title: "\(saved.title)", symbol: saved.symbol, subtitle: saved.subtitle) {}
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(saved.title)
            .accessibilityValue(saved.subtitle)
            .accessibilityIdentifier("caregiverResumeChoice")
        } else {
          historyButton(.add)
        }
        Rectangle().fill(palette.separator)
          .frame(height: Pebble.Size.separator)
          .padding(.leading, Size.separatorInset)
          .accessibilityHidden(true)
        if let saved {
          settingsButton("Continue", symbol: "arrow.right") { Task { await flow.choose(saved) } }
            .accessibilityIdentifier("caregiverResume")
        } else {
          historyButton(.archive)
        }
      }
      .pebbleRaised(radius: Size.radius)
    }
  }

  private func historyButton(_ choice: JoinChoice) -> some View {
    Button {
      Task { await flow.choose(choice) }
    } label: {
      SettingsRow(title: "\(choice.title)", symbol: choice.symbol, subtitle: choice.subtitle) {
        SettingsChevron()
      }
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityLabel(choice.title)
    .accessibilityValue(choice.subtitle)
    .accessibilityIdentifier(choice == .add ? "caregiverAdd" : "caregiverArchive")
  }

  private static func historyTitle(_ summary: JoinSummary) -> String {
    let journal = SyncPolicy.realDataEnabled ? "" : "practice "
    guard let first = summary.firstDay, let last = summary.lastDay else {
      return "No \(journal)entries"
    }
    let style = Date.FormatStyle().month(.abbreviated).day()
    let dateStyle =
      Calendar.current.isDate(first, equalTo: last, toGranularity: .year) ? style : style.year()
    let range =
      first == last
      ? first.formatted(dateStyle)
      : "\(first.formatted(dateStyle)) to \(last.formatted(dateStyle))"
    let entries = summary.count == 1 ? "entry" : "entries"
    return "\(summary.count) \(journal)\(entries) · \(range)"
  }
}

extension JoinChoice {
  fileprivate var title: String { self == .add ? "Add to the log" : "Archive on this iPhone" }
  fileprivate var symbol: String { self == .add ? "plus" : "archivebox" }

  fileprivate var subtitle: String {
    switch self {
    case .add:
      SyncPolicy.realDataEnabled
        ? "Share these entries with your partner."
        : "Keep samples in your practice timeline. Earlier samples stay local."
    case .archive:
      "Keep for export only. These won’t appear in the timeline."
    }
  }
}
