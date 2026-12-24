import Foundation
import WidgetKit

struct CarePushHandler: WidgetPushHandler {
  func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
    let token = Self.token(pushInfo.token, placedKinds: widgets.map(\.kind))
    try? WidgetCredentials.stage(token: token)
  }

  static func token(_ token: Data, placedKinds: [String]) -> Data? {
    placedKinds.contains(CareWidgetFile.kind) || placedKinds.contains(CareWidgetFile.nextFeedKind)
      ? token : nil
  }
}
