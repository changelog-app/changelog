import Foundation
import Testing

@testable import Core

struct QuickLogPreferencesTests {
  @Test func unreadableButtonRecordUsesDefaults() {
    #expect(LogButtonPreferences(stored: Data("not a record".utf8)) == LogButtonPreferences())
  }

  @Test func everyHiddenSet() throws {
    let kinds = LogButtonKind.allCases
    for mask in 0..<16 {
      let hidden = Set(kinds.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
      let preferences = LogButtonPreferences(hidden: hidden)
      let visible = mask == 15 ? kinds : kinds.filter { !hidden.contains($0) }
      #expect(preferences.rows().flatMap { $0 } == visible)
      #expect(preferences.rows().count == (visible.count <= 2 ? 1 : 2))
      if visible.count > 2 {
        #expect(preferences.rows().first == kinds.prefix(2).filter { visible.contains($0) })
      }
      #expect(LogButtonPreferences(stored: try preferences.encoded()) == preferences)
    }
  }

  @Test func customOrderAndHiddenStop() {
    var preferences = LogButtonPreferences()
    preferences.move(.nursing, to: 0)
    preferences.move(.pump, to: 2)
    preferences.toggle(.pump)
    #expect(preferences.rows() == [[.nursing, .bottle], [.diaper]])
    #expect(preferences.rows(running: [.pump]) == [[.nursing, .bottle], [.pump, .diaper]])
    preferences.toggle(.bottle)
    #expect(preferences.rows() == [[.nursing, .diaper]])
    preferences.toggle(.diaper)
    #expect(!preferences.canToggle(.nursing))
    preferences.toggle(.nursing)
    #expect(preferences.shown == [.nursing])
  }

  @Test func shortcutsSortAndKeepStopTimesWithRingOff() {
    var preferences = TimeShortcutPreferences()
    #expect(preferences.minutes == [5, 15, 30])
    #expect(preferences.ringMinutes(stopping: false) == [5, 15, 30])
    preferences.replace(at: 0, with: 90)
    preferences.replace(at: 1, with: 15)
    #expect(preferences.minutes == [15, 30, 90])
    preferences.ringEnabled = false
    #expect(preferences.ringMinutes(stopping: false).isEmpty)
    #expect(preferences.ringMinutes(stopping: true) == [15, 30, 90])
    #expect(TimeShortcutPreferences(stored: preferences.stored, ringEnabled: false) == preferences)
    #expect(TimeShortcutPreferences(stored: "5,5,10").minutes == [5, 15, 30])
  }

  @Test(arguments: ["", "5,15", "0,10,20", "1,2,180", "1,2,10,oops", "2,2,5,10", "1,,5,10"])
  func invalidShortcutsUseDefaults(stored: String) {
    #expect(TimeShortcutPreferences(stored: stored).minutes == [5, 15, 30])
  }

  @Test func customMinutesRoundTrip() {
    var preferences = TimeShortcutPreferences()
    preferences.replace(at: 0, with: 37)
    #expect(TimeShortcutPreferences(stored: preferences.stored).minutes == [15, 30, 37])
    preferences.replace(at: 0, with: 121)
    #expect(preferences.minutes == [15, 30, 37])
  }

  @Test func activeSessionsHoldDrawerPreferencesUntilBothEnd() {
    let initial = LogButtonPreferences()
    let changed = LogButtonPreferences(order: [.pump, .nursing], hidden: [.bottle])
    var lock = LogDrawerPreferenceLock()
    lock.track([.nursing], stored: initial)
    #expect(lock.resolve(changed) == initial)
    lock.track([.nursing, .pump], stored: changed)
    lock.track([.pump], stored: changed)
    #expect(lock.resolve(changed) == initial)
    lock.track([], stored: changed)
    #expect(lock.resolve(changed) == changed)
  }

  @Test func widgetDefaultsFollowSettingsOrder() {
    let custom = LogButtonPreferences(order: [.pump, .diaper, .bottle, .nursing])
    #expect(widgetRows(preferences: custom) == [[.pump, .mixed], [.bottle, .nursing]])
    #expect(widgetRows(small: false, preferences: custom) == widgetRows(preferences: custom))
    #expect(
      widgetRows([.off, .off, .off, .off], preferences: custom) == widgetRows(preferences: custom))
  }

