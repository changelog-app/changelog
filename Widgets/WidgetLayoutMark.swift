import SwiftUI

enum WidgetLayoutMark: Sendable {
  case obstacle, container
}

struct WidgetLayoutMarkKey: PreferenceKey {
  struct Mark {
    let kind: WidgetLayoutMark
    let bounds: Anchor<CGRect>
  }

  static var defaultValue: [Mark] { [] }

  static func reduce(value: inout [Mark], nextValue: () -> [Mark]) {
    value += nextValue()
  }
}

#if DEBUG
  extension EnvironmentValues {
    @Entry var recordsWidgetLayout = false
  }

  private struct WidgetLayoutMarker: ViewModifier {
    @Environment(\.recordsWidgetLayout) private var recordsLayout
    let kind: WidgetLayoutMark

    func body(content: Content) -> some View {
      if recordsLayout {
        content.anchorPreference(key: WidgetLayoutMarkKey.self, value: .bounds) {
          [.init(kind: kind, bounds: $0)]
        }
      } else {
        content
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
