import Core
import SwiftUI
import UIKit

extension MainPage {
  var title: String {
    switch self {
    case .today: "Today"
    case .trends: "Trends"
    case .settings: "Settings"
    }
  }

  fileprivate var symbol: String {
    switch self {
    case .today: "clock"
    case .trends: "chart.bar"
    case .settings: "gearshape"
    }
  }

  fileprivate var identifier: String {
    switch self {
    case .today: "todayTab"
    case .trends: "trendsTab"
    case .settings: "settings"
    }
  }
}

/// The three tabs, and + beside them. The system bar centers itself and changes its width with what stands on it,
/// so it can't leave the same room for + on every page.
struct BottomBar: View {
  let page: MainPage
  let canAdd: Bool
  let select: (MainPage) -> Void
  let add: () -> Void
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.BottomBar

  var body: some View {
    HStack(spacing: Size.gap) {
      HStack(spacing: 0) { ForEach(MainPage.allCases, id: \.self, content: tab) }
        .padding(Size.inset)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .accessibilityIdentifier("bottomBar")
      switch page {
      case .today: plus("Log", hint: "Choose what to log", id: "logAnything")
      case .trends: plus("Add measurement", hint: "Opens the growth form", id: "addMeasurement")
      case .settings:
        Color.clear.frame(width: Size.add, height: Size.add)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, Size.margin)
    .frame(height: Size.height)
    .fontDesign(.default)
    .foregroundStyle(palette.tabSelected)
  }

  private func tab(_ tab: MainPage) -> some View {
    let selected = tab == page
    return Button {
      select(tab)
    } label: {
      VStack(spacing: 2) {
        Image(systemName: tab.symbol).symbolVariant(.fill)
          .font(.system(size: Size.symbol))
          .frame(height: Size.symbolHeight)
        Text(tab.title).font(.system(size: Size.label, weight: .semibold))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background { if selected { Capsule().fill(palette.tabSelectedFill) } }
      .contentShape(Capsule())
      .accessibilityHidden(true)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(tab.title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier(tab.identifier)
    .accessibilityShowsLargeContentViewer { Label(tab.title, systemImage: tab.symbol) }
  }

  private func plus(_ title: String, hint: String, id: String) -> some View {
    Button(action: add) {
      Image(systemName: "plus")
        .font(.system(size: Size.plus, weight: .medium))
        .frame(width: Size.add, height: Size.add)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: .circle)
    .disabled(!canAdd)
    .accessibilityLabel(title)
    .accessibilityHint(hint)
    .accessibilityInputLabels([title, "Plus"])
    .accessibilityIdentifier(id)
    .accessibilityShowsLargeContentViewer { Label(title, systemImage: "plus") }
  }
}

/// Everything that stays at the bottom of all pages: Offline on Today, Stop and Switch while nursing, the bar.
struct PinnedFooter: View {
  let store: QuickLogStore
  let routing: MainScreenRouting
  let flow: CaregiverFlow?
  let radial: RadialInteraction
  @Binding var space: FooterSpace
  @Environment(PracticeLiveSync.self) private var live
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    let offline =
      routing.page == .today && flow?.displayStatus(live: live).showsOfflineIcon == true
    let stop = PinnedStop(
      nursing: store.summary?.openNursing != nil, page: routing.page,
      accessibilitySize: typeSize.isAccessibilitySize)
    VStack(spacing: 0) {
      if offline {
        OfflineRow { routing.open(.settings(.caregivers)) }
          .onGeometryChange(for: CGFloat.self, of: \.size.height) { space.offline = $0 }
          .onDisappear { space.offline = 0 }
      }
      if let stop {
        RunningFeedTray(store: store, stacked: stop.isStacked)
          .environment(\.radialInteraction, stop.hasRing ? radial : nil)
      }
      BottomBar(
        page: routing.page, canAdd: store.phase == .ready, select: routing.select, add: routing.add
      )
      .padding(.bottom, space.barBottom)
    }
    .background {
      // Alone the bar floats over the page. Rows between it and the controls above would look cut off.
      if offline || stop != nil { palette.background.ignoresSafeArea(edges: .bottom) }
    }
    .onGeometryChange(for: CGFloat.self, of: \.size.height) { space.footer = $0 }
  }
}

extension View {
  /// Entries fade out before they reach the clock. For pages without a navigation bar.
  func fadesUnderStatusBar() -> some View { modifier(StatusBarFade()) }

  /// On every page inside a `NavigationStack`: an inset around the stack doesn't reach it.
  func clearOfFooter() -> some View { modifier(FooterClearance()) }
}

private struct FooterClearance: ViewModifier {
  @Environment(\.footerHeight) private var height
  @Environment(PageTop.self) private var pageTop: PageTop?
  @State private var id = UUID()
  @State private var top: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .global).minY
      } action: {
        top = $0
        pageTop?.move(id, to: $0)
      }
      .onAppear { pageTop?.show(id, at: top) }
      .onDisappear { pageTop?.hide(id) }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        Color.clear.frame(height: height).accessibilityHidden(true)
      }
  }
}

/// Where the shown page begins: below the clock, or below its navigation bar.
@MainActor @Observable
final class PageTop {
  private var pages: [(id: UUID, top: CGFloat)] = []
  var top: CGFloat? { pages.last?.top }

  func show(_ id: UUID, at top: CGFloat) {
    hide(id)
    pages.append((id, top))
  }

  func move(_ id: UUID, to top: CGFloat) {
    guard let index = pages.firstIndex(where: { $0.id == id }), pages[index].top != top else {
      return
    }
    pages[index].top = top
  }

  func hide(_ id: UUID) { pages.removeAll { $0.id == id } }
}

private struct StatusBarFade: ViewModifier {
  @Environment(\.pebblePalette) private var palette
  @State private var height: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.top) { height = $0 }
      .overlay(alignment: .top) {
        VStack(spacing: 0) {
          palette.background
          LinearGradient(
            colors: [palette.background, palette.background.opacity(0)], startPoint: .top,
            endPoint: .bottom
          )
          .frame(height: min(Pebble.Size.BottomBar.fade, height / 2))
        }
        .frame(height: height)
        .offset(y: -height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
  }
}
