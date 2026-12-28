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
  /// an open session counts as a feed too). `pump`: only a pump runs.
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
    for (family, standby) in [
      (WidgetFamily.systemSmall, false), (.systemSmall, true), (.systemMedium, false),
    ] {
      let faces = [(false, false), (true, false), (false, true)].map { running, pump in
        QuickLogFace(
          content: Self.content(running: running, pump: pump), now: Self.now, family: family,
          palette: standby ? .light : .clayLight, standby: standby)
      }
      for face in faces.dropFirst() {
        #expect(try render(faces[0], family) == render(face, family), "\(family) \(standby)")
        // Control: unredacted, each running fixture does show its Stop keys.
        #expect(
          try render(faces[0], family, redacted: false) != render(face, family, redacted: false))
      }
    }
  }

  private static let choices: [(LogButtonPreferences, [QuickLogWidgetLayout.Slot])] = [
    (LogButtonPreferences(), []), (LogButtonPreferences(hidden: [.pump]), []),
    (LogButtonPreferences(hidden: [.nursing, .pump]), []),
    (LogButtonPreferences(order: [.pump, .diaper, .bottle, .nursing]), []),
    // Edit Widget picks (#605): Pump first and Nursing off; then no timer key on Small.
    (
      LogButtonPreferences(),
      [.action(.pump), .action(.bottle), .off, .action(.wet), .action(.dirty)]
    ),
    (LogButtonPreferences(), [.action(.dirty), .action(.bottle), .off, .action(.wet)]),
  ]
  private static let states = [(false, false), (true, false), (false, true), (true, true)]

  /// Owner decision on #626 (comment 8007997333): while details are hidden, the chosen idle keys
  /// in order whatever runs. A chosen timer key controls its own timer: Stop only while it runs,
  /// never a second Start. An omitted timer has no key; it stops in the app. Pixels can't show
  /// intents.
  @Test(arguments: [true, false])
  func quickLogPlaceholderKeepsChosenKeysAndTheirOwnIntents(small: Bool) {
    for (preferences, slots) in Self.choices {
      let idle = QuickLogFace.layout(
        preferences, slots: slots, small: small, nursing: false, pumping: false, hidden: false)
      for (nursing, pumping) in Self.states {
        let rows = QuickLogFace.layout(
          preferences, slots: slots, small: small, nursing: nursing, pumping: pumping, hidden: true)
        #expect(rows == idle, "\(preferences) \(nursing) \(pumping)")
        let tiles = rows.joined()
        let actions = tiles.map { QuickLogFace.action($0, nursing: nursing, pumping: pumping) }
        #expect(actions.contains(.stopNursing) == (nursing && tiles.contains(.nursing)))
        #expect(actions.contains(.stopPumping) == (pumping && tiles.contains(.pump)))
        #expect(!(nursing && actions.contains(.startNursing)))
        #expect(!(pumping && actions.contains(.startPumping)))
      }
    }
    for (nursing, pumping) in Self.states {
      let rows = QuickLogFace.layout(
        LogButtonPreferences(), small: small, nursing: nursing, pumping: pumping, hidden: true)
      #expect(rows == [[.bottle, .mixed], [.nursing, .pump]])
    }
    // Pump hidden in Today with a pump running: no key added or displaced; Pump stops in the app.
    let pumpRunning = QuickLogFace.layout(
      LogButtonPreferences(hidden: [.pump]), small: small, nursing: false, pumping: true,
      hidden: true)
    #expect(pumpRunning == [[.bottle, .mixed], [.nursing]])
    // A custom Small pick without Nursing: a running feed adds no key while hidden.
    let picked = QuickLogFace.layout(
      LogButtonPreferences(), slots: Self.choices[4].1, small: true, nursing: true, pumping: false,
      hidden: true)
    #expect(picked == [[.pump, .bottle], [.wet]])
  }

  /// VoiceOver while hidden: a timer key says only its kind, the same idle or running.
  @Test func quickLogPlaceholderSpeechHidesTimerState() {
    let pairs: [(QuickLogAction, QuickLogAction)] = [
      (.startNursing, .stopNursing), (.startPumping, .stopPumping),
    ]
    for (start, stop) in pairs {
      let name = QuickLogFace.hiddenName(start)
      #expect(name != nil && name == QuickLogFace.hiddenName(stop))
      #expect(!(name ?? "").contains("Start") && !(name ?? "").contains("Stop"))
    }
    #expect(QuickLogFace.hiddenName(.wet) == nil && QuickLogFace.hiddenName(nil) == nil)
  }

  @Test func careTimesPlaceholderHidesRunningFeed() throws {
    for family: WidgetFamily in [.systemSmall, .systemMedium, .systemLarge] {
      for standby in [false, true] {
        let faces = [false, true].map { running in
          CareWidgetFace(
            content: Self.content(running: running), now: Self.now, family: family,
            palette: standby ? .light : .clayLight, standby: standby,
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
