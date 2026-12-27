#if DEBUG && targetEnvironment(simulator)
  import UIKit
  import notify

  extension QAHooks {
    static let appearanceNotification = "com.kivarsha.changelog.qa-appearance"

    /// UI tests picture each screen in light and dark by posting `<appearanceNotification>.<mode>`: on iOS 27.2 a
    /// running app doesn't follow `XCUIDevice.appearance` (#753 run 51971157608).
    @MainActor
    static func followAppearance() {
      for (mode, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
        var token: Int32 = 0
        notify_register_dispatch("\(appearanceNotification).\(mode)", &token, .main) { _ in
          MainActor.assumeIsolated {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
              scene.traitOverrides.userInterfaceStyle = style
            }
          }
        }
      }
    }
  }
#endif
