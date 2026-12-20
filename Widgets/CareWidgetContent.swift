import Core

enum CareWidgetContent {
  case empty, emptyDemo, unavailable, practiceUnavailable
  case ready(WidgetSnapshot)

  var practice: Bool {
    switch self {
    case .emptyDemo, .practiceUnavailable: true
    case .ready(let snapshot): snapshot.practice == true
    case .empty, .unavailable: false
    }
  }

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
