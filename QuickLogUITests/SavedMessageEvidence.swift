import XCTest

/// Pictures of the saved message (`docs/design/saved-message-addendum.md`), one panel for each state on the boards
/// there. Only the real page shows it: the message pushes the page away under the finger, or Undo and Edit can't be
/// tapped, and a wrong entry stays in the log.
extension QuickLogScreenshotTests {
  private typealias Places = [String: CGRect]

  @MainActor
  func testSavedMessage() throws {
    let board = PanelBoard()
    let app = try launchSavedMessage(["-qaDayLineFixture", "YES", "-qaNow", "2026-12-15T15:00"])
    stopNursing(in: app)
    waitForBannerToClear(app)
    try captureSequence(in: app, on: board, line: true)
    try checkUndo(in: app)
    try checkEdit(in: app)

    let small = try launchSavedMessage(
      ["-qaDayLineFixture", "YES", "-qaNow", "2026-12-15T15:00", "-qaSmallPhone", "YES"])
    stopNursing(in: small)
    waitForBannerToClear(small)
    try captureSequence(in: small, on: board, line: false)

    let nursing = try launchNursing()
    try captureSequence(in: nursing, on: board, line: true)
    try board.attach(to: self, named: "saved-message-light")
  }

  @MainActor
  func testSavedMessageCases() throws {
    let board = PanelBoard()
    let buttons = #"{"order":["bottle","diaper","nursing","pump","growth"],"hidden":[]}"#
    let stored = Data(buttons.utf8).map { String(format: "%02x", $0) }.joined()
    let five = try launchSavedMessage(
      [
        "-qaDayLineFixture", "YES", "-qaNow", "2026-12-15T15:00", "-quickLogButtons",
        "<\(stored)>",
      ])
    stopNursing(in: five)
    waitForBannerToClear(five)
    let rest = try places(in: five)
    XCTAssertNotNil(rest["recentLine"])
    savePump(in: five)
    try assertSamePlaces(rest, in: five)
    try board.add(five, in: self, "five buttons")
    try captureRemoval(in: five, on: board)

    let nursing = try launchNursing(["-qaFailSaves", "YES"])
    try checkScrolled(in: nursing)
    try capturePages(in: nursing, on: board)
    try captureFailure(in: nursing, on: board)
    try captureLargestText(on: board)
    try board.attach(to: self, named: "saved-message-cases-light")
  }

  @MainActor
  private func launchSavedMessage(_ extra: [String]) throws -> XCUIApplication {
    let app = try launchOnFreshSimulator(
      arguments: ["-qaJournal", UUID().uuidString, "-qaInAppTimersOnly", "YES"] + Self.english
        + extra)
    XCTAssertTrue(app.buttons["logPump"].waitForExistence(timeout: Self.busyTimeout))
    return app
  }

  /// On the real clock: a feed that runs since a past date shows days of nursing and takes no Switch.
  @MainActor
  private func launchNursing(_ extra: [String] = []) throws -> XCUIApplication {
    let app = try launchSavedMessage(extra)
    logDiaper("Wet", in: app)
    startNursing("Left", in: app)
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
    return app
  }

  // MARK: Steps

  @MainActor
  private func captureSequence(
    in app: XCUIApplication, on board: PanelBoard, line: Bool
  ) throws {
    XCTAssertTrue(settled(app.buttons["logPump"], enabled: true))
    let rest = try places(in: app)
    XCTAssertEqual(rest["recentLine"] != nil, line)
    let words = element("recentLine", in: app)
    let before = line ? words.label : ""
    try board.add(app, in: self, "before")

    savePump(in: app)
    assertRightAboveLogButtons(in: app)
    try assertSamePlaces(rest, in: app)
    let first = line ? words.label : ""
    if line { XCTAssertNotEqual(first, before, "The line waits with the new entry") }

    savePump(in: app)
    try assertSamePlaces(rest, in: app)
    if line { XCTAssertNotEqual(words.label, first, "The line waits with the next entry") }
    try board.add(app, in: self, "saved")

    waitForBannerToClear(app)
    try assertSamePlaces(rest, in: app)
    try board.add(app, in: self, "after")
  }

  @MainActor
  private func checkUndo(in app: XCUIApplication) throws {
    let line = element("recentLine", in: app)
    let before = line.label
    let rest = try places(in: app)
    savePump(in: app)
    XCTAssertNotEqual(line.label, before)
    tapWhenEnabled(app.buttons["bannerUndo"])
    XCTAssertTrue(line.wait(for: \.label, toEqual: before, timeout: Self.busyTimeout))
    assertSaved("Entry removed from Timeline", in: app)
    try assertSamePlaces(rest, in: app)
  }

