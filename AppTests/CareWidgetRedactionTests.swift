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
  /// an open session counts as a feed too). `pump`: only a pump runs, the Small slot Dirty holds.
  private static func content(running: Bool, pump: Bool = false) -> CareWidgetContent {
    let start = CareEvent(date: now - 125 * 60, kind: .nursingStart(side: .left))
    var events = [CareEvent(date: now - 45 * 60, kind: .diaper(.wet)), start]
    if running || pump {
      events.append(CareEvent(date: now - 6 * 60, kind: .pumpStart))
    }
    if !running {
      events.append(CareEvent(date: now - 110 * 60, kind: .nursingStop(startID: start.id)))
    }
    return .ready(WidgetSnapshot(summary: Summary(events: events), generatedAt: now))
  }

  @Test func quickLogPlaceholderHidesRunningTimers() throws {
    for family: WidgetFamily in [.systemSmall, .systemMedium] {
      let faces = [(false, false), (true, false), (false, true)].map { running, pump in
        QuickLogFace(
          content: Self.content(running: running, pump: pump), now: Self.now, family: family,
          palette: .light)
      }
      for face in faces.dropFirst() {
        #expect(try render(faces[0], family) == render(face, family), "\(family)")
        // Control: unredacted, each running fixture does show its Stop keys.
        #expect(
          try render(faces[0], family, redacted: false) != render(face, family, redacted: false))
      }
    }
  }

  /// Review 8002672856: equal pixels can hide a wrong intent. The placeholder lost the Stop of a
  /// pump Small had no slot for and of a key the user hid. Each running timer keeps exactly its own
  /// Stop, whatever else runs; idle keys only start.
  @Test(arguments: [true, false])
  func quickLogPlaceholderKeepsEveryRunningStop(small: Bool) {
    for preferences in [LogButtonPreferences(), LogButtonPreferences(hidden: [.nursing, .pump])] {
      let tiles = QuickLogWidgetLayout.redacted(preferences: preferences, small: small).rows
      for (nursing, pumping) in [(false, false), (true, false), (false, true), (true, true)] {
        let stops = tiles.joined().compactMap {
          QuickLogFace.action($0, nursing: nursing, pumping: pumping)
        }.filter { $0 == .stopNursing || $0 == .stopPumping }
        let expected: [QuickLogAction] =
          (nursing ? [.stopNursing] : []) + (pumping ? [.stopPumping] : [])
        #expect(Set(stops) == Set(expected) && stops.count == expected.count, "\(preferences)")
      }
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
