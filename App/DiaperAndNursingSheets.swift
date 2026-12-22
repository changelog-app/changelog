import Core
import SwiftUI

struct SheetPrimaryButton: View {
  let title: String
  let id: String
  let enabled: Bool
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button(action: action) {
      Text(title).font(Pebble.TypeStyle.logButtonLabel)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetPrimary.height)
        .foregroundStyle(palette.stopLabel)
    }
    .buttonStyle(PebbleButtonStyle(stop: true))
    .disabled(!enabled)
    .opacity(enabled ? 1 : Pebble.Size.SheetPrimary.disabledOpacity)
    .accessibilityIdentifier(id)
  }
}

struct DiaperEntrySheet: View {
  let store: QuickLogStore
  @Environment(\.dismiss) private var dismiss
  @State private var kind: DiaperKind = .wet
  @State private var selection = LogTimeSelection.now

  var body: some View {
    LogSheet(title: "Diaper", store: store, canCancel: true) {
      LogKindTiles(title: "KIND") {
        ForEach(DiaperKind.allCases, id: \.self) { option in
          LogKindTile(
            title: option.rawValue.capitalized, glyph: glyph(for: option), selected: kind == option
          ) { kind = option }
        }
      }
      LogTimeStepper(field: .when, selection: $selection)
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

  private func glyph(for kind: DiaperKind) -> String {
    switch kind {
    case .wet: "glyph-wet"
    case .dirty: "glyph-dirty"
    case .mixed: "glyph-diaper"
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

  var body: some View {
    LogSheet(title: "Nursing", store: store, canCancel: true) {
      SessionLogMode(past: $past, pastTitle: "Past feed")
      LogKindTiles(title: "SIDE") {
        ForEach(Side.allCases, id: \.self) { option in
          LogKindTile(
            title: option.rawValue.capitalized,
            glyph: option == .right ? "glyph-nurseR" : "glyph-nurse",
            selected: side == option
          ) { side = side == option ? nil : option }
        }
      }
      if past {
        LogTimeStepper.LogDurationControl(minutes: $minutes)
        LogTimeStepper(field: .ended, selection: $endTime, duration: minutes, issue: timeIssue)
      } else {
        LogTimeStepper(field: .started, selection: $startTime, issue: timeIssue)
      }
    } actions: {
      TimelineView(.everyMinute) { _ in
        let now = LogSheetClock.now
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

struct SessionLogMode: View {
  @Binding var past: Bool
  let pastTitle: String
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    layout {
      segment("Start timer", isPast: false)
      segment(pastTitle, isPast: true)
    }
    .padding(4)
    .pebbleRecessed(radius: 26)
  }

  private func segment(_ title: String, isPast: Bool) -> some View {
    Button {
      past = isPast
    } label: {
      Text(title)
        .font(Pebble.TypeStyle.pillLabel)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(past == isPast ? palette.textPrimary : palette.textSecondary)
    .background {
      if past == isPast { Color.clear.pebbleRaised(radius: 22) }
    }
    .accessibilityAddTraits(past == isPast ? .isSelected : [])
  }
}

private struct LogKindTiles<Content: View>: View {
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
    }
  }
}

private struct LogKindTile: View {
  let title: String
  let glyph: String
  let selected: Bool
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.LogKindTile

  var body: some View {
    Button(action: action) {
      VStack(spacing: 8) {
        Image(glyph).resizable().scaledToFit()
          .frame(width: Size.glyph, height: Size.glyph)
          .foregroundStyle(palette.logButtonGlyph)
          .accessibilityHidden(true)
        Text(title).font(.headline).multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, minHeight: Size.height)
      .contentShape(RoundedRectangle(cornerRadius: Size.radius))
    }
    .buttonStyle(PebbleButtonStyle(radius: Size.radius))
    .overlay {
      if selected {
        RoundedRectangle(cornerRadius: Size.radius).strokeBorder(palette.chipGlyph, lineWidth: 1.5)
          .allowsHitTesting(false)
      }
    }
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
