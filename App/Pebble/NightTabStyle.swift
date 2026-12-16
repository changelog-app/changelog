import SwiftUI

struct NightTabStyle: UIViewControllerRepresentable {
  let appearance: Appearance
  @Environment(\.pebbleMode) private var mode

  func makeUIViewController(context: Context) -> Controller { Controller(appearance: appearance) }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.update(mode: mode)
  }

  final class Controller: UIViewController {
    let appearance: Appearance
    private var mode: PebbleMode?

    init(appearance: Appearance) {
      self.appearance = appearance
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func didMove(toParent parent: UIViewController?) {
      super.didMove(toParent: parent)
      if let mode { update(mode: mode) }
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      if let mode { update(mode: mode) }
    }

    func update(mode: PebbleMode) {
      self.mode = mode
      if let tabBar = tabBarController?.tabBar {
        appearance.apply(to: tabBar, mode: mode)
      }
    }
  }

  @MainActor
  final class Appearance {
    private var originals: (standard: UITabBarAppearance, scrollEdge: UITabBarAppearance?)?

    func apply(to tabBar: UITabBar, mode: PebbleMode) {
      guard mode == .night else {
        guard let originals else { return }
        tabBar.standardAppearance = originals.standard
        tabBar.scrollEdgeAppearance = originals.scrollEdge
        self.originals = nil
        return
      }

      if originals == nil {
        originals = (tabBar.standardAppearance, tabBar.scrollEdgeAppearance)
      }
      guard let originals else { return }
      let inactive = UIColor(Pebble.palette(for: .night).tabInactive)
      tabBar.standardAppearance = tintedCopy(of: originals.standard, inactive: inactive)
      tabBar.scrollEdgeAppearance = tintedCopy(
        of: originals.scrollEdge ?? originals.standard, inactive: inactive)
    }

    private func tintedCopy(
      of original: UITabBarAppearance, inactive: UIColor
    ) -> UITabBarAppearance {
      let appearance =
        original.copy() as? UITabBarAppearance ?? UITabBarAppearance(barAppearance: original)
      for layout in [
        appearance.stackedLayoutAppearance,
        appearance.inlineLayoutAppearance,
        appearance.compactInlineLayoutAppearance,
      ] {
        layout.normal.iconColor = inactive
        var attributes = layout.normal.titleTextAttributes
        attributes[.foregroundColor] = inactive
        layout.normal.titleTextAttributes = attributes
      }
      return appearance
    }
  }
}
