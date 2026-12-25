import Foundation
import Testing

/// `widget.sizes` in `docs/design/pebble-tokens.json`: each widget face at its real size on every iPhone with iOS 27.
struct WidgetSizes: Decodable {
  struct Face: Decodable, Sendable {
    /// Width and height in points. `content` leaves out the system's margins.
    let frame, content: [CGFloat]
  }

  let phones: [WidgetPhone]

  static let phones: [WidgetPhone] = {
    let url = Bundle(for: Token.self).url(forResource: "pebble-tokens", withExtension: "json")
    guard let url, let data = try? Data(contentsOf: url),
      let tokens = try? JSONDecoder().decode(Tokens.self, from: data)
    else { return [] }
    return tokens.widget.sizes.phones
  }()
}

struct WidgetPhone: Decodable, Sendable, CustomTestStringConvertible {
  let screen: String
  let small, medium, large, rectangular: WidgetSizes.Face
  var testDescription: String { screen }
}

private struct Tokens: Decodable {
  struct Widget: Decodable { let sizes: WidgetSizes }
  let widget: Widget
}

private final class Token {}
