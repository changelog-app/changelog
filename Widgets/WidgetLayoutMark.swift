import SwiftUI

enum WidgetLayoutMark: Sendable {
  case obstacle, container, plot
}

struct WidgetLayoutMarkKey: PreferenceKey {
  struct Mark {
    let kind: WidgetLayoutMark
    let bounds: Anchor<CGRect>
    var textOrigins: [Anchor<CGPoint>] = []
    var container: Namespace.ID?
  }

  static var defaultValue: [Mark] { [] }

  static func reduce(value: inout [Mark], nextValue: () -> [Mark]) {
    value += nextValue()
  }
}

#if DEBUG
  struct WidgetPlotReading: Sendable {
    let band: CGRect
    let now: CGRect?
    let hours: [CGRect]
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

    func body(content: Content) -> some View {
      if !recordsLayout {
        content
      } else if kind == .container {
        content.environment(\.widgetLayoutContainer, container)
          .overlayPreferenceValue(Text.LayoutKey.self) { texts in
            Color.clear.anchorPreference(key: WidgetLayoutMarkKey.self, value: .bounds) {
              [
                .init(
                  kind: kind, bounds: $0, textOrigins: texts.map(\.origin), container: container)
              ]
            }
          }
      } else {
        content.transformAnchorPreference(key: WidgetLayoutMarkKey.self, value: .bounds) {
          $0.append(.init(kind: kind, bounds: $1, container: parentContainer))
        }
      }
    }

  }
#endif

extension View {
  func widgetLayoutMark(_ kind: WidgetLayoutMark) -> some View {
    #if DEBUG
      modifier(WidgetLayoutMarker(kind: kind))
    #else
      self
    #endif
  }
}
