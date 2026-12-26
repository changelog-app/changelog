import Core
import SwiftUI
import UIKit

@MainActor
struct QuickLogGlyph {
  let native: UIImage?
  var image: Image { Image(uiImage: native ?? UIImage()).renderingMode(.template) }

  private final class AssetBundleToken: NSObject {}
  private static let assetBundle = Bundle(for: AssetBundleToken.self)

  static func diaper(_ kind: DiaperKind) -> Self {
    let name =
      switch kind {
      case .wet: "glyph-wet"
      case .dirty: "glyph-dirty"
      case .mixed: "glyph-mixed"
      }
    return Self(native: asset(name))
  }

  static func nursing(_ side: Side?) -> Self {
    let native =
      switch side {
      case .left: asset("glyph-nurse")
      case .right: asset("glyph-nurseR")
      case .both: both
      case nil: noSide
      }
    return Self(native: native)
  }

  private static let both = circle("circle.fill")
  private static let noSide = circle("circle")

  private static func asset(_ name: String) -> UIImage? {
    UIImage(named: name, in: assetBundle, compatibleWith: nil)
  }

  private static func circle(_ name: String) -> UIImage? {
    guard let symbol = UIImage(systemName: name) else { return nil }
    // Match the 19 pt ink diameter in the half-circle assets' 24 pt canvas.
    let size = CGSize(width: 24, height: 24)
    return UIGraphicsImageRenderer(size: size)
      .image { _ in
        symbol.withTintColor(.black, renderingMode: .alwaysOriginal)
          .draw(in: CGRect(x: 2.5, y: 2.5, width: 19, height: 19))
      }.withRenderingMode(.alwaysTemplate)
  }
}

@MainActor
enum QuickLogMenu {
  static func diaper(earlier: @escaping () -> Void, log: @escaping (DiaperKind) -> Void) -> UIMenu {
    let actions: [UIMenuElement] = DiaperKind.allCases.map { kind in
      UIAction(title: kind.rawValue.capitalized, image: QuickLogGlyph.diaper(kind).native) { _ in
        log(kind)
      }
    }
    return UIMenu(children: actions + [earlierMenu(action: earlier)])
  }

  static func nursing(earlier: (() -> Void)?, start: @escaping (Side?) -> Void) -> UIMenu {
    let sides: [Side?] = Side.allCases.map(Optional.some) + [nil]
    var actions: [UIMenuElement] = sides.map { side in
      UIAction(
        title: side?.rawValue.capitalized ?? "No side", image: QuickLogGlyph.nursing(side).native
      ) { _ in start(side) }
    }
    if let earlier { actions.append(earlierMenu(action: earlier)) }
    return UIMenu(children: actions)
  }

  private static func earlierMenu(action: @escaping () -> Void) -> UIMenu {
    UIMenu(
      options: .displayInline,
      children: [
        UIAction(
          title: "Earlier…", image: UIImage(systemName: "clock.arrow.circlepath"),
          identifier: UIAction.Identifier(rawValue: "menuEarlier")
        ) { _ in action() }
      ])
  }
}
