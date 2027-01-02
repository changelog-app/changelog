import Core
import SwiftUI

/// One entry in the drawer that logs it. Every way of closing it saves, see `EntryEditSession`.
struct EntryEditSheet: View {
  @Bindable var session: EntryEditSession
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette
  @FocusState private var focus: GrowthFocus?

  private var store: QuickLogStore { session.store }

  var body: some View {
    let issue = session.issue
    LogSheet(
      title: title, store: store, canCancel: false, savesOnClose: true,
      kind: ReportWord(rawValue: session.draft.kind.rawValue)
    ) {
      switch session.draft.kind {
      case .bottle:
        MilkTypeControl(milk: $session.draft.milk)
        amount
        when(issue)
      case .diaper:
        diaperKind
        when(issue)
      case .nursing: nursing(issue)
      case .pump: pump(issue)
      case .growth: growth(issue)
      case .note:
        NoteTextControl(text: $session.draft.note, reason: issue?.reason(at: .note))
        when(issue)
      }
    } actions: {
      VStack(spacing: 8) {
        SheetPrimaryButton(
          title: "Done", id: "entryDone", enabled: true, logs: false, action: close)
        Button(action: delete) {
          Text("Delete")
            .font(Pebble.TypeStyle.logButtonLabel)
            .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetPrimary.height)
            .foregroundStyle(palette.destructiveText)
        }
        .buttonStyle(PebbleButtonStyle())
        .accessibilityIdentifier("entryDelete")
        GrowthTypingBar(draft: session.draft.growth, focus: $focus)
      }
    }
    .onChange(of: issue) {
      // An amount and a typed measurement speak for themselves.
      guard let issue, issue.place != .amount, issue.place != .measurement else { return }
      AccessibilityNotification.Announcement(issue.reason).post()
    }
  }

  private var title: String {
    switch session.draft.kind {
    case .bottle: "Edit bottle"
    case .diaper: "Edit diaper"
    case .nursing: "Edit feed"
    case .pump: "Edit pump"
    case .growth: "Edit measurement"
    case .note: "Edit note"
    }
  }

  private func close() {
    endTyping()
    dismiss()
  }

  private func delete() {
    Task { await session.delete() }
    close()
  }

  private func time(
    _ field: LogTimeStepper.Field, _ date: Binding<Date>, _ issue: EntryDraft.Issue?,
    at place: EntryDraft.Place
  ) -> some View {
    GrowthTimeControl(
      store: store, field: field, reason: issue?.reason(at: place),
      time: Binding {
        .fixed(date.wrappedValue)
      } set: {
        date.wrappedValue = $0.date(at: LogSheetClock.now)
      })
  }

  private func when(_ issue: EntryDraft.Issue?) -> some View {
    time(.when, $session.draft.date, issue, at: .time)
  }

  private var amount: some View {
    AmountControl(amount: $session.draft.amount, fieldID: "entryAmount")
  }

  private var diaperKind: some View {
    LogKindTiles(title: "KIND") {
      ForEach(DiaperKind.allCases, id: \.self) { option in
        LogKindTile(
          title: option.rawValue.capitalized, glyph: QuickLogGlyph.diaper(option).image,
          selected: session.draft.diaper == option
        ) { session.draft.diaper = option }
        .accessibilityIdentifier("diaperKind.\(option.rawValue)")
      }
    }
  }

  @ViewBuilder private func pump(_ issue: EntryDraft.Issue?) -> some View {
    amount
    LogTimeStepper.LogDurationControl(minutes: $session.draft.minutes, clears: true)
    time(.started, $session.draft.date, issue, at: .time)
  }

  private func growth(_ issue: EntryDraft.Issue?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      GrowthEntryFields(draft: $session.draft.growth, focus: $focus)
      if let reason = issue?.reason(at: .growth) { SheetReason(reason).padding(.top, 8) }
      when(issue)
    }
  }
}

extension EntryEditSheet {
  @ViewBuilder private func nursing(_ issue: EntryDraft.Issue?) -> some View {
    time(.started, $session.draft.date, issue, at: .start)
    VStack(alignment: .leading, spacing: 8) {
      LogKindTiles(title: "SIDE") {
        ForEach(Side.allCases, id: \.self) { option in
          LogKindTile(
            title: option.rawValue.capitalized, glyph: QuickLogGlyph.nursing(option).image,
            selected: session.draft.shownSide == option
          ) { session.draft.tapSide(option) }
          .accessibilityIdentifier("nursingSide.\(option.rawValue)")
        }
      }
      if let notice = session.draft.splitNotice {
        SheetReason(notice).accessibilityIdentifier("nursingSplitNotice")
      }
    }
    .onChange(of: session.draft.splitNotice) { _, notice in
      if let notice { AccessibilityNotification.Announcement(notice).post() }
    }
    if let split = session.draft.shownSplit {
      VStack(alignment: .leading, spacing: 4) {
        NursingStretchSection(split: split)
        Button {
          session.draft.chooseSide(.side(.both))
        } label: {
          Text("Remove split, keep both sides")
            .font(Pebble.TypeStyle.pillLabel)
            .foregroundStyle(palette.logButtonGlyph)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("removeNursingSplit")
      }
    }
    VStack(alignment: .leading, spacing: 8) {
      NursingLogMode(past: ended, timer: "Still running", pastFeed: "Ended")
      if let reason = issue?.reason(at: .running) { SheetReason(reason) }
    }
    if !session.draft.isRunning { time(.ended, $session.draft.end, issue, at: .end) }
  }

  private var ended: Binding<Bool> {
    Binding {
      !session.draft.isRunning
    } set: {
      session.draft.setRunning(!$0, now: LogSheetClock.now)
    }
  }
}

extension EntryDraft.Issue {
  fileprivate func reason(at place: EntryDraft.Place) -> String? {
    place == self.place ? reason : nil
  }
}
