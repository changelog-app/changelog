import Core
import SwiftUI

/// A log whose key isn't on this phone: ways to get it, and a new start if no phone has it.
struct WaitingForKey: View {
  let flow: CaregiverFlow
  let log: KeyWait
  var started: Date?
  let scan: () -> Void
  let startNew: () -> Void

  var body: some View {
    SettingsTray(title: "Shared log") {
      ReturnSummary(
        title: SharingTexts.needsKeyTitle, detail: SharingTexts.needsKeyDetail, started: started,
        id: "logReturnNeedsKey")
      KeyNoticeRow(flow: flow, log: log)
      ReturnAction(title: "Scan a code", id: "logReturnScan") { scan() }
      KeyHints(flow: flow, log: log)
      ReturnAction(title: SharingTexts.giveUp, id: "logReturnStartNew") { startNew() }
    }
  }
}

/// Why the last scan, or the new start, didn't work.
struct KeyNoticeRow: View {
  let flow: CaregiverFlow
  let log: KeyWait
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    if let notice = flow.logReturn.notice, notice.log == log.id {
      Label(notice.text, systemImage: "exclamationmark.circle")
        .font(Pebble.TypeStyle.rowTitle.weight(.regular))
        .foregroundStyle(palette.textPrimary)
        .modifier(ReturnRow())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("logReturnRefusal")
    }
  }
}

struct KeyHints: View {
  let flow: CaregiverFlow
  let log: KeyWait
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
      Text(SharingTexts.iCloudKeychain).accessibilityIdentifier("logReturnICloud")
      if let others = flow.otherCaregivers(in: log) {
        Text(SharingTexts.otherCaregivers(others)).accessibilityIdentifier("logReturnOthers")
      }
      Text(SharingTexts.noOtherPhone).accessibilityIdentifier("logReturnNoOther")
    }
    .font(Pebble.TypeStyle.rowSubtitle)
    .foregroundStyle(palette.textSecondary)
    .modifier(ReturnRow())
  }
}

/// Looks for the key while the page is open, and holds the scanner and the question of a new start.
/// They stay open while the rows below them change.
struct KeyWaiting: ViewModifier {
  let flow: CaregiverFlow
  let waits: Bool
  @Binding var scanning: KeyWait?
  @Binding var question: CaregiverFlow.GiveUp?
  /// Create is open.
  let started: () -> Void
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .task(id: waits && scenePhase == .active && scanning == nil) {
        guard waits, scenePhase == .active, scanning == nil else { return }
        while !Task.isCancelled {
          // What a found key starts goes on without this page.
          await Task { await flow.lookForKey() }.value
          try? await Task.sleep(for: .seconds(5))
        }
      }
      .sheet(item: $scanning) { log in
        CaregiverScanner(purpose: .key) { text in Task { await flow.scan(text, for: log) } }
      }
      .alert(
        "\(SharingTexts.giveUp)?",
        isPresented: Binding(
          get: { question.map { flow.isWaiting($0.log) } ?? false },
          set: { if !$0 { question = nil } }),
        presenting: question
      ) { item in
        Button(item.owns ? "End the old log" : "Leave the old log", role: .destructive) {
          Task {
            switch await flow.giveUp(item) {
            case .done: started()
            case .asks(let next): question = next
            case .stopped: break
            }
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { item in
        Text(item.owns ? SharingTexts.giveUpOwner : SharingTexts.giveUpPartner)
      }
      .onChange(of: flow.currentUser) { (scanning, question) = (nil, nil) }
  }
}

struct ReturnSummary: View {
  let title: String
  let detail: String
  var started: Date?
  var id = "logReturnSummary"
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(Pebble.TypeStyle.rowTitle).foregroundStyle(palette.textPrimary)
      Group {
        if let started { Text(started.startedText) }
        Text(detail)
      }
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
    }
    .modifier(ReturnRow())
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
  }
}

struct ReturnAction: View {
  let title: String
  let id: String
  var started: Date?
  let perform: @MainActor () async -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button {
      Task { await perform() }
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(Pebble.TypeStyle.rowTitle).foregroundStyle(palette.timer)
        if let started {
          Text(started.startedText)
            .font(Pebble.TypeStyle.rowSubtitle)
            .foregroundStyle(palette.textSecondary)
        }
      }
      .modifier(ReturnRow())
      .contentShape(Rectangle())
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityIdentifier(id)
  }
}

struct ReturnRow: ViewModifier {
  func body(content: Content) -> some View {
    content
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .padding(Pebble.Size.SettingsGroup.rowPadding)
      .frame(
        maxWidth: .infinity, minHeight: Pebble.Size.SettingsGroup.rowMinHeight, alignment: .leading)
  }
}

extension Date {
  fileprivate var startedText: String {
    "Started \(formatted(date: .long, time: .omitted))"
  }
}
