import SwiftUI
import WidgetKit

@main
struct ChangelogControls: WidgetBundle {
  var body: some Widget {
    LogBottleControl()
    NursingControl()
    DiaperControl()
  }
}

private struct NursingControl: ControlWidget {
  private struct Provider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool { NursingRunningFlag.isRunning }
  }

  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: NursingRunningFlag.kind, provider: Provider()) { isRunning in
      ControlWidgetToggle("Nursing", isOn: isRunning, action: NursingControlIntent()) { isOn in
        Label(isOn ? "On" : "Off", image: "glyph-nurse")
      }
    }
    .displayName("Nursing")
    .description("Start or stop a nursing feed.")
  }
}

private struct DiaperControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    AppIntentControlConfiguration(
      kind: "com.kivarsha.changelog.log-diaper", intent: DiaperControlConfiguration.self
    ) { configuration in
      let action = configuration.action
      ControlWidgetButton(action: action ?? LogDiaperControlIntent()) {
        Label(title(for: configuration.kind), image: "glyph-diaper")
      }
      .disabled(action == nil)
    }
    .displayName("Log diaper")
    .description("Choose a diaper kind to log with one press.")
  }

  private func title(for kind: DiaperKindOption?) -> LocalizedStringKey {
    switch kind {
    case .wet: "Wet diaper"
    case .dirty: "Dirty diaper"
    case .mixed: "Mixed diaper"
    case nil: "Choose diaper kind"
    }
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
