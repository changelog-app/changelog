import XCTest

private struct QuickLogBoardFailure: Error, CustomStringConvertible {
  let description: String
}

@MainActor
extension XCTestCase {
  enum QuickLogBoardPage: String, CaseIterable {
    case configured, confirmations
  }

  func boardArguments(_ page: QuickLogBoardPage, mode: String) -> [String] {
    widgetFaceArguments("idle", mode: mode) + ["-qaQuickLogBoard", page.rawValue]
  }

  func verifyQuickLogBoard(_ page: QuickLogBoardPage, in board: XCUIElement) throws {
    let pair = ["Log bottle", "Log wet diaper"]
    let four = pair + ["Log dirty diaper", "Start nursing"]
    func check(_ id: String, _ labels: [String], _ values: [String] = []) throws {
      let panel = board.descendants(matching: .any)["quick-log-panel-\(id)"]
      let buttons = panel.buttons.allElementsBoundByIndex
      let spoken = buttons.map { $0.value as? String ?? "" }
      let expected = values.isEmpty ? Array(repeating: "", count: labels.count) : values
      guard buttons.map(\.label) == labels, spoken == expected else {
        throw QuickLogBoardFailure(description: "\(id): \(buttons.map(\.label)), values: \(spoken)")
      }
      if id == "redacted" || id == "standby" {
        let visible = try renderedText(in: panel)
        guard !visible.localizedCaseInsensitiveContains("Logged") else {
          throw QuickLogBoardFailure(description: "\(id) showed a confirmation")
        }
      }
    }
    switch page {
    case .configured:
      try check("small-two", pair)
      try check(
        "stop", pair + ["Log dirty diaper", "Stop nursing, 12 minutes"],
        ["Logged", "Logged twice", "Logged", ""])
      try check("medium-two", ["Log bottle", "Start nursing"])
      try check("medium-four", four)
    case .confirmations:
      try check("repeat", four, ["Logged twice", "Logged", "Logged twice", ""])
      try check("redacted", pair)
      try check("standby", pair)
    }
  }
}