  /// The pump moves to an earlier time on the line while "Changes saved" stands.
  @MainActor
  private func checkEdit(in app: XCUIApplication) throws {
    savePump(in: app)
    let rest = try places(in: app)
    let line = element("recentLine", in: app)
    let before = line.screenshot().pngRepresentation
    tapWhenEnabled(app.buttons["bannerEdit"])
    for _ in 0..<4 { tapWhenEnabled(app.buttons["startedEarlier"]) }
    let done = app.buttons["entryDone"]
    tapWhenEnabled(done)
    XCTAssertTrue(done.waitForNonExistence(timeout: Self.busyTimeout))
    assertSaved("Changes saved", in: app)
    XCTAssertTrue(app.buttons["entryUndo"].wait(for: \.isHittable, toEqual: true, timeout: 3))
    XCTAssertTrue(app.buttons["bannerEdit"].isHittable)
    try assertSamePlaces(rest, in: app)
    XCTAssertNotEqual(line.screenshot().pngRepresentation, before, "The pump did not move")

    let words = line.label
    app.staticTexts["savedBanner"].swipeLeft()
    XCTAssertTrue(app.staticTexts["savedBanner"].waitForNonExistence(timeout: 3))
    XCTAssertEqual(line.label, words, "Dismiss changed the log")
  }

  // MARK: Cases

