#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  extension QAWidgetFaces {
    var quickLogSlots: [QuickLogWidgetLayout.Slot] {
      let slots = UserDefaults.standard.string(forKey: "qaQuickLogSlots") ?? ""
      return slots.split(separator: ",").compactMap {
        QuickLogWidgetLayout.Slot(rawValue: String($0))
      }
    }
  }

  /// Split at a row boundary so each capture fits on screen at native widget size.
  struct QAQuickLogBoard: View {
    typealias Slot = QuickLogWidgetLayout.Slot
    let now: Date
    let light: Bool
    let page: String

    private let pair: [Slot] = [.action(.bottle), .action(.wet), .off, .off]
    private let four: [Slot] = [
      .action(.bottle), .action(.wet), .action(.dirty), .action(.nursing), .off,
    ]

    private var palette: PebblePalette { light ? .light : .dark }

    var body: some View {
      let idle = SyntheticWidget.idle.snapshot(now: now)
      let taps = QuickLogConfirmation(bottle: 1, wet: 2, dirty: 1, expiry: now + 60)
      VStack(spacing: 12) {
        if page == "configured" {
          HStack(spacing: 22) {
            panel("Small · Two", "small-two", .systemSmall, idle, pair)
            panel(
              "Small · Stop replaces Pump", "stop", .systemSmall,
              SyntheticWidget.running.snapshot(now: now),
              [.action(.bottle), .action(.wet), .action(.dirty), .action(.pump)],
              confirmation: taps)
          }
          panel(
            "Medium · Two", "medium-two", .systemMedium, idle,
            [.action(.bottle), .action(.nursing), .off, .off, .off])
          panel("Medium · Four", "medium-four", .systemMedium, idle, four)
        } else {
          panel(
            "Medium · Four after repeat taps", "repeat", .systemMedium, repeatedBottle, four,
            confirmation: QuickLogConfirmation(bottle: 2, wet: 1, dirty: 2, expiry: now + 60))
          HStack(spacing: 22) {
            panel("Redacted", "redacted", .systemSmall, idle, pair, confirmation: taps)
              .redacted(reason: .privacy)
            panel(
              "StandBy", "standby", .systemSmall, idle, pair, confirmation: taps, standby: true)
          }
        }
      }
      .padding(10)
      .fixedSize()
      .background(palette.surfaceRecessed)
      .environment(\.dynamicTypeSize, .large)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("quick-log-board-\(page)")
    }

    private var repeatedBottle: WidgetSnapshot {
      let events = [125, 0].map { minutes in
        CareEvent(
          date: now - Double(minutes * 60),
          kind: .bottle(amount: Volume(value: 120, unit: .milliliters)))
      }
      return WidgetSnapshot(summary: Summary(events: events), generatedAt: now)
    }

    private func panel(
      _ title: String, _ id: String, _ family: WidgetFamily, _ snapshot: WidgetSnapshot,
      _ slots: [Slot], confirmation: QuickLogConfirmation? = nil, standby: Bool = false
    ) -> some View {
      let (frame, margins) = QAWidgetReference().home(family)
      let face = PebblePalette.widget(
        light ? .light : .dark, family: family, mode: .fullColor, showsBackground: !standby)
      return VStack(alignment: .leading, spacing: 6) {
        Text(title)
          .font(.caption.weight(.semibold))
          .fontDesign(.rounded)
          .foregroundStyle(palette.textPrimary)
        QuickLogFace(
          content: .ready(snapshot), now: now, family: family, palette: face,
          slots: slots, standby: standby, confirmation: confirmation
        )
        .padding(margins)
        .frame(width: frame.width, height: frame.height)
        .background(
          standby ? Color.clear : face.surfaceRaised, in: RoundedRectangle(cornerRadius: 26)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-log-panel-\(id)")
      }
    }
  }
#endif
