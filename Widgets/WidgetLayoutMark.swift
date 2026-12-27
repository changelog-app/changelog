import SwiftUI

enum WidgetLayoutMark: Sendable {
  case obstacle, container, plot, plotObstacle, text, region
}

struct WidgetLayoutMarkKey: PreferenceKey {
  struct Mark {
    let kind: WidgetLayoutMark
    let bounds: Anchor<CGRect>
    var textOrigins: [Anchor<CGPoint>] = []
    var container: Namespace.ID?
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
      } else if kind == .container || kind == .plotObstacle || kind == .text {
        content.environment(
          \.widgetLayoutContainer, kind == .container ? container : parentContainer
        )
        .overlayPreferenceValue(Text.LayoutKey.self) { texts in
          Color.clear.anchorPreference(key: WidgetLayoutMarkKey.self, value: .bounds) {
            [
              .init(
                kind: kind, bounds: $0, textOrigins: texts.map(\.origin), container: container,
                element: element)
            ]
          }
        }
      } else {
        content.transformAnchorPreference(key: WidgetLayoutMarkKey.self, value: .bounds) {
          $0.append(.init(kind: kind, bounds: $1, container: parentContainer, element: element))
        }
      }
    }

  }
#endif

extension View {
  func widgetPlotOverlay(@ViewBuilder _ marks: () -> some View) -> some View {
    #if DEBUG
      overlay(alignment: .topLeading) { marks().allowsHitTesting(false) }
    #else
      self
    #endif
  }

  func widgetLayoutMark(_ kind: WidgetLayoutMark, _ element: String? = nil) -> some View {
    #if DEBUG
      modifier(WidgetLayoutMarker(kind: kind, element: element))
    #else
      self
    #endif
  }
}
