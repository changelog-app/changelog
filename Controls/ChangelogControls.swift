import SwiftUI
import WidgetKit

@main
struct ChangelogControls: WidgetBundle {
  var body: some Widget {
    LogBottleControl()
  }
}

private struct LogBottleControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "com.kivarsha.changelog.log-bottle") {
      ControlWidgetButton(action: LogBottleIntent()) {
        Label("Log bottle", image: "glyph-bottle")
      }
    }
    .displayName("Log bottle")
    .description("Log a bottle without an amount.")
  }
}
