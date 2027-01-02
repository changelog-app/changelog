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

  /// What + does here.
  fileprivate var add: PlusNames {
    switch self {
    case .today, .settings:
      PlusNames(title: "Log", hint: "Choose what to log", identifier: "logAnything")
    case .trends:
      PlusNames(
        title: "Add measurement", hint: "Opens the growth form", identifier: "addMeasurement")
    }
  }
}

private struct PlusNames {
  let title: String
  let hint: String
  let identifier: String
}

/// The system's tab bar. + is its prominent tab and only a button: the selection never takes it.
/// UIKit's, because SwiftUI's `Tab` takes the names of + away again whenever it updates the bar.
struct MainTabs<Page: View>: UIViewControllerRepresentable {
  let routing: MainScreenRouting
  let isErasing: Bool
  /// What the root puts into the pages. Everything else they watch themselves.
  let parts: [AnyHashable]
  @ViewBuilder let content: (MainPage) -> Page

  func makeCoordinator() -> MainTabsCoordinator { MainTabsCoordinator(choose: routing.choose) }

  func makeUIViewController(context: Context) -> MainTabsController {
    let controller = MainTabsController()
    controller.delegate = context.coordinator
    controller.tabBarMinimizeBehavior = .never
    controller.onLayout = { [weak coordinator = context.coordinator] in coordinator?.nameButtons() }
    context.coordinator.controller = controller
    return controller
  }

  func updateUIViewController(_ controller: MainTabsController, context: Context) {
    var environment = context.environment
    // An open sheet disables what is behind it. Sheets of the pages must not inherit that.
    environment.isEnabled = !isErasing
    let parts =
      parts + [
        isErasing, environment.pebbleMode, environment.scenePhase, environment.dynamicTypeSize,
        environment.erasePhone != nil,
      ]
    // This also runs when only the bar changes, as with each save. New content draws every page and takes the keyboard
    // and the input of a drawer that is open there.
    context.coordinator.draw(parts) { AnyView(content($0).modifier(Surroundings(environment))) }
    controller.tabBar.tintColor = UIColor(environment.pebblePalette.tabSelected)
    context.coordinator.show(routing.page, canAdd: routing.canAdd, isErasing: isErasing)
  }
}

/// What the root sets, for a page in a hosting controller of its own. The whole environment would also carry over
/// hidden values of the root's: after a launch VoiceOver then finds nothing on the page.
private struct Surroundings: ViewModifier {
  private let environment: EnvironmentValues

  init(_ environment: EnvironmentValues) { self.environment = environment }

  func body(content: Content) -> some View {
    content
      .fontDesign(.rounded)
      .tint(environment.pebblePalette.tabSelected)
      .environment(\.pebbleMode, environment.pebbleMode)
      .environment(\.pebblePalette, environment.pebblePalette)
      .environment(\.stopAccessibilityFocus, environment.stopAccessibilityFocus)
      .environment(\.erasePhone, environment.erasePhone)
      .environment(\.scenePhase, environment.scenePhase)
      .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
      .environment(environment[PracticeLiveSync.self])
      #if !CORE_APP_TESTS
        .environment(environment[PageTop.self])
          #if DEBUG && targetEnvironment(simulator)
            .environment(environment[QAPresentationState.self])
          #endif
      #endif
      .disabled(!environment.isEnabled)
  }
}

final class MainTabsController: UITabBarController {
  var onLayout: () -> Void = {}

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    onLayout()
  }
}

@MainActor
final class MainTabsCoordinator: NSObject, UITabBarControllerDelegate {
  weak var controller: MainTabsController?
  private let choose: (MainTab) -> Void
  private var page = MainPage.today
  private var canAdd = false
  private var parts: [AnyHashable] = []
  private var content: (MainPage) -> AnyView = { _ in AnyView(EmptyView()) }
  private var hosts: [MainPage: UIHostingController<AnyView>] = [:]
  private lazy var pages = MainPage.allCases.map { page in
    let image = UIImage(systemName: page.symbol)
    return UITab(title: page.title, image: image, identifier: page.identifier) { [weak self] _ in
      self?.host(page) ?? UIViewController()
    }
  }
  private lazy var add = UITab(
    title: page.add.title, image: UIImage(systemName: "plus"), identifier: "add"
  ) { _ in UIViewController() }

  init(choose: @escaping (MainTab) -> Void) { self.choose = choose }

  func draw(_ parts: [AnyHashable], _ content: @escaping (MainPage) -> AnyView) {
    guard parts != self.parts else { return }
    (self.parts, self.content) = (parts, content)
    for (page, host) in hosts { host.rootView = content(page) }
  }

  func show(_ page: MainPage, canAdd: Bool, isErasing: Bool) {
    guard let controller else { return }
    self.page = page
    if add.accessibilityIdentifier != page.add.identifier {
      add.title = page.add.title
      add.accessibilityLabel = page.add.title
      add.accessibilityIdentifier = page.add.identifier
    }
    // Changed in the same turn, + would stay dimmed.
    self.canAdd = canAdd
    Task { [weak self] in
      guard let self, add.isEnabled != self.canAdd else { return }
      add.isEnabled = self.canAdd
    }
    for tab in pages where tab.isEnabled == isErasing { tab.isEnabled = !isErasing }
    if controller.tabs.isEmpty {
      for tab in pages { tab.accessibilityIdentifier = tab.identifier }
      controller.setTabs(pages + [add], animated: false)
      #if compiler(>=6.4)
        controller.prominentTabIdentifier = add.identifier
      #endif
    }
    let tab = pages.first { $0.identifier == page.identifier }
    if controller.selectedTab !== tab { controller.selectedTab = tab }
    nameButtons()
  }

  /// A tab hands its button the title, but not "Plus" for Voice Control, and a new identifier only sometimes. They
  /// have to be set on the button itself, once the bar has updated it.
  func nameButtons() {
    Task { [weak self] in
      guard let self, let bar = controller?.tabBar else { return }
      let name = page.add
      let titles = pages.map(\.title)
      for button in bar.controls where !titles.contains(button.accessibilityLabel ?? "") {
        button.accessibilityLabel = name.title
        button.accessibilityIdentifier = name.identifier
        button.accessibilityHint = name.hint
        button.accessibilityUserInputLabels = [name.title, "Plus"]
      }
    }
  }

  func tabBarController(_ controller: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
    guard let page = page(of: tab) else {
      choose(.add)
      return false
    }
    guard tab === controller.selectedTab else { return true }
    // The system would also leave the page behind Settings.
    choose(.page(page))
    return false
  }

  func tabBarController(
    _ controller: UITabBarController, didSelectTab tab: UITab, previousTab: UITab?
  ) {
    if let page = page(of: tab) { choose(.page(page)) }
  }

  private func page(of tab: UITab) -> MainPage? {
    MainPage.allCases.first { $0.identifier == tab.identifier }
  }

  private func host(_ page: MainPage) -> UIViewController {
    if let host = hosts[page] { return host }
    let host = UIHostingController(rootView: content(page))
    hosts[page] = host
    return host
  }
}

extension UIView {
  fileprivate var controls: [UIControl] {
    subviews.flatMap { ($0 as? UIControl).map { [$0] } ?? $0.controls }
  }
}
