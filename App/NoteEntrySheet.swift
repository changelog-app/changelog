import Core
import SwiftUI

/// Writes a new note. What wasn't added yet stays in the draft when the drawer closes.
struct NoteEntrySheet: View {
  let store: QuickLogStore
  @Bindable var draft: NoteDraft
  @Bindable var drawer: LogDrawerDraft
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    LogSheet(title: "Note", store: store, canCancel: true, kind: .note) {
      NoteTextControl(
        text: $draft.text, reason: draft.isEmpty ? nil : EntryDraft.noteIssue(draft.text))
      GrowthTimeControl(store: store, time: $drawer.day)
    } actions: {
      SheetPrimaryButton(
        title: "Add note", id: "entrySave",
        enabled: store.phase == .ready && EntryDraft.noteIssue(draft.text) == nil
      ) {
        endTyping()
        Task {
          if await draft.add(to: store, at: drawer.day.date(at: LogSheetClock.now)) { dismiss() }
        }
      }
    }
  }
}

struct NoteTextControl: View {
  @Binding var text: String
  let reason: String?
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SheetSectionLabel("TEXT")
      TextField("Write a note", text: $text, axis: .vertical)
        .lineLimit(3...10)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetRow.minHeight, alignment: .leading)
        .pebbleRecessed(radius: Pebble.Radius.strip)
        .accessibilityLabel("Note")
        .accessibilityIdentifier("noteText")
      let count = text.trimmingCharacters(in: .whitespacesAndNewlines).count
      Text("\(count) of \(NoteText.maxLength) characters")
        .font(.footnote)
        .foregroundStyle(palette.textSecondary)
      if let reason { SheetReason(reason) }
    }
  }
}
