import UIKit
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func captureNursingSplits() throws {
    var trendsStates: [Palette: [UIImage]] = [:]
    for (size, suffix) in [
      (UIContentSizeCategory.large, "line"),
      (.accessibilityExtraExtraExtraLarge, "ax5"),
    ] {
      let app = try launchNursingSplitFixture("standard", size: size)
      var panels: [String: [Palette: UIImage]] = [:]
      func capture(_ name: String, in app: XCUIApplication) throws {
        try capturePalettes(app, named: "\(suffix) nursing split \(name)") { shot, mode in
          panels[name, default: [:]][mode] = shot.image
        }
      }

      let card = element("lastFeed", in: app)
      try revealNursingPanel(card, in: app)
      assertNursingSplit(card, total: 18, left: 10, right: "8 minutes")
      try capture("last feed", in: app)

      tapWhenEnabled(app.tabBars.buttons["Timeline"])
      let row = app.buttons.matching(identifier: "timelineRow").matching(
        NSPredicate(format: "label CONTAINS[c] %@", "Nursing, both sides")
      ).firstMatch
      try revealNursingPanel(row, in: app)
      assertNursingSplit(row, total: 18, left: 10, right: "8 minutes")
      try capture("timeline", in: app)
      tapWhenEnabled(row)
      try revealNursingEditor(in: app, allowScrolledSummary: suffix == "ax5") {
        try capture("editor summary", in: app)
      }
      try capture("editor", in: app)
      if suffix == "ax5" { try captureAX5Swipe(app) } else { try captureTrends(app) }

      app.terminate()
      let trayApp = try launchNursingSplitFixture("tray", size: size)
      let trayRow = element("lastNursing", in: trayApp)
      try revealNursingPanel(trayRow, in: trayApp)
      assertNursingSplit(trayRow, total: 6, left: 6, right: "under 1 minute")
      try capture("tray", in: trayApp)
      try captureTrendsStates(trayApp, ax5: suffix == "ax5", into: &trendsStates)
      trayApp.terminate()

      let names =
        ["timeline", "last feed", "tray", "editor"]
        + (suffix == "ax5" ? ["editor summary"] : [])
      for mode in [Palette.light, .dark] {
        let images = try names.map { name in
          try XCTUnwrap(panels[name]?[mode], "Missing \(mode) nursing split \(name) panel")
        }
        addNursingSplitBoard(images, named: "nursing-split-\(suffix)-\(mode)", mode: mode)
      }
    }
    addTrendsBoards(trendsStates, named: "trends-states", panels: 4)
  }

  @MainActor
  private func launchNursingSplitFixture(
    _ fixture: String, size: UIContentSizeCategory
  ) throws -> XCUIApplication {
    let clock = fixture == "standard" ? "2026-12-01T09:28" : "2026-12-01T10:00"
    let app = try launchOnFreshSimulator(
      arguments: [
        "-qaJournal", UUID().uuidString, "-qaNursingSplitFixture", fixture,
        "-qaNow", clock, "-AppleLanguages", "(en)", "-AppleLocale", "en_US@fw=mon",
        "-bottleVolumeUnit", fixture == "standard" ? "milliliters" : "fluidOunces",
        "-UIPreferredContentSizeCategoryName", size.rawValue, "-qaHoldRemovalUndo", "YES",
      ])
    let probe = element("qaProbe", in: app)
    XCTAssertTrue(probe.waitForExistence(timeout: Self.busyTimeout))
    let ax5 = size == .accessibilityExtraExtraExtraLarge
    XCTAssertTrue((probe.value as? String)?.contains("ax5=\(ax5);") == true)
    return app
  }

  @MainActor
  private func revealNursingPanel(_ item: XCUIElement, in app: XCUIApplication) throws {
    let scroll = app.journalScroll
    for _ in 0..<8 {
      let layout = try TodayLayout.settled(in: app)
      let bounds = layout.viewport
      let frame = item.exists ? item.frame : nil
      if let frame, !frame.isEmpty, bounds.contains(frame) { return }
      let limit = bounds.height * 0.31
      let offset = frame.map { bounds.midY - $0.midY } ?? -limit
      let travel = min(limit, max(-limit, offset))
      drag(
        scroll, from: layout.normalizedY(bounds.midY - travel / 2),
        to: layout.normalizedY(bounds.midY + travel / 2))
    }
    XCTFail("Nursing split panel is not fully visible: \(item)")
  }

  @MainActor
  private func assertNursingSplit(
    _ item: XCUIElement, total: Int, left: Int, right: String
  ) {
    let label = item.label.lowercased()
    var cursor = label.startIndex
    for part in [
      "nursing, both sides", "\(total) minutes total", "left \(left) minutes", "right \(right)",
    ] {
      guard let match = label[cursor...].range(of: part) else {
        return XCTFail("Expected \(part) in nursing summary: \(label)")
      }
      cursor = match.upperBound
    }
  }

  @MainActor
  private func revealNursingEditor(
    in app: XCUIApplication, allowScrolledSummary: Bool, captureSummary: () throws -> Void
  ) throws {
    let window = app.frame
    let viewport = nursingEditorViewport(app, window: window)
    let identifiers = [
      "nursingSplitEditor", "nursingStretch-0", "nursingStretch-1", "nursingStretch-2",
    ]
    var read: Set<String> = []
    var heights: [String: CGFloat] = [:]
    var scrollSummary = false
    for _ in 0..<8 {
      let nodes = try nursingEditorNodes(identifiers, in: app)
      let rows = nodes.compactMap { $0 }
      for row in rows { heights[row.identifier] = row.frame.height }
      let hadSummary = read.contains(identifiers[0])
      assertNursingEditorLabels(nodes, in: viewport, read: &read)
      if allowScrolledSummary, !hadSummary, read.contains(identifiers[0]) {
        try captureSummary()
      }
      let combined = rows.reduce(CGRect.null) { $0.union($1.frame) }
      let viewTooShort =
        heights.values.reduce(0, +) > viewport.height
        || rows.count == identifiers.count && combined.height > viewport.height
      // At AX5, keep all stretches in the image even if the summary needs its own scroll position.
      scrollSummary = scrollSummary || allowScrolledSummary && viewTooShort
      let targets =
        if !scrollSummary { nodes[...] } else if read.contains(identifiers[0]) {
          nodes.dropFirst()
        } else {
          nodes.prefix(1)
        }
      let block = targets.compactMap { $0?.frame }
      let targetRect = block.reduce(CGRect.null) { $0.union($1) }
      let captured = block.count == targets.count && viewport.contains(targetRect)
      if captured, read.count == identifiers.count {
        XCTAssertEqual(
          block.map(\.midY), block.map(\.midY).sorted(), "Stretches read oldest first")
        return
      }
      let limit = viewport.height * 0.33
      let offset =
        if block.count == targets.count {
          viewport.midY - targetRect.midY
        } else {
          nodes.last.flatMap { $0 } != nil ? limit : -limit
        }
      let travel = min(limit, max(-limit, offset))
      let startY = (viewport.midY - travel / 2 - window.minY) / window.height
      let endY = (viewport.midY + travel / 2 - window.minY) / window.height
      drag(app, from: startY, to: endY)
    }
    XCTFail("The editor did not show all three nursing stretches in the capture")
  }

  @MainActor
  private func nursingEditorNodes(
    _ identifiers: [String], in app: XCUIApplication
  ) throws -> [(any XCUIElementSnapshot)?] {
    let tree = try app.snapshot()
    return identifiers.map { identifier in
      snapshotNode(tree) {
        $0.identifier == identifier && !$0.label.isEmpty && !$0.frame.isEmpty
      }
    }
  }

  @MainActor
  private func nursingEditorViewport(_ app: XCUIApplication, window: CGRect) -> CGRect {
    let navigation = app.navigationBars["Edit entry"]
    XCTAssertTrue(navigation.waitForExistence(timeout: Self.busyTimeout))
    XCTAssertTrue(settled(navigation))
    let top = navigation.frame.maxY
    return CGRect(x: window.minX, y: top, width: window.width, height: window.maxY - top - 24)
  }

  @MainActor
  private func assertNursingEditorLabels(
    _ nodes: [(any XCUIElementSnapshot)?], in viewport: CGRect, read: inout Set<String>
  ) {
    let labels = [
      "nursing, both sides, 18 minutes total. left 10 minutes. right 8 minutes.",
      "left, 9:10 am to 9:16 am, 6 minutes.",
      "right, 9:16 am to 9:24 am, 8 minutes.",
      "left, 9:24 am to 9:28 am, 4 minutes.",
    ]
    for (node, expected) in zip(nodes, labels) {
      guard let node, viewport.contains(node.frame), read.insert(node.identifier).inserted else {
        continue
      }
      let spoken = node.label.lowercased().split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
      XCTAssertEqual(spoken, expected)
    }
  }

  @MainActor
  func addNursingSplitBoard(_ panels: [UIImage], named name: String, mode: Palette) {
    let source = panels[0].size
    let width: CGFloat = 600
    let panel = CGSize(width: width, height: (source.height * width / source.width).rounded())
    let gap: CGFloat = 6
    let rows = CGFloat((panels.count + 1) / 2)
    let size = CGSize(width: panel.width * 2 + gap, height: (panel.height + gap) * rows - gap)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1  // Render board pixels once, not at the simulator's device scale.
    let board = UIGraphicsImageRenderer(size: size, format: format).image { context in
      UIColor(white: mode == .light ? 0.82 : 0.18, alpha: 1).setFill()
      context.fill(CGRect(origin: .zero, size: size))
      for (index, image) in panels.enumerated() {
        let origin = CGPoint(
          x: CGFloat(index % 2) * (panel.width + gap),
          y: CGFloat(index / 2) * (panel.height + gap))
        image.draw(in: CGRect(origin: origin, size: panel))
      }
    }
    let attachment = XCTAttachment(image: board)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
