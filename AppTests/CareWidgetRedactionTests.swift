import Core
import SwiftUI
import Testing
import WidgetKit

/// #626: on Home Screen and StandBy a privacy placeholder must not tell a running timer from an
/// idle one: no Stop fill, running chip, two-line Stop label, timer color or state-driven order.
@MainActor
struct CareWidgetRedactionTests {
  private static let now = Calendar.current.date(
    from: DateComponents(year: 2026, month: 1, day: 5, hour: 14, minute: 41))!

  /// Same diaper and the same nursing start; only the running state differs (feed totals match:
  /// an open session counts as a feed too).
  private static func content(running: Bool) -> CareWidgetContent {
    let start = CareEvent(date: now - 125 * 60, kind: .nursingStart(side: .left))
    var events = [CareEvent(date: now - 45 * 60, kind: .diaper(.wet)), start]
    if running {
      events.append(CareEvent(date: now - 6 * 60, kind: .pumpStart))
    } else {
      events.append(CareEvent(date: now - 110 * 60, kind: .nursingStop(startID: start.id)))
    }
    return .ready(WidgetSnapshot(summary: Summary(events: events), generatedAt: now))
  }

  @Test func quickLogPlaceholderHidesRunningTimers() throws {
    for family: WidgetFamily in [.systemSmall, .systemMedium] {
      let faces = [false, true].map { running in
        QuickLogFace(
          content: Self.content(running: running), now: Self.now, family: family, palette: .light)
      }
      #expect(try render(faces[0], family) == render(faces[1], family), "\(family)")
      // Control: unredacted, the running fixture does show its Stop keys.
      #expect(
        try render(faces[0], family, redacted: false) != render(faces[1], family, redacted: false))
    }
  }

  @Test func careTimesPlaceholderHidesRunningFeed() throws {
    for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge] {
      for standby in [false, true] {
        let faces = [false, true].map { running in
          CareWidgetFace(
            content: Self.content(running: running), now: Self.now, family: family,
            palette: .light, standby: standby,
            margins: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
        #expect(try render(faces[0], family) == render(faces[1], family), "\(family) \(standby)")
        #expect(
          try render(faces[0], family, redacted: false) != render(faces[1], family, redacted: false)
        )
      }
    }
  }

  /// The in-app widget frame from QAHooks, redacted like a locked device.
  private func render(
    _ face: some View, _ family: WidgetFamily, redacted: Bool = true
  ) throws -> Data {
    let width: CGFloat = family == .systemSmall ? 164 : 350
    let renderer = ImageRenderer(
      content: face.padding(16)
        .frame(width: width, height: family == .systemLarge ? 364 : 164)
        .background(PebblePalette.light.surfaceRaised)
        .redacted(reason: redacted ? .privacy : []))
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let pixels = try #require(image.dataProvider?.data)
    return pixels as Data
  }
}
