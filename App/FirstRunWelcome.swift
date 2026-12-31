import SwiftUI

struct FirstRunWelcome: View {
  let progress: FirstRunProgress
  let store: QuickLogStore
  let flow: CaregiverFlow?
  @State private var asksHistory = false
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebbleMode) private var mode
  @ScaledMetric(relativeTo: .body) private var appleHeight = Pebble.Size.AppleButton.height
  @State private var height: CGFloat = 0

  var body: some View {
    let account = progress.replays ? nil : flow
    let signedIn = account?.account.state == .signedIn
    VStack(spacing: 0) {
      FirstRunBody {
        if !typeSize.isAccessibilitySize {
          // The picture gives way first: on a short phone, and to a log that was found.
          LighthouseShow().frame(maxWidth: height < 560 || signedIn ? 190 : Pebble.FirstRun.art)
            .padding(.bottom, 12)
        }
        FirstRunHeading(
          title: "Welcome to Changelog",
          text: "Log feeds and diapers with one hand and share the log with your partner.")
        if let account, signedIn { found(account) }
        // Leaves room to read at the largest text sizes.
        if typeSize.isAccessibilitySize, account?.account.state == .signedOut {
          accountNote.padding(.vertical, 16)
        }
      }
      actions(account, signedIn: signedIn)
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      height = $0
    }
    .modifier(LogReturnAnnouncement(flow: account))
    .onChange(of: account?.asksHistory ?? false, initial: true) { asksHistory = $1 }
    .sheet(isPresented: $asksHistory) {
      if let account { FirstRunJoin(flow: account, store: store) }
    }
    .onChange(of: account?.holdsLog ?? false, initial: true) { _, holds in
      if holds { progress.finish() }
    }
  }

  @ViewBuilder private func found(_ flow: CaregiverFlow) -> some View {
    VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.footnoteGap) {
      SettingsTray(title: "Account") {
        SettingsRow(title: "Signed in", symbol: "person.crop.circle.badge.checkmark") {}
          .accessibilityIdentifier("firstRunSignedIn")
      }
      SharedLogReturnSection(flow: flow)
      if flow.busy, flow.logReturn.phase == nil { ProgressView("Checking your account") }
    }
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .padding(.vertical, Pebble.Spacing.sectionGapTimeline)
  }

  @ViewBuilder private func actions(_ flow: CaregiverFlow?, signedIn: Bool) -> some View {
    let offered = flow.map { !$0.offeredLogs.isEmpty } ?? false
    if progress.replays {
      FirstRunActions(skip: progress.skip, next: ("Continue", progress.next))
    } else {
      VStack(spacing: 12) {
        if let message = flow?.message {
          FirstRunNote(text: message).accessibilityIdentifier("firstRunMessage")
        }
        if let flow, flow.account.state == .signedOut {
          if !typeSize.isAccessibilitySize { accountNote.padding(.bottom, 4) }
          AppleSignInControl(
            style: mode == .light ? .black : .white, cornerRadius: appleSize / 2
          ) {
            Task { await signIn(flow) }
          }
          .id(mode == .light)
          .frame(height: appleSize)
        }
        FirstRunPill(
          title: offered ? "Skip" : signedIn ? "Continue" : "Continue without account",
          id: "firstRunNext", main: signedIn && !offered, action: progress.next
        )
        .fixedSize(horizontal: false, vertical: true)
      }
      .disabled(flow?.busy == true)
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, Pebble.FirstRun.pillGap)
    }
  }

  private var accountNote: some View {
    FirstRunNote(text: "Sign in to share a log or bring your shared log back on a new phone.")
  }

  private var appleSize: CGFloat {
    min(max(appleHeight, Pebble.Size.AppleButton.minHeight), Pebble.Size.AppleButton.maxHeight)
  }

  private func signIn(_ flow: CaregiverFlow) async {
    await flow.signIn()
    guard flow.account.state == .signedIn, flow.message == nil, flow.offeredLogs.isEmpty,
      !flow.lostLog, flow.logReturn.phase == nil, !flow.holdsLog, !flow.asksHistory
    else { return }
    // Nothing to bring back: signing in was all.
    if progress.page == .welcome { progress.next() }
  }
}

extension CaregiverFlow {
  /// This phone is in a shared log.
  var holdsLog: Bool {
    switch page {
    case .joined, .owner: true
    default: false
    }
  }

  /// Joined, with entries from before to keep or add.
  var choosesHistory: Bool {
    switch page {
    case .choice, .resuming: true
    default: false
    }
  }
}
