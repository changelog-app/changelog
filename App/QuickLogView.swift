import Core
import SwiftUI

struct QuickLogView: View {
  let store: QuickLogStore
  let now: Date

  @Environment(\.pebblePalette) private var palette
  @Environment(\.pebbleMode) private var mode
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("nextFeedIntervalMinutes") private var intervalMinutes = 0
  @ScaledMetric(relativeTo: .subheadline) private var bannerSlotHeight = Pebble.Size.bannerMinHeight
  private enum Sheet: Identifiable {
    case bottle, pump
    case addAmount(UUID, TimelineEntry)

    var id: String {
      switch self {
      case .bottle: "bottle"
      case .pump: "pastPump"
      case .addAmount(let target, _): target.uuidString
      }
    }
  }
  @State private var sheet: Sheet?

  var body: some View {
    Group {
      if scenePhase == .active {
        journalContent
          .navigationTitle(
            (6..<20).contains(Calendar.current.component(.hour, from: now)) ? "Today" : "Tonight"
          )
          .navigationBarTitleDisplayMode(.large)
      } else {
        privacyCover.toolbar(.hidden, for: .navigationBar)
      }
    }
    .modifier(AddNoteAction(store: store))
    .sheet(item: $sheet) { sheet in
      switch sheet {
      case .bottle: BottleEntrySheet(store: store)
      case .pump: PumpEntrySheet(mode: .past, store: store)
      case .addAmount(let target, let entry):
        PumpEntrySheet(mode: .addAmount(targetID: target, entry: entry), store: store)
      }
    }
  }

  private var privacyCover: some View {
    palette.background.ignoresSafeArea().accessibilityHidden(true)
  }

  private var journalContent: some View {
    Group {
      if typeSize.isAccessibilitySize {
        VStack(spacing: 0) {
          let summary = store.summary
          journalScroll.clipped()
          if summary?.openNursing != nil || summary?.openPump != nil {
            RunningFeedAccessory(store: store, includesSwitch: true)
              .frame(maxWidth: .infinity)
              .background {
                if mode == .night { palette.background } else { Rectangle().fill(.bar) }
              }
          }
        }
      } else {
        journalScroll
          .safeAreaInset(edge: .bottom, spacing: 0) { dock }
          .scrollEdgeEffectStyle(.soft, for: .bottom)
      }
    }
    .foregroundStyle(palette.textPrimary)
  }

  private var dock: some View {
    actions
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.bottom, Pebble.Size.LogButtonGrid.aboveTabBar)
  }

  private var journalScroll: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
        if let summary = store.summary {
          cards(summary)
        } else if store.phase != .unavailable {
          ProgressView("Opening journal")
        }
        if typeSize.isAccessibilitySize { actions }
        if let summary = store.summary {
          RecordTray(summary: summary, now: now) { entry in
            if let target = store.pumpAmountTarget(for: entry.id) {
              sheet = .addAmount(target, entry)
            }
          }
          .disabled(store.phase != .ready)
          EstimateBox(
            estimate: summary.nextFeedEstimate(intervalMinutes: intervalMinutes),
            intervalMinutes: intervalMinutes
          )
        }
        let version =
          Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let version, let build {
          Text("Version \(version) (\(build))")
            .font(.footnote)
            .foregroundStyle(palette.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityIdentifier("versionFooter")
        }
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, Pebble.Spacing.sectionGapToday)
    }
  }

  private func cards(_ summary: Summary) -> some View {
    let animated = !mode.isStill(reduceMotion: reduceMotion)
    let insertion: AnyTransition = animated ? .opacity.combined(with: .move(edge: .top)) : .identity
    return VStack(spacing: Pebble.Size.runningCardGap) {
      if summary.openNursing != nil || summary.openPump == nil {
        FeedCard(summary: summary, journalIsEmpty: store.entries.isEmpty) { startID, side in
          save(.nursingSwitch(startID: startID, side: side))
        }
        .id(summary.openNursing?.id)
        .transition(insertion)
      }
      if let pump = summary.openPump {
        FeedCard(summary: summary, journalIsEmpty: store.entries.isEmpty, pumping: true) { _, _ in }
          .id(pump.id)
          .transition(insertion)
      }
    }
    .animation(
      animated ? .spring(response: 0.35, dampingFraction: 0.9) : nil,
      value: [summary.openNursing?.id, summary.openPump?.id]
    )
    .disabled(store.phase != .ready)
  }

  private var actions: some View {
    let reservesBannerSlot = !typeSize.isAccessibilitySize && store.summary != nil
    VStack(spacing: Pebble.Spacing.bannerAboveButtons) {
      if reservesBannerSlot || store.banner != nil {
        ZStack {
          if reservesBannerSlot {
            Color.clear
              .frame(height: max(Pebble.Size.bannerMinHeight, bannerSlotHeight))
              .accessibilityHidden(true)
              .allowsHitTesting(false)
          }
          if let banner = store.banner {
            QuickLogBanner(banner: banner, phase: store.phase, undoStop: undoNursingStop) {
              Task {
                if store.phase == .unavailable {
                  await store.refresh()
                } else {
                  _ = await store.retry()
                }
              }
            }
            .transition(mode.isStill(reduceMotion: reduceMotion) ? .identity : .opacity)
          }
        }
      }
      if store.summary != nil {
        QuickLogActions(
          store: store, showBottle: { sheet = .bottle }, showPastPump: { sheet = .pump }
        )
        .disabled(store.phase != .ready)
      }
    }
    .animation(
      mode.isStill(reduceMotion: reduceMotion) ? nil : .spring(response: 0.4, dampingFraction: 0.9),
      value: store.banner != nil)
  }

  private var undoNursingStop: (() -> Void)? {
    guard case .saved(let event) = store.banner, case .nursingStop = event.kind else { return nil }
    return { save(.stopUndone(stopID: event.id)) }
  }

  private func save(_ kind: CareEvent.Kind) {
    Task { _ = await store.save(kind) }
  }
}

