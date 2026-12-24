import Core

enum CareWidgetContent {
  case empty, emptyDemo, unavailable, practiceUnavailable, demoMode
  case ready(WidgetSnapshot)

  var practice: Bool {
    switch self {
    case .emptyDemo, .practiceUnavailable, .demoMode: true
    case .ready(let snapshot): snapshot.practice == true
    case .empty, .unavailable: false
    }
  }

  var isDemoSession: Bool {
    if case .demoMode = self { return true }
    return false
  }

  var modeLabel: String { isDemoSession ? "Demo" : "Practice" }

  var snapshot: WidgetSnapshot? {
    if case .ready(let snapshot) = self { return snapshot }
    return nil
  }

  var unavailable: Bool {
    switch self {
    case .unavailable, .practiceUnavailable: true
    default: false
    }
  }
}
