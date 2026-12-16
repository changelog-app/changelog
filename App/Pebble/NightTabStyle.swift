import SwiftUI

struct NightTabStyle: UIViewControllerRepresentable {
  @Environment(\.pebbleMode) private var mode

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.update(mode: mode)
  }

  final class Controller: UIViewController {
    private var mode = PebbleMode.light

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      update(mode: mode)
    }

    func update(mode: PebbleMode) {
      self.mode = mode
      tabBarController?.tabBar.unselectedItemTintColor =
        mode == .night ? UIColor(Pebble.palette(for: mode).tabInactive) : nil
    }
  }
}
