import Core
import SwiftUI

extension BirthDetailsQuestion {
  /// `both` in the buttons, or the only one saved.
  private var one: String? { values.birthDate != nil && values.sex != nil ? nil : values.names }

  var title: String { "Include \(values.names ?? "")?" }

  var include: String {
    guard name != nil else {
      return one.map { "Add entries and \($0)" } ?? "Add entries and both details"
    }
    return one.map { "Create with \($0)" } ?? "Create and include both"
  }

  var skip: String {
    guard name != nil else { return "Add entries only" }
    return one.map { "Create without \($0)" } ?? "Create without either"
  }

  /// The log keeps its own details.
  var existing: String? {
    switch (log.birthDate != nil, log.sex != nil) {
    case (true, true):
      """
      This log already has a birth date and sex. It will keep both. This iPhone won’t send its \
      birth date or sex.
      """
    case (true, false): "This log already has a birth date. \(Self.keepsOwn)"
    case (false, true): "This log already has sex recorded. \(Self.keepsOwn)"
    case (false, false): nil
    }
  }

  private static let keepsOwn =
    "This iPhone won’t send either detail. You can change them in Settings."
  static let changedNote = "Something changed, so nothing was sent. Choose again."
}

/// In place of “Create log” until answered.
struct BirthDetailsCreateQuestion: View {
  let flow: CaregiverFlow
  let question: BirthDetailsQuestion
  private typealias Size = Pebble.Size.SettingsGroup

  var body: some View {
    SettingsTray(title: "Create a shared log") {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 8) {
          if question.changed { Text(BirthDetailsQuestion.changedNote) }
          Text(question.title).accessibilityIdentifier("birthDetailsQuestion")
        }
        .font(Pebble.TypeStyle.rowSubtitle)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Size.rowPadding.leading)
        .padding(.vertical, 8)
        ForEach(BirthDetailField.allCases) { BirthDetailRow(field: $0, values: question.values) }
        SettingsFootnote {
          Text(BirthDetailsSettings.sharedNotice).font(Pebble.TypeStyle.rowSubtitle)
        }
        .padding(.vertical, 8)
        answer(question.include, "birthDetailsInclude") {
          await flow.answerDetails(including: true)
        }
        answer(question.skip, "birthDetailsSkip") { await flow.answerDetails(including: false) }
        answer("Cancel", "birthDetailsCancel", accent: false) { flow.cancelProfile() }
      }
    }
  }

  private func answer(
    _ title: String, _ id: String, accent: Bool = true,
    perform: @escaping @MainActor () async -> Void
  ) -> some View {
    BirthDetailsAnswerRow(title: title, accent: accent) { Task { await perform() } }
      .accessibilityIdentifier(id)
  }
}

private struct BirthDetailsAnswerRow: View {
  let title: String
  let accent: Bool
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.SettingsGroup

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(accent ? .body.bold() : Pebble.TypeStyle.rowTitle)
        .foregroundStyle(accent ? palette.logButtonGlyph : palette.textPrimary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Size.rowPadding)
        .frame(maxWidth: .infinity, minHeight: Size.rowMinHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
  }
}

struct BirthDetailsAddQuestion: ViewModifier {
  let flow: CaregiverFlow
  let store: QuickLogStore

  func body(content: Content) -> some View {
    content.sheet(
      isPresented: Binding(
        get: { flow.detailsQuestion.map { $0.name == nil } ?? false },
        set: { if !$0, !flow.busy { flow.detailsQuestion = nil } })
    ) {
      if let question = flow.detailsQuestion {
        BirthDetailsAddSheet(flow: flow, store: store, question: question)
      }
    }
  }
}

private struct BirthDetailsAddSheet: View {
  let flow: CaregiverFlow
  let store: QuickLogStore
  let question: BirthDetailsQuestion
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    LogSheet(title: "Add to the log", store: store, canCancel: true, cancelLabel: "Close") {
      if question.changed { note(BirthDetailsQuestion.changedNote) }
      if let existing = question.existing {
        note(existing).accessibilityIdentifier("birthDetailsQuestion")
      } else {
        note(question.title).accessibilityIdentifier("birthDetailsQuestion")
        VStack(spacing: 0) {
          ForEach(BirthDetailField.allCases) { BirthDetailRow(field: $0, values: question.values) }
        }
        .padding(.horizontal, -Pebble.Size.SettingsGroup.rowPadding.leading)
      }
      note(BirthDetailsSettings.sharedNotice)
    } actions: {
      VStack(spacing: 12) {
        if question.existing == nil {
          SheetChoiceButton(title: question.include, id: "birthDetailsInclude", accent: true) {
            Task { await flow.answerDetails(including: true) }
          }
        }
        SheetChoiceButton(
          title: question.skip, id: "birthDetailsSkip", accent: question.existing != nil
        ) {
          Task { await flow.answerDetails(including: false) }
        }
      }
      .disabled(flow.busy)
    }
    .interactiveDismissDisabled(flow.busy)
  }

  private func note(_ text: String) -> some View {
    Text(text).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}
