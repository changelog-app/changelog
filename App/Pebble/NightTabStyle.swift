import SwiftUI

struct NightTabStyle: UIViewControllerRepresentable {
  let images: Images
  @Environment(\.pebbleMode) private var mode

  func makeUIViewController(context: Context) -> Controller { Controller(images: images) }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.update(mode: mode)
  }

  final class Controller: UIViewController {
    let images: Images
    private var mode: PebbleMode?

    init(images: Images) {
      self.images = images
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
        images.apply(to: tabBar, mode: mode)
      }
    }
  }

  private typealias Pair = (inactive: UIImage?, selected: UIImage?)

  @MainActor
  final class Images {
    private var originals: [UITabBarItem: Pair] = [:]
    private var tinted: [UITabBarItem: Pair] = [:]

    func apply(to tabBar: UITabBar, mode: PebbleMode) {
      guard mode == .night else {
        tabBar.unselectedItemTintColor = nil
        for item in tabBar.items ?? [] {
          if let original = originals.removeValue(forKey: item) {
            item.image = original.inactive
            item.selectedImage = original.selected
          }
          tinted.removeValue(forKey: item)
        }
        return
      }

      let palette = Pebble.palette(for: .night)
      let inactive = UIColor(palette.tabInactive)
      let selected = UIColor(palette.tabSelected)
      tabBar.unselectedItemTintColor = inactive
      for item in tabBar.items ?? [] {
        if tinted[item] == nil, item.image != nil || item.selectedImage != nil {
          originals[item] = Pair(inactive: item.image, selected: item.selectedImage)
          tinted[item] = Pair(
            inactive: monochrome(item.image, tint: inactive),
            selected: monochrome(item.selectedImage ?? item.image, tint: selected))
        }
        if let pair = tinted[item] {
          if item.image !== pair.inactive { item.image = pair.inactive }
          if item.selectedImage !== pair.selected { item.selectedImage = pair.selected }
        }
      }
    }

    private func monochrome(_ image: UIImage?, tint: UIColor) -> UIImage? {
      guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
      let symbol = image.applyingSymbolConfiguration(.preferringMonochrome()) ?? image
      let bounds = CGRect(origin: .zero, size: symbol.size)
      // Flatten to a tinted alpha mask so Liquid Glass cannot recolor symbol layers.
      return UIGraphicsImageRenderer(size: bounds.size).image { context in
        symbol.withRenderingMode(.alwaysOriginal).draw(in: bounds)
        context.cgContext.setBlendMode(.sourceIn)
        context.cgContext.setFillColor(tint.cgColor)
        context.cgContext.fill(bounds)
      }
      .withRenderingMode(.alwaysOriginal)
    }
  }
}
