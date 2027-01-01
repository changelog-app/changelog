import Core
import SwiftUI

/// The offer to use a shared log on this phone, or what became of it. Same on Account and Caregivers.
struct SharedLogReturnSection: View {
  let flow: CaregiverFlow
  @Environment(\.pebblePalette) private var palette
  @State private var scanner = false
  private typealias Size = Pebble.Size.SettingsGroup

  var body: some View {
    VStack(spacing: 0) { content }
      .sheet(isPresented: $scanner) {
        CaregiverScanner { value in Task { await flow.scan(value) } }
      }
  }

  @ViewBuilder private var content: some View {
    let logs = flow.offeredLogs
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
      needsKey
    case .paused where flow.logReturn.problem == .needsUpdate:
      SettingsTray(title: "Shared log") {
        Text(CaregiverFlow.updateMessage)
          .font(Pebble.TypeStyle.rowTitle.weight(.regular))
          .foregroundStyle(palette.textPrimary)
          .modifier(ReturnRow())
          .accessibilityIdentifier("logReturnNeedsUpdate")
        row("Continue", "logReturnContinue") { await flow.continueReturn() }
      }
    case .paused:
      SettingsTray(title: "Shared log") {
        summary(
          "Loading paused",
          flow.logReturn.accepted
            ? "Your entries are safe on this iPhone. Loading will continue when you’re back online."
            : "Your entries are safe on this iPhone. Try again when you’re back online.")
        row("Continue", "logReturnContinue") { await flow.continueReturn() }
      }
    case nil:
      if logs.count > 1 {
        SettingsTray(title: "Shared logs") {
          summary(
            "Which log do you want on this phone?",
            "New entries on this iPhone will sync with the log you choose.")
          ForEach(logs) { log in
            if log.hasKey {
              row(log.returnTitle, "logReturnChoice", started: log.startedAt) {
                await flow.useLog(log)
              }
            } else {
              row("Scan a code: \(log.returnTitle)", "logReturnScan", started: log.startedAt) {
                scanner = true
              }
            }
          }
        }
        .disabled(flow.busy)
      } else if let log = logs.first, !log.hasKey {
        needsKey.disabled(flow.busy)
      } else if let log = logs.first {
        SettingsTray(title: "Shared log") {
          summary(
            "Your log is on the server. Use it on this phone?",
            "New entries on this iPhone will sync with the shared log.")
          useButton(log)
        }
        .disabled(flow.busy)
      }
    }
  }

  private var needsKey: some View {
    SettingsTray(title: "Shared log") {
      summary(
        "Your log is encrypted, and its key isn’t on this iPhone yet.",
        "Scan a code from another iPhone in the log. "
          + "With iCloud Keychain on, the key can also come by itself.",
        id: "logReturnNeedsKey")
      row("Scan a code", "logReturnScan") { scanner = true }
    }
  }

  private func summary(
    _ title: String, _ detail: String, id: String = "logReturnSummary"
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(Pebble.TypeStyle.rowTitle).foregroundStyle(palette.textPrimary)
      Text(detail).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
    }
    .modifier(ReturnRow())
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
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

  private func row(
    _ title: String, _ id: String, started: Date? = nil, destructive: Bool = false,
    perform: @escaping @MainActor () async -> Void
  ) -> some View {
    Button {
      Task { await perform() }
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(Pebble.TypeStyle.rowTitle).foregroundStyle(
          destructive ? palette.destructiveText : palette.timer)
        if let started {
          Text("Started \(started.formatted(date: .long, time: .omitted))")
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

private struct ReturnRow: ViewModifier {
  func body(content: Content) -> some View {
    content
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .padding(Pebble.Size.SettingsGroup.rowPadding)
      .frame(
        maxWidth: .infinity, minHeight: Pebble.Size.SettingsGroup.rowMinHeight, alignment: .leading)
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
