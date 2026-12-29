#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import UIKit
  import notify

  /// XCTest returns only after lift. `keep` leaves a slide on screen then, unsaved, until `release`.
  @Observable @MainActor
  final class QAAmountPreview {
    static let shared = QAAmountPreview()
    static let fixtureKey = "qaAmountFixture"

    private(set) var keeps = false
    private(set) var holds = 0
    /// Whether a row's swipe was open at any time from a hold until shortly after lift.
    private(set) var swiped = false

    private init() {
      guard QAHooks.enabled else { return }
      for (mode, keeps) in [("keep", true), ("release", false)] {
        var token: Int32 = 0
        notify_register_dispatch(
          "com.kivarsha.changelog.qa-amount.\(mode)", &token, .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.keeps = keeps }
        }
      }
    }

    func watch(_ list: UICollectionView?, isHeld: @escaping @MainActor () -> Bool) {
      guard QAHooks.enabled else { return }
      holds += 1
      Task { [weak list] in
        var checksAfterLift = 20
        while checksAfterLift > 0 {
          if list?.showsSwipeActions == true { swiped = true }
          if !isHeld() { checksAfterLift -= 1 }
          try? await Task.sleep(for: .milliseconds(25))
        }
      }
    }

    /// The rows of the approved mockups, above enough history to scroll.
    nonisolated static func events(now: Date) -> [CareEvent] {
      let day = Calendar.current.startOfDay(for: now)
      func at(_ hour: Double) -> Date { day + hour * 3600 }
      let earlier = (1...16).map { index in
        CareEvent(
          date: at(-3 * Double(index)), kind: .diaper(index.isMultiple(of: 2) ? .wet : .mixed))
      }
      return earlier + [
        CareEvent(
          date: at(3 + 5.0 / 60),  // The row shows the start, 2:50.
          kind: .pump(amount: Volume(value: 95, unit: .milliliters), duration: 900)),
        CareEvent(date: at(3), kind: .bottle(amount: nil)),
        CareEvent(date: at(3 + 10.0 / 60), kind: .diaper(.wet)),
        CareEvent(
          date: at(3 + 20.0 / 60),
          kind: .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula)),
      ]
    }
  }

  struct QAAmountProbe: View {
    let slide: TimelineAmountSlide

    var body: some View {
      if UserDefaults.standard.bool(forKey: QAAmountPreview.fixtureKey), QAHooks.enabled {
        let preview = QAAmountPreview.shared
        Text("probe").font(.system(size: 1)).foregroundStyle(.clear)
          .accessibilityIdentifier("qaAmountProbe")
          .accessibilityValue("holds=\(preview.holds) swiped=\(preview.swiped)")
          .onChange(of: preview.keeps) { if !preview.keeps { slide.cancel() } }
      }
    }
  }
#endif
