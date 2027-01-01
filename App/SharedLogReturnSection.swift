import Core
import SwiftUI

/// The offer to use a shared log on this phone, or what became of it. Same on Account and Caregivers.
struct SharedLogReturnSection: View {
  let flow: CaregiverFlow
  /// The old log is given up, and Create is open.
  var startedNew: () -> Void = {}
  @Environment(\.pebblePalette) private var palette
  @State private var scanning: KeyWait?
  @State private var question: CaregiverFlow.GiveUp?
  private typealias Size = Pebble.Size.SettingsGroup

  var body: some View {
    VStack(spacing: 0) { content }
      .modifier(
        KeyWaiting(
          flow: flow, waits: waits, scanning: $scanning, question: $question, started: startedNew))
  }

  @ViewBuilder private var content: some View {
    switch flow.logReturn.phase {
    case .loading:
      HStack(spacing: Pebble.Size.BusyRow.gap) {
        ProgressView().accessibilityHidden(true)
        Text("Loading your shared log…")
          .font(Pebble.TypeStyle.rowTitle.weight(.regular))
          .foregroundStyle(palette.textPrimary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, Size.rowPadding.leading)
      .frame(minHeight: Pebble.Size.BusyRow.minHeight)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("logReturnLoading")
    case .paused where flow.logReturn.problem == .keyMissing:
      if let log = flow.logReturn.waiting { needsKey(log) }
    case .paused where flow.logReturn.problem == .keyNotReadable:
      keysUnreadable
    case .paused where flow.logReturn.problem == .needsUpdate:
      SettingsTray(title: "Shared log") {
        Text(CaregiverFlow.updateMessage)
          .font(Pebble.TypeStyle.rowTitle.weight(.regular))
          .foregroundStyle(palette.textPrimary)
          .modifier(ReturnRow())
          .accessibilityIdentifier("logReturnNeedsUpdate")
        ReturnAction(title: "Continue", id: "logReturnContinue") { await flow.continueReturn() }
      }
    case .paused:
      SettingsTray(title: "Shared log") {
        ReturnSummary(
          title: "Loading paused",
          detail: flow.logReturn.accepted
            ? "Your entries are safe on this iPhone. Loading will continue when you’re back online."
            : "Your entries are safe on this iPhone. Try again when you’re back online.")
        ReturnAction(title: "Continue", id: "logReturnContinue") { await flow.continueReturn() }
      }
    case nil:
      VStack(alignment: .leading, spacing: Size.sectionGap) { offers(flow.offeredLogs) }
        .disabled(flow.busy)
    }
  }

  @ViewBuilder private func offers(_ logs: [AccountLog]) -> some View {
    let usable = logs.filter(\.hasKey)
    if logs.count == 1, let log = usable.first {
      SettingsTray(title: "Shared log") {
        ReturnSummary(
          title: "Your log is on the server. Use it on this phone?",
          detail: "New entries on this iPhone will sync with the shared log.")
        useButton(log)
      }
    } else if !usable.isEmpty {
      SettingsTray(title: "Shared logs") {
        ReturnSummary(
          title: "Which log do you want on this phone?",
          detail: "New entries on this iPhone will sync with the log you choose.")
        ForEach(usable) { log in
          ReturnAction(title: log.returnTitle, id: "logReturnChoice", started: log.startedAt) {
            await flow.useLog(log)
          }
        }
      }
    }
    ForEach(logs.filter { $0.key == .missing }) { log in
      if let wait = flow.keyWait(for: log) {
        needsKey(wait, started: logs.count > 1 ? log.startedAt : nil)
      }
    }
    if logs.contains(where: { $0.key == .unreadable }) { keysUnreadable }
  }

  private func needsKey(_ log: KeyWait, started: Date? = nil) -> some View {
    WaitingForKey(flow: flow, log: log, started: started) {
      scanning = log
    } startNew: {
      Task { question = await flow.askGiveUp(log) }
    }
  }

  /// Before the first unlock, for example. Nobody knows yet whether the key is here.
  private var keysUnreadable: some View {
    SettingsTray(title: "Shared log") {
      ReturnSummary(
        title: SharingTexts.keyUnreadableTitle, detail: SharingTexts.keyUnreadableDetail,
        id: "logReturnKeysUnreadable")
    }
  }

  private var waits: Bool {
    switch flow.logReturn.phase {
    case .loading: false
    case .paused: flow.waitsForKey
    case nil: flow.offeredLogs.contains { !$0.hasKey }
    }
  }

  private func useButton(_ log: AccountLog) -> some View {
    Button {
      Task { await flow.useLog(log) }
    } label: {
      Text("Use this log")
        .font(Pebble.TypeStyle.rowTitle)
        .foregroundStyle(palette.timer)
        .multilineTextAlignment(.center)
        .padding(Size.rowPadding)
        .frame(maxWidth: .infinity, minHeight: Size.rowMinHeight)
        .background { palette.chipFill.padding(.horizontal, -Pebble.Spacing.screenMargin) }
        .contentShape(Rectangle().inset(by: -Pebble.Spacing.screenMargin))
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityIdentifier("logReturnUse")
  }
}

extension AccountLog {
  var returnTitle: String {
    others.isEmpty ? "Your log" : "Use the log with \(others.formatted(.list(type: .and)))"
  }
}

/// Speaks each step once, also with two pages on screen. A page that opens later stays quiet.
struct LogReturnAnnouncement: ViewModifier {
  let flow: CaregiverFlow?
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content.onChange(of: flow?.logReturn.event) { _, event in
      guard scenePhase == .active, let event, flow?.speaks(event) == true else { return }
      AccessibilityNotification.Announcement(event.message).post()
    }
  }
}
