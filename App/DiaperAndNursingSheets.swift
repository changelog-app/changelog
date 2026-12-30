import Core
import SwiftUI

struct SheetPrimaryButton: View {
  let title: String
  let id: String
  let enabled: Bool
  var insetsLabel = false
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button(action: action) {
      label
        .font(Pebble.TypeStyle.logButtonLabel)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetPrimary.height)
        .foregroundStyle(palette.stopLabel)
    }
    .buttonStyle(PebbleButtonStyle(stop: true))
    .disabled(!enabled)
    .opacity(enabled ? 1 : Pebble.Size.SheetPrimary.disabledOpacity)
    .accessibilityIdentifier(id)
  }

  @ViewBuilder private var label: some View {
    if insetsLabel {
      Text(title)
        .multilineTextAlignment(.center)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        .padding(.vertical, 8)
    } else {
      Text(title)
    }
  }
}

struct DiaperEntrySheet: View {
  let store: QuickLogStore
  @Environment(\.dismiss) private var dismiss
  @State private var kind: DiaperKind = .preselected
  @State private var selection = LogTimeSelection.now

  var body: some View {
    LogSheet(title: "Diaper", store: store, canCancel: true) {
      LogKindTiles(title: "KIND") {
        ForEach(DiaperKind.allCases, id: \.self) { option in
          LogKindTile(
            title: option.rawValue.capitalized, glyph: QuickLogGlyph.diaper(option).image,
            selected: kind == option
          ) { kind = option }
          .accessibilityIdentifier("diaperKind.\(option.rawValue)")
        }
      }
      LogTimeStepper(store: store, field: .when, selection: $selection)
    } actions: {
      SheetPrimaryButton(
        title: "Log diaper", id: "saveDiaper", enabled: store.phase == .ready
      ) {
        let event = CareEvent(date: selection.date(at: LogSheetClock.now), kind: .diaper(kind))
        Task {
          if await store.save(event) || store.failures.contains(where: { $0.id == event.id }) {
            dismiss()
          }
        }
      }
    }
  }
}

struct NursingEntrySheet: View {
  let store: QuickLogStore
  @Environment(\.dismiss) private var dismiss
  @State private var past = false
  @State private var side: Side?
  @State private var minutes: Int? = 10
  @State private var startTime = LogTimeSelection.now
  @State private var endTime = LogTimeSelection.now

  init(store: QuickLogStore) {
    self.store = store
    _side = State(initialValue: store.summary?.nextNursingSide)
  }

  var body: some View {
    LogSheet(title: "Nursing", store: store, canCancel: true) {
      NursingLogMode(past: $past)
      LogKindTiles(title: "SIDE") {
        ForEach(Side.allCases, id: \.self) { option in
          LogKindTile(
            title: option.rawValue.capitalized,
            glyph: QuickLogGlyph.nursing(option).image,
            selected: side == option
          ) { side = side == option ? nil : option }
          .accessibilityIdentifier("nursingSide.\(option.rawValue)")
        }
      }
      if past {
        LogTimeStepper.LogDurationControl(minutes: $minutes)
        LogTimeStepper(
          store: store, field: .ended, selection: $endTime, duration: minutes, issue: timeIssue)
      } else {
        LogTimeStepper(store: store, field: .started, selection: $startTime, issue: timeIssue)
      }
    } actions: {
      TimelineView(.everyMinute) { _ in
        let now = LogSheetClock.shown(store)
        SheetPrimaryButton(
          title: past ? "Log feed" : "Start nursing", id: past ? "saveFeed" : "startNursing",
          enabled: store.phase == .ready && timeIssue(date(at: now), now, nil) == nil
        ) { submit() }
      }
    }
  }

  private var duration: TimeInterval { TimeInterval((minutes ?? 10) * 60) }

  private func date(at now: Date) -> Date { (past ? endTime : startTime).date(at: now) }

  private func timeIssue(_ date: Date, _ now: Date, _ through: Date?) -> String? {
    let entry: Entry =
      past
      ? .nursing(start: date.addingTimeInterval(-duration), end: date, side: side)
      : .nursing(start: date, end: nil, side: side)
    return store.logSessionIssue(for: entry, through: through, now: now)?.logSheetMessage
  }

  private func submit() {
    let now = LogSheetClock.now
    let date = date(at: now)
    guard timeIssue(date, now, nil) == nil else { return }
    if past {
      let duration = duration
      let side = side
      Task {
        let saved = await store.savePastFeed(side: side, duration: duration, endingAt: date)
        if saved || store.hasPendingPastFeed { dismiss() }
      }
    } else {
      let event = CareEvent(date: date, kind: .nursingStart(side: side))
      Task {
        if await store.save(event) || store.failures.contains(where: { $0.id == event.id }) {
          dismiss()
        }
      }
    }
  }
}

struct NursingLogMode: View {
  @Binding var past: Bool
  var timer = "Start timer"
  var pastFeed = "Past feed"
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    layout {
      segment(timer, isPast: false)
      segment(pastFeed, isPast: true)
    }
    .pebbleRecessed(radius: Pebble.Radius.strip)
  }

  private func segment(_ title: String, isPast: Bool) -> some View {
    Button {
      past = isPast
    } label: {
      SheetChoiceLabel(title: title, selected: past == isPast)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background { SheetSelection(selected: past == isPast) }
    .accessibilityAddTraits(past == isPast ? .isSelected : [])
    .accessibilityIdentifier(isPast ? "nursingPast" : "nursingTimer")
  }
}

struct LogKindTiles<Content: View>: View {
  let title: String
  @ViewBuilder let content: () -> Content
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.Size.LogKindTile

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SheetSectionLabel(title)
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(spacing: Size.gap)) : AnyLayout(HStackLayout(spacing: Size.gap))
      layout { content() }
        .pebbleRecessed(radius: Pebble.Radius.strip)
    }
  }
}

struct LogKindTile: View {
  let title: String
  let glyph: Image
  let selected: Bool
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.LogKindTile

  var body: some View {
    Button(action: action) {
      VStack(spacing: 12) {
        glyph.resizable().scaledToFit()
          .frame(width: Size.glyph, height: Size.glyph)
          .foregroundStyle(palette.logButtonGlyph)
          .accessibilityHidden(true)
        SheetChoiceLabel(title: title, selected: selected)
      }
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, minHeight: Size.height)
      .background { SheetSelection(selected: selected) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

extension SessionTimeValidation {
  @MainActor
  var logSheetMessage: String {
    guard error == .overlapsNursing || error == .overlapsPump else {
      return QuickLogStore.message(for: error)
    }
    let kind = error == .overlapsNursing ? "feed" : "pump"
    guard let conflictingEnd else { return "A \(kind) is already running." }
    let clock = conflictingEnd.formatted(date: .omitted, time: .shortened)
    return "Earlier overlaps the \(kind) that ended \(clock)."
  }
}