  @MainActor
  private func captureRemoval(in app: XCUIApplication, on board: PanelBoard) throws {
    app.showEntries()
    let row = timelineRow("Bottle, 120", in: app)
    revealRow(row, in: app)
    row.tap()
    tapWhenEnabled(app.buttons["entryDelete"])
    let undo = app.buttons["entryUndo"]
    XCTAssertTrue(undo.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(row.waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(app.buttons["bannerEdit"].exists, "Nothing is left to edit")
    try board.add(app, in: self, "removed")
    tapWhenEnabled(undo)
    XCTAssertTrue(row.waitForExistence(timeout: Self.busyTimeout), "Undo lost the entry")
    XCTAssertFalse(app.staticTexts["savedBanner"].exists)
  }

  @MainActor
  private func checkScrolled(in app: XCUIApplication) throws {
    drag(app.timelineList, from: 0.7, to: 0.4)
    let row = timelineRow("Diaper, wet", in: app)
    XCTAssertTrue(settled(row))
    let rest = try places(in: app)
    XCTAssertNotNil(rest["timelineRow"])
    switchSide(in: app)
    try assertSamePlaces(rest, in: app)
    app.showTop()
  }

  @MainActor
  private func capturePages(in app: XCUIApplication, on board: PanelBoard) throws {
    tapWhenEnabled(app.buttons["trendsTab"])
    XCTAssertTrue(app.buttons["addMeasurement"].waitForExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
    let trends = try places(in: app)
    XCTAssertNotNil(trends["trendsHeadline"])
    switchSide(in: app)
    try assertSamePlaces(trends, in: app)
    try board.add(app, in: self, "Trends")

    switchSide(in: app)
    tapWhenEnabled(app.buttons["bannerEdit"])
    let done = app.buttons["entryDone"]
    tapWhenEnabled(done)
    XCTAssertTrue(done.waitForNonExistence(timeout: Self.busyTimeout))

    openSettings(in: app)
    drag(app.scrollViews["settingsScroll"], from: 0.7, to: 0.3)
    openSettings("settingsLogButtons", in: app)
    XCTAssertTrue(
      app.navigationBars["Log buttons"].waitForExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
    XCTAssertTrue(settled(app.switches.firstMatch))
    let page = try places(in: app)
    XCTAssertNotNil(page["switch"])
    switchSide(in: app)
    try assertSamePlaces(page, in: app)
    try board.add(app, in: self, "Log buttons")
    tapWhenEnabled(app.buttons["todayTab"])
    waitForBannerToClear(app)
  }

  /// The next Stop fails. The next entry's message has its place under it, also after other pages were open.
  @MainActor
  private func captureFailure(in app: XCUIApplication, on board: PanelBoard) throws {
    XCTAssertTrue(settled(app.buttons["logPump"], enabled: true))
    let rest = try places(in: app)
    XCTAssertNotNil(rest["recentLine"])
    tapWhenEnabled(app.buttons["stopNursing"])
    let retry = app.buttons["failureRetry"]
    XCTAssertTrue(retry.waitForExistence(timeout: Self.busyTimeout), "Nothing says Stop failed")
    try assertSamePlaces(rest, in: app)
    try board.add(app, in: self, "failed Stop")
    savePump(in: app)
    assertRightAboveLogButtons(in: app)
    XCTAssertTrue(retry.isHittable)
    try assertSamePlaces(rest, in: app)
    tapWhenEnabled(retry)
    XCTAssertTrue(app.buttons["stopNursing"].waitForNonExistence(timeout: Self.busyTimeout))
    XCTAssertFalse(retry.exists)
  }

  @MainActor
  private func captureLargestText(on board: PanelBoard) throws {
    let app = try launchSavedMessage([
      Self.contentSizeArgument,
      UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
    ])
    reach(app.buttons["logNursing"], in: app.timelineList)
    startNursing("Left", in: app)
    XCTAssertTrue(app.buttons["stopNursing"].waitForExistence(timeout: Self.busyTimeout))
    waitForBannerToClear(app)
    // A switch would wrap its own button in other lines and change the tray's height.
    reach(app.buttons["logPump"], in: app.timelineList)
    XCTAssertTrue(settled(app.buttons["logPump"], enabled: true))
    let rest = try places(in: app)
    savePump(in: app)
    try assertSamePlaces(rest, in: app)
    for id in ["bannerUndo", "bannerEdit"] {
      XCTAssertTrue(app.buttons[id].wait(for: \.isHittable, toEqual: true, timeout: 3), id)
      XCTAssertLessThan(app.buttons[id].frame.maxY, app.dockTop, id)
    }
    try board.add(app, in: self, "largest text")
  }

  // MARK: Helpers

  @MainActor
  private func savePump(in app: XCUIApplication) {
    tapWhenEnabled(app.buttons["logPump"])
    let save = app.buttons["savePump"]
    tapWhenEnabled(save)
    XCTAssertTrue(save.waitForNonExistence(timeout: Self.busyTimeout))
    assertSaved("Pump saved", in: app)
    XCTAssertTrue(app.buttons["bannerUndo"].wait(for: \.isHittable, toEqual: true, timeout: 3))
    XCTAssertTrue(app.buttons["bannerEdit"].isHittable)
  }

  @MainActor
  private func assertRightAboveLogButtons(
    in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      element("logTray", in: app).frame.minY - app.buttons["bannerUndo"].frame.maxY, 24,
      accuracy: 1.5, file: file, line: line)
  }

  @MainActor
  private func switchSide(in app: XCUIApplication) {
    let button = app.buttons["switchSide"]
    let side = button.label.replacingOccurrences(of: "Switch", with: "Switched")
    tapWhenEnabled(button)
    assertSaved(side, in: app)
  }

  /// Everything a message could push away, as far as the page has it. From one snapshot: single queries outlast it.
  @MainActor
  private func places(in app: XCUIApplication) throws -> Places {
    let ids: Set = [
      "lastFeed", "runningFeed", "lastDiaper", "recentLine", "nextFeedEstimate", "logTray",
      "timelineDay", "timelineRow", "trendsRange", "trendsHeadline", "pinnedTray", "tabBar",
    ]
    var places: Places = [:]
    var open: [any XCUIElementSnapshot] = [try app.snapshot()]
    while let element = open.popLast() {
      let id =
        switch element.elementType {
        case .switch: "switch"
        case .tabBar: "tabBar"
        default: element.identifier
        }
      if ids.contains(id) || id == "switch", places[id] == nil { places[id] = element.frame }
      open += element.children.reversed()
    }
    return places
  }

  @MainActor
  private func assertSamePlaces(
    _ before: Places, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let now = try places(in: app)
    XCTAssertEqual(Set(now.keys), Set(before.keys), file: file, line: line)
    for (id, frame) in before {
      let moved = now[id] ?? .null
      XCTAssertEqual(moved.midX, frame.midX, accuracy: 1, id, file: file, line: line)
      XCTAssertEqual(moved.minY, frame.minY, accuracy: 1, id, file: file, line: line)
      // Its centered title names the side, so a switch changes its width.
      if id != "runningFeed" {
        XCTAssertEqual(moved.width, frame.width, accuracy: 1, id, file: file, line: line)
      }
      XCTAssertEqual(moved.height, frame.height, accuracy: 1, id, file: file, line: line)
    }
  }
}
