import Testing

@testable import Core

struct QuickLogPreferencesTests {
  @Test func everyHiddenSet() {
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
      #expect(LogButtonPreferences(stored: preferences.stored) == preferences)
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
}
