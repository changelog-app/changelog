import Core
import SwiftUI

/// What stays right above the tab bar on all pages: Offline on Today, Stop and Switch while nursing.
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
    }
    .background {
      // Ends at the bar: entries pass under its glass.
      if offline || stop != nil { palette.background }
    }
    .onGeometryChange(for: CGFloat.self, of: \.size.height) { space.controls = $0 }
    .padding(.bottom, space.bar)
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
          .frame(height: min(Pebble.Size.statusBarFade, height / 2))
        }
        .frame(height: height)
        .offset(y: -height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
  }
}
