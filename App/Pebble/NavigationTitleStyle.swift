import SwiftUI

/// Rounded large titles in the palette's text color on every Pebble navigation bar.
struct NavigationTitleStyle: UIViewControllerRepresentable {
  let color: UIColor

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.titleColor = color
    controller.apply()
  }

  final class Controller: UIViewController {
    var titleColor = UIColor.label

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      apply()
    }

    func apply() {
      guard let item = navigationController?.topViewController?.navigationItem else { return }
      let appearance = UINavigationBarAppearance()
      appearance.configureWithTransparentBackground()
      let title = UIFont.systemFont(ofSize: 34, weight: .bold)
      let descriptor = title.fontDescriptor.withDesign(.rounded) ?? title.fontDescriptor
      appearance.largeTitleTextAttributes = [
        .font: UIFont(descriptor: descriptor, size: 0), .foregroundColor: titleColor,
      ]
      appearance.titleTextAttributes = [.foregroundColor: titleColor]
      item.scrollEdgeAppearance = appearance
      item.standardAppearance = appearance
    }
  }
}