extension CareEvent {
  var savedTitle: String {
    switch kind {
    case .bottle: "Bottle saved on this iPhone"
    case .diaper(let kind): "\(kind.rawValue.capitalized) diaper saved on this iPhone"
    case .nursingStart, .nursingSwitch, .nursingStop: "Feed saved on this iPhone"
    case .growth: "Measurement saved on this iPhone"
    case .note: "Note saved on this iPhone"
    case .pumpStart, .pumpStop, .pump: "Pump saved on this iPhone"
    case .pumpAmount: "Pump amount saved on this iPhone"
    case .stopUndone: "Session resumed"
    case .correction(_, nil): "Entry removed from Timeline"
    case .correction: "Changes saved on this iPhone"
    }
  }

  var failedTitle: String {
    switch kind {
    case .bottle: "Couldn't save the bottle"
    case .diaper: "Couldn't save the diaper"
    case .nursingStart, .nursingSwitch, .nursingStop: "Couldn't save the feed"
    case .growth: "Couldn't save the measurement"
    case .note: "Couldn't save the note"
    case .pumpStart, .pumpStop, .pumpAmount, .pump: "Couldn't save the pump"
    case .stopUndone: "Couldn't resume the session"
    case .correction: "Couldn't save your change"
    }
  }
}

struct QuickLogBanner: View {
  let banner: QuickLogStore.Banner
  let phase: QuickLogStore.Phase
  var undoStop: (() -> Void)?
  let retry: () -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    if case .saved(let event) = banner, case .stopUndone = event.kind {
      EmptyView()
    } else {
      bannerContent
    }
  }

  private var bannerContent: some View {
    Group {
      switch banner {
      case .saved(let event):
        HStack {
          Image(systemName: "checkmark.circle").accessibilityHidden(true)
          Text(event.savedTitle)
            .font(Pebble.TypeStyle.bannerTitle)
            .accessibilityIdentifier("savedBanner")
          if case .nursingStop = event.kind, let undoStop {
            Spacer(minLength: 0)
            Button(action: undoStop) {
              Label("Undo", systemImage: "arrow.uturn.backward")
                .font(Pebble.TypeStyle.pillLabel)
                .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
                .frame(minHeight: Pebble.Size.pillHeight)
            }
            .buttonStyle(PebbleButtonStyle())
            .disabled(phase != .ready)
            .accessibilityIdentifier("undoStop")
          }
        }
      case .failed(let event):
        failure(title: event.failedTitle, detail: "Your entry is kept on this screen.")
      case .rejected(let reason):
        Label("Change not saved. \(reason)", systemImage: "exclamationmark.circle")
          .font(Pebble.TypeStyle.bannerTitle)
      case .staleStop(let message):
        Text(message).font(Pebble.TypeStyle.bannerTitle)
      case .unreadable:
        failure(title: "Can't read your journal", detail: "Reload it to keep logging.")
      }
    }
    .padding(.leading, Pebble.Spacing.bannerPaddingLeading)
    .padding(.trailing, Pebble.Spacing.bannerPaddingTrailing)
    .padding(
      .vertical,
      undoStop != nil && !typeSize.isAccessibilitySize
        ? (Pebble.Size.bannerMinHeight - Pebble.Size.pillHeight) / 2
        : Pebble.Spacing.bannerPaddingVertical
    )
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.bannerMinHeight, alignment: .leading)
    .pebbleRaised(radius: Pebble.Radius.banner)
  }

  private func failure(title: String, detail: String) -> some View {
    let vertical = typeSize.isAccessibilitySize
    let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return layout {
      HStack {
        Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
        VStack(alignment: .leading) {
          Text(title).font(Pebble.TypeStyle.bannerTitle)
          Text(detail).font(Pebble.TypeStyle.bannerSubtitle).foregroundStyle(palette.textSecondary)
        }
        .accessibilityElement(children: .combine)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: retry) {
        Label(
          phase == .unavailable ? "Reload journal" : "Retry", systemImage: "arrow.counterclockwise"
        )
        .font(Pebble.TypeStyle.pillLabel)
        .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
        .frame(minHeight: Pebble.Size.pillHeight)
      }
      .buttonStyle(PebbleButtonStyle())
      .disabled(phase == .working)
    }
  }
}
