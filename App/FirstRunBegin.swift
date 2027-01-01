import SwiftUI

struct FirstRunBegin: View {
  let progress: FirstRunProgress
  let store: QuickLogStore
  let flow: CaregiverFlow?
  @State private var scans = false
  @State private var scanned = false
  @State private var joins = false

  private static let new =
    "M14 6H49V56H14Q9 56 9 51V11Q9 6 14 6ZM17 7V55M24 30H42M33 21V39"
  private static let scan =
    "M6 18V6H18M44 6H56V18M56 44V56H44M18 56H6V44M16 16H25V25H16ZM37 16H46V25H37Z"
    + "M16 37H25V46H16ZM37 37H46V46M36 45H39M6 31H56"
  private static let file = "M12 55V6H37L51 20V55ZM37 6V20H51M31 23V45M22 36L31 45L40 36"

  var body: some View {
    VStack(spacing: 0) {
      FirstRunBody {
        FirstRunHeading(title: "How would you like to begin?").padding(.bottom, 20)
        VStack(spacing: Pebble.FirstRun.cardGap) {
          FirstRunCard(
            title: "Start a new log", detail: "On this iPhone. Share it later if you like.",
            id: "firstRunStart", icon: Self.new, filled: true, action: progress.next)
          FirstRunPair {
            FirstRunCard(
              title: "Join a log", detail: "Scan your partner’s code.", id: "firstRunJoin",
              icon: Self.scan
            ) { if flow?.choosesHistory == true { joins = true } else { scans = true } }
            FirstRunCard(
              title: "Bring a log", detail: "From Huckleberry or a backup.", id: "firstRunBring",
              icon: Self.file, action: progress.bring)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        .padding(.bottom, 16)
      }
      FirstRunActions(back: progress.back, skip: progress.skip)
    }
    .sheet(isPresented: $scans) {
      if scanned { joins = true }
    } content: {
      CaregiverScanner { value in
        guard let flow else { return }
        scanned = true
        Task { await flow.scan(value) }
      }
    }
    .sheet(isPresented: $joins) {
      scanned = false
    } content: {
      if let flow { FirstRunJoin(flow: flow, store: store) }
    }
    // Joined, but closed before saying what happens to entries from before.
    .task { if flow?.choosesHistory == true { joins = true } }
    .onChange(of: flow?.holdsLog ?? false, initial: true) { _, holds in
      if holds { progress.completed(.joined) }
    }
  }
}

/// The join steps of Caregivers, on their own. Closing them changes nothing.
struct FirstRunJoin: View {
  let flow: CaregiverFlow
  let store: QuickLogStore
  @Environment(\.dismiss) private var dismiss
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    NavigationStack {
      CaregiversScreen(flow: flow, store: store, joins: true)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Close") { dismiss() }.disabled(flow.busy)
              .accessibilityIdentifier("firstRunJoinClose")
          }
        }
    }
    .presentationBackground(palette.background)
    .interactiveDismissDisabled(flow.busy)
    .onChange(of: atHome) { if atHome { dismiss() } }
    .onDisappear {
      switch flow.page {
      case .checkingInvite, .create, .join, .unusableInvite: if !flow.busy { flow.cancelProfile() }
      default: break
      }
    }
  }

  private var atHome: Bool {
    switch flow.page {
    case .home, .ended: true
    default: false
    }
  }
}

struct FirstRunBring: View {
  let progress: FirstRunProgress
  let store: QuickLogStore
  @State private var restores = false
  @State private var busy = false
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(spacing: 0) {
      FirstRunBody {
        FirstRunHeading(
          title: "Where is your log?",
          text: "You see what’s in the file before anything is added."
        )
        .padding(.bottom, 20)
        SettingsTray(title: "Bring a log") {
          HuckleberryImportButton(store: store) { progress.completed(.imported) }
          Button {
            restores = true
          } label: {
            SettingsRow(title: "Restore backup", symbol: "arrow.counterclockwise") {
              SettingsChevron()
            }
          }
          .buttonStyle(PebbleButtonStyle(drawsSurface: false))
          .accessibilityLabel("Restore backup")
          .accessibilityIdentifier("firstRunRestore")
        }
        .padding(.horizontal, Pebble.Spacing.screenMargin)
      }
      FirstRunActions(back: progress.back, skip: progress.skip)
    }
    .sheet(isPresented: $restores) {
      NavigationStack {
        BackupContent(store: store, start: .restore, isWorking: $busy) {
          restores = false
          progress.completed(.restored)
        }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Close") { restores = false }.disabled(busy)
              .accessibilityIdentifier("firstRunRestoreClose")
          }
        }
      }
      .presentationBackground(palette.background)
      .interactiveDismissDisabled(busy)
    }
  }
}

struct FirstRunResult: View {
  let progress: FirstRunProgress

  var body: some View {
    let words: (String, String) =
      switch progress.page {
      case .imported: ("You imported your entries", "You’ll find them on Today.")
      case .restored: ("You restored your backup", "You’ll find your entries on Today.")
      default: ("You joined the shared log", "You both log to the same day now.")
      }
    VStack(spacing: 0) {
      FirstRunBody { FirstRunHeading(title: words.0, text: words.1) }
      FirstRunActions(next: ("Continue", progress.next))
    }
  }
}
