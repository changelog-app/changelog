import SwiftUI
import WidgetKit

enum CareWidgetPrivacy {
  static func redacts(_ family: WidgetFamily) -> Bool {
    switch family {
    case .accessoryCircular, .accessoryRectangular, .accessoryInline: false
    default: true
    }
  }
}

extension View {
  func carePrivacy(_ family: WidgetFamily) -> some View {
    privacySensitive(CareWidgetPrivacy.redacts(family))
  }
}
