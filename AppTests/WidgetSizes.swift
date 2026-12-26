import Foundation
import Testing

/// `widget.sizes` in `docs/design/pebble-tokens.json`: each widget face at its real size on every iPhone with iOS 27.
struct WidgetSizes: Decodable {
  struct Face: Decodable, Sendable {
    /// Width and height in points. `content` leaves out the system's margins.
    let frame, content: [CGFloat]
  }

  let phones: [WidgetPhone]
  let liveActivity: ActivitySizes

  struct ActivitySizes: Decodable, Sendable {
    let card, expanded, compact, minimal: [[CGFloat]]
  }

  static let phones: [WidgetPhone] = table?.phones ?? []
  static let activity = table?.liveActivity

  static func proposals(for face: (WidgetPhone) -> Face) throws -> [WidgetPhone] {
    let measured = phones.filter { $0.source == "measured" }
      .sorted { face($0).content[0] < face($1).content[0] }
    let derived = phones.filter { $0.source != "measured" }
    try #require(!derived.isEmpty)
    return [try #require(measured.first), try #require(measured.last)] + derived
  }

  private static let table: WidgetSizes? = {
    let url = Bundle(for: Token.self).url(forResource: "pebble-tokens", withExtension: "json")
    guard let url, let data = try? Data(contentsOf: url),
      let tokens = try? JSONDecoder().decode(Tokens.self, from: data)
    else { return nil }
    return tokens.widget.sizes
  }()
}

struct WidgetPhone: Decodable, Sendable, CustomTestStringConvertible {
  let screen, source: String
  let small, medium, large, rectangular: WidgetSizes.Face
  var testDescription: String { screen }
}

private struct Tokens: Decodable {
  struct Widget: Decodable { let sizes: WidgetSizes }
  let widget: Widget
}

private final class Token {}
