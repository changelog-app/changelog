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

  @Test func smallWidgetSelectsBeforeApplyingCustomOrder() {
    let custom = LogButtonPreferences(order: [.pump, .diaper, .bottle, .nursing])
    let idle = QuickLogWidgetLayout(
      preferences: custom, small: true, nursing: false, pumping: false)
    #expect(idle.rows == [[.wet, .dirty], [.bottle, .nursing]])
    let running = QuickLogWidgetLayout(
      preferences: custom, small: true, nursing: false, pumping: true)
    #expect(running.rows == [[.pump, .wet], [.bottle, .nursing]])

    for hidden: Set<LogButtonKind> in [[], [.pump]] {
      let layout = QuickLogWidgetLayout(
        preferences: LogButtonPreferences(hidden: hidden), small: true, nursing: false,
        pumping: true)
      #expect(layout.rows == [[.nursing, .bottle], [.wet, .pump]])
    }
  }

  /// Review 8002672856: a running pump left the redacted Small face (Dirty took its slot) and a
  /// user-hidden one left Medium, so its Stop was gone.
  @Test func redactedLayoutKeepsBothTimerKeysWhateverRuns() {
    let custom = LogButtonPreferences(order: [.pump, .diaper, .bottle, .nursing])
    let hidden = LogButtonPreferences(hidden: [.nursing, .pump])
    for preferences in [LogButtonPreferences(), hidden, custom] {
      for small in [true, false] {
        let rows = QuickLogWidgetLayout.redacted(preferences: preferences, small: small).rows
        #expect(rows.joined().contains(.nursing) && rows.joined().contains(.pump))
        #expect(rows.joined().count == Set(rows.joined()).count)
      }
    }
    #expect(
      QuickLogWidgetLayout.redacted(preferences: LogButtonPreferences(), small: true).rows
        == [[.nursing, .bottle], [.wet, .pump]])
  }
}