  @Test(arguments: [true, false])
  func widgetDefaultHasOneMixedDiaperButton(small: Bool) {
    #expect(widgetRows(small: small) == [[.bottle, .mixed], [.nursing, .pump]])
    let noDiaper = LogButtonPreferences(hidden: [.diaper])
    #expect(widgetRows(small: small, preferences: noDiaper) == [[.bottle, .nursing], [.pump]])
    #expect(
      widgetRows([.action(.wet)], small: small, preferences: noDiaper)
        == [[.wet, .bottle], [.nursing, .pump]])
  }

  @Test func emptySlotsBesidePickedWetAndDirtyFollowTheDefault() {
    let picked: [QuickLogWidgetLayout.Slot] = [.action(.wet), .action(.dirty)]
    #expect(widgetRows(picked) == [[.wet, .dirty], [.bottle, .mixed]])
    #expect(
      widgetRows(picked, nursing: true, pumping: true) == [[.wet, .dirty], [.nursing, .pump]])
    #expect(widgetRows(picked, small: false) == [[.wet, .dirty, .bottle], [.mixed, .nursing]])
    #expect(
      widgetRows(picked, small: false, pumping: true)
        == [[.wet, .dirty, .bottle], [.mixed, .pump]])
  }

  @Test func widgetReservesExplicitChoicesBeforeFillingGaps() {
    let settings = LogButtonPreferences(hidden: [.pump])
    #expect(
      widgetRows(
        [.empty, .action(.bottle), .action(.pump), .action(.bottle)], preferences: settings)
        == [[.mixed, .bottle], [.pump]])
    #expect(widgetRows([.action(.dirty), .off, .action(.bottle), .off]) == [[.dirty, .bottle]])
    #expect(
      widgetRows([.action(.dirty), .off, .empty, .off, .action(.pump)], small: false)
        == [[.dirty, .bottle], [.pump]])
  }

  @Test func mediumFillsEmptySlotsAndKeepsOneStopAtCapacity() {
    let empty = Array(repeating: QuickLogWidgetLayout.Slot.empty, count: 5)
    #expect(widgetRows(empty, small: false) == [[.bottle, .mixed], [.nursing, .pump]])
    let ordered = [QuickLogWidgetLayout.Tile.pump, .dirty, .nursing, .wet, .bottle]
    #expect(
      widgetRows(ordered.map(QuickLogWidgetLayout.Slot.action), small: false, pumping: true)
        == [[.pump, .dirty, .nursing], [.wet, .bottle]])
  }

  @Test func widgetMakesRoomForStopsWithoutMovingSelectedTimers() {
    let four: [QuickLogWidgetLayout.Slot] = [
      .action(.wet), .action(.dirty), .action(.bottle), .action(.nursing),
    ]
    #expect(widgetRows(four) == [[.wet, .dirty], [.bottle, .nursing]])
    #expect(
      widgetRows(four, nursing: true, pumping: true) == [[.wet, .dirty], [.pump, .nursing]])
    let withPump: [QuickLogWidgetLayout.Slot] = [
      .action(.wet), .action(.dirty), .action(.bottle), .action(.pump),
    ]
    #expect(
      widgetRows(withPump, nursing: true, pumping: true) == [[.wet, .dirty], [.nursing, .pump]])
    let three: [QuickLogWidgetLayout.Slot] = [
      .action(.wet), .action(.dirty), .action(.bottle), .off,
    ]
    #expect(
      widgetRows(three, nursing: true, pumping: true) == [[.wet, .dirty], [.nursing, .pump]])
    let two: [QuickLogWidgetLayout.Slot] = [.action(.wet), .off, .off, .off]
    #expect(widgetRows(two, nursing: true, pumping: true) == [[.wet, .nursing], [.pump]])
  }

  private func widgetRows(
    _ slots: [QuickLogWidgetLayout.Slot] = [], small: Bool = true,
    preferences: LogButtonPreferences = .init(), nursing: Bool = false, pumping: Bool = false
  ) -> [[QuickLogWidgetLayout.Tile]] {
    QuickLogWidgetLayout(
      preferences: preferences, slots: slots, small: small, nursing: nursing, pumping: pumping
    ).rows
  }
}
