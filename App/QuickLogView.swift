import Core
import SwiftUI

struct QuickLogView: View {
  let store: QuickLogStore
  let now: Date

  @Environment(\.pebblePalette) private var palette
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("nextFeedIntervalMinutes") private var intervalMinutes = 0
  @State private var bottlePresented = false
  @State private var amount = ""
  @State private var lastFailureAnnouncement: String?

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
    .sheet(isPresented: $bottlePresented) {
      Group {
        if scenePhase == .active {
          BottleEntrySheet(amount: $amount, canSave: store.phase == .ready) { volume in
            bottlePresented = false
            save(.bottle(amount: volume))
          }
        } else {
          privacyCover
        }
      }
      .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
      .presentationDragIndicator(.visible)
      .presentationBackground(palette.background)
    }
    .task(id: scenePhase) {
      if scenePhase == .active { await store.refresh() }
    }
    .sensoryFeedback(.success, trigger: store.savedCount)
    .sensoryFeedback(.warning, trigger: store.failedCount)
    .onChange(of: store.savedCount) {
      if case .saved(let event) = store.banner {
        lastFailureAnnouncement = nil
        if case .bottle = event.kind { amount = "" }
        if scenePhase == .active {
          AccessibilityNotification.Announcement(event.savedTitle).post()
        }
      }
    }
    .onChange(of: failureAnnouncement) {
      if store.phase == .ready { lastFailureAnnouncement = nil }
      guard scenePhase == .active, let failureAnnouncement,
        lastFailureAnnouncement != failureAnnouncement
      else { return }
      lastFailureAnnouncement = failureAnnouncement
      AccessibilityNotification.Announcement(failureAnnouncement).post()
    }
    .task(id: store.savedCount) {
      guard case .saved(let event) = store.banner else { return }
      do {
        try await Task.sleep(for: .seconds(4))
        store.dismissSaved(event.id)
      } catch {}
    }
  }

  private var privacyCover: some View {
    palette.background.ignoresSafeArea().accessibilityHidden(true)
  }

  private var failureAnnouncement: String? {
    switch store.banner {
    case .unreadable: return "Can't read your journal. Reload it to keep logging."
    case .failed(let event) where store.phase != .working:
      let action = store.phase == .unavailable ? "Reload journal" : "Retry"
      return "\(event.failedTitle). Your entry is kept on this screen. \(action)."
    default: return nil
    }
  }

  private var journalContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
        if let summary = store.summary {
          FeedCard(summary: summary) { startID, side in
            save(.nursingSwitch(startID: startID, side: side))
          }
          .disabled(store.phase != .ready)
        } else if store.phase != .unavailable {
          ProgressView("Opening journal")
        }
        if typeSize.isAccessibilitySize { actions }
        if let summary = store.summary {
          RecordTray(summary: summary, now: now)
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
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if !typeSize.isAccessibilitySize {
        actions
          .padding(.horizontal, Pebble.Spacing.screenMargin)
          .padding(.bottom, Pebble.Spacing.logButtonsAboveTabBar)
      }
    }
    .foregroundStyle(palette.textPrimary)
  }

  private var actions: some View {
    VStack(spacing: Pebble.Spacing.bannerAboveButtons) {
      if let banner = store.banner {
        QuickLogBanner(banner: banner, phase: store.phase) {
          Task {
            if store.phase == .unavailable {
              await store.refresh()
            } else {
              _ = await store.retry()
            }
          }
        }
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
      }
      if let summary = store.summary {
        QuickLogActions(
          open: summary.openNursing, showBottle: { bottlePresented = true }, save: save
        )
        .disabled(store.phase != .ready)
      }
    }
    .animation(
      reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.4, dampingFraction: 0.9),
      value: store.banner != nil)
  }

  private func save(_ kind: CareEvent.Kind) {
    Task { _ = await store.save(kind) }
  }
}

extension CareEvent {
  fileprivate var savedTitle: String {
    switch kind {
    case .bottle: "Bottle saved on this iPhone"
    case .diaper(let kind): "\(kind.rawValue.capitalized) diaper saved on this iPhone"
    case .nursingStart, .nursingSwitch, .nursingStop: "Feed saved on this iPhone"
    }
  }

  fileprivate var failedTitle: String {
    switch kind {
    case .bottle: "Couldn't save the bottle"
    case .diaper: "Couldn't save the diaper"
    case .nursingStart, .nursingSwitch, .nursingStop: "Couldn't save the feed"
    }
  }
}

private struct QuickLogBanner: View {
  let banner: QuickLogStore.Banner
  let phase: QuickLogStore.Phase
  let retry: () -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    Group {
      switch banner {
      case .saved(let event):
        HStack {
          Image(systemName: "checkmark.circle").accessibilityHidden(true)
          Text(event.savedTitle)
            .font(Pebble.TypeStyle.bannerTitle)
            .accessibilityIdentifier("savedBanner")
        }
      case .failed(let event):
        failure(title: event.failedTitle, detail: "Your entry is kept on this screen.")
      case .unreadable:
        failure(title: "Can't read your journal", detail: "Reload it to keep logging.")
      }
    }
    .padding(.leading, Pebble.Spacing.bannerPaddingLeading)
    .padding(.trailing, Pebble.Spacing.bannerPaddingTrailing)
    .padding(.vertical, Pebble.Spacing.bannerPaddingVertical)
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
