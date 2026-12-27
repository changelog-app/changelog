import SwiftUI

/// Nothing outside may touch a `region`. A `mark` is drawn in one: marks may touch each other, other text may not.
enum WidgetLayoutMark: Sendable {
  case obstacle, container, plot, text, region, mark
}

struct WidgetLayoutMarkKey: PreferenceKey {
  struct Mark {
    let kind: WidgetLayoutMark
    let bounds: Anchor<CGRect>
    var textOrigins: [Anchor<CGPoint>] = []
    var container: Namespace.ID?
    var parent: Namespace.ID?
    var element: String?
  }

  static var defaultValue: [Mark] { [] }

  static func reduce(value: inout [Mark], nextValue: () -> [Mark]) {
    value += nextValue()
  }
}

#if DEBUG
  struct WidgetPlotReading: Sendable {
    let band: CGRect
    let now: ClosedRange<Double>?
    let hours: [ClosedRange<Double>]
  }

  extension EnvironmentValues {
    @Entry var recordsWidgetLayout = false
    @Entry var recordWidgetPlot: (@Sendable (WidgetPlotReading) -> Void)?
    @Entry fileprivate var widgetLayoutContainer: Namespace.ID?
  }

  private struct WidgetLayoutMarker: ViewModifier {
    @Environment(\.recordsWidgetLayout) private var recordsLayout
    @Environment(\.widgetLayoutContainer) private var parentContainer
    @Namespace private var container
    let kind: WidgetLayoutMark
    let element: String?

    func body(content: Content) -> some View {
      if !recordsLayout {
        content
      } else if kind == .obstacle || kind == .plot {
        content.transformAnchorPreference(key: WidgetLayoutMarkKey.self, value: .bounds) {
          $0.append(.init(kind: kind, bounds: $1, parent: parentContainer, element: element))
        }
      } else {
        content.environment(
          \.widgetLayoutContainer, kind == .text ? parentContainer : container
        )
        .overlayPreferenceValue(Text.LayoutKey.self) { texts in
          Color.clear.anchorPreference(key: WidgetLayoutMarkKey.self, value: .bounds) {
            [
              .init(
                kind: kind, bounds: $0, textOrigins: texts.map(\.origin), container: container,
                parent: parentContainer, element: element)
            ]
          }
        }
      }
    }

  }
#endif

extension View {
  func widgetLayoutMark(_ kind: WidgetLayoutMark, _ element: String? = nil) -> some View {
    #if DEBUG
      modifier(WidgetLayoutMarker(kind: kind, element: element))
    #else
      self
    #endif
  }
}
