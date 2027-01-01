import Foundation
import Testing

@testable import Core

struct TimelineRevealTests {
  private typealias Reveal = TimelineReveal
  private static let screen: CGFloat = 600
  private static let newest = Date(timeIntervalSince1970: 1_767_268_800)
  private static let older = newest - 14 * 86_400

  /// The list at `offset`, with `days` points of days below a first screen of its own.
  private static func place(
    _ offset: CGFloat, height: CGFloat = screen, days: CGFloat = 0, start: Date? = nil,
    blank: CGFloat = screen
  ) -> Reveal.Place {
    Reveal.Place(
      offset: offset, height: height, content: screen + days + blank,
      layout: .init(start: start, blank: blank))
  }

  private static func revealed() -> Reveal {
    var reveal = Reveal()
    _ = reveal.scroll(to: place(0), loaded: nil)
    _ = reveal.scroll(to: place(2), loaded: nil)
    return reveal
  }

  /// The days follow in the list: `entries` of them, `days` points high.
  private static func load(
    _ reveal: inout Reveal, _ start: Date, entries: Int, days: CGFloat, blank: CGFloat = screen,
    offset: CGFloat = 2
  ) -> Bool {
    reveal.scroll(
      to: place(offset, days: days, start: start, blank: blank),
      loaded: .init(start: start, entries: entries))
  }

  @Test func nothingIsBuiltBeforeTheFirstScroll() {
    var reveal = Reveal()
    var built = 0
    // Not laid out, first layout off its place, rest, a taller first row, a message, a pull down.
    let places = [
      Self.place(0, height: 0), Self.place(40, height: 0), Self.place(40), Self.place(0),
      Self.place(1), Self.place(0, days: 80), Self.place(0, height: 520), Self.place(-60),
      Self.place(0),
    ]
    for place in places {
      let loadsOlder = reveal.scroll(to: place, loaded: nil)
      #expect(!loadsOlder)
      reveal.days { built += 1 }
    }
    #expect(built == 0)
  }

  @Test func theFirstScrollBuildsTheDaysAndTheyStay() {
    var reveal = Self.revealed()
    var built = 0
    reveal.days { built += 1 }
    #expect(built == 1)
    for offset in [900, 0, -60, 0] as [CGFloat] {
      _ = reveal.scroll(to: Self.place(offset), loaded: nil)
      #expect(reveal.showsDays)
    }
    #expect(!Reveal().showsDays, "As after an erase")
  }

  @Test func showEntriesNeedsNoScroll() {
    var reveal = Reveal()
    reveal.showDays()
    let days = reveal.days { "built" }
    #expect(days == "built")
    #expect(!reveal.showsBar)
  }

  @Test func theBarComesAfterAScreenAndGoesAtTheTop() {
    var reveal = Self.revealed()
    let steps: [(offset: CGFloat, shows: Bool)] = [
      (0, false), (300, false), (599, false), (600, true), (300, true), (2, true), (1, false),
      (300, false), (700, true),
    ]
    for step in steps {
      _ = reveal.scroll(to: Self.place(step.offset), loaded: nil)
      #expect(reveal.showsBar == step.shows, "\(step.offset)")
    }
    #expect(reveal.barFlashes == 2)
  }

  @Test func olderDaysLoadUntilTwoScreensAreAhead() {
    var reveal = Self.revealed()
    // Visible down to 602; days end at 600 + `days`.
    let first = Self.load(&reveal, Self.newest, entries: 2, days: 600)
    #expect(first)
    let second = Self.load(&reveal, Self.older, entries: 4, days: 1_100)
    #expect(second)
    let third = Self.load(&reveal, Self.older - 1, entries: 9, days: 1_900)
    #expect(!third)
    let fourth = Self.load(&reveal, Self.older - 1, entries: 9, days: 1_900, offset: 1_300)
    #expect(fourth)
  }

  @Test func theHeightFromBeforeALoadIsIgnored() {
    var reveal = Self.revealed()
    let first = Self.load(&reveal, Self.newest, entries: 10, days: 1_000)
    #expect(first)
    // The list has the new days, but still reports the height without them.
    let old = Self.place(2, days: 1_000, start: Self.newest)
    let stale = Self.place(2, days: 1_000, start: Self.older)
    let loaded = Reveal.Loaded(start: Self.older, entries: 20)
    let early = reveal.scroll(from: old, to: stale, loaded: loaded)
    #expect(!early)
    #expect(reveal.blank(unloaded: 10, screen: Self.screen) == 1_000)
    let late = reveal.scroll(
      from: stale, to: Self.place(2, days: 3_000, start: Self.older), loaded: loaded)
    #expect(!late)
    #expect(reveal.blank(unloaded: 10, screen: Self.screen) == 1_500)
  }

  @Test func rowsMeasuredWhileScrollingChangeNothing() {
    var reveal = Self.revealed()
    _ = Self.load(&reveal, Self.newest, entries: 10, days: 3_000)
    let before = reveal
    _ = reveal.scroll(
      from: Self.place(2, days: 3_000, start: Self.newest),
      to: Self.place(300, days: 3_006, start: Self.newest),
      loaded: .init(start: Self.newest, entries: 10))
    #expect(reveal == before)
  }

  @Test func blankSpaceStandsInForDaysNotLoaded() {
    var reveal = Reveal()
    #expect(reveal.blank(unloaded: nil, screen: Self.screen) == Self.screen)
    reveal = Self.revealed()
    #expect(reveal.blank(unloaded: 500, screen: Self.screen) == Self.screen, "Not measured yet")
    #expect(reveal.blank(unloaded: 0, screen: Self.screen) == 0, "Short log")

    // Sparse: 100 points for each entry. Dense days after that lower the average.
    _ = Self.load(&reveal, Self.newest, entries: 10, days: 1_000)
    #expect(reveal.blank(unloaded: 500, screen: Self.screen) == 50_000)
    _ = Self.load(&reveal, Self.older, entries: 110, days: 6_600, blank: 50_000)
    #expect(reveal.blank(unloaded: 400, screen: Self.screen) == 24_000)

    // A delete and its Undo change the days, not the average.
    _ = Self.load(&reveal, Self.older, entries: 109, days: 6_540, blank: 24_000)
    _ = Self.load(&reveal, Self.older, entries: 110, days: 6_600, blank: 24_000)
    #expect(reveal.blank(unloaded: 400, screen: Self.screen) == 24_000)
    #expect(reveal.blank(unloaded: 0, screen: Self.screen) == 0)
  }

  /// At the top older days go again, and the list is as high as before.
  @Test func daysThatGoLeaveTheirHeight() {
    var reveal = Self.revealed()
    _ = Self.load(&reveal, Self.newest, entries: 10, days: 2_000)
    _ = Self.load(&reveal, Self.older, entries: 30, days: 6_000, blank: 18_000)
    let blank = reveal.blank(unloaded: 70, screen: Self.screen)
    let after = reveal.blank(unloaded: 90, screen: Self.screen)
    #expect(2_000 + after == 6_000 + blank)

    let loaded = Reveal.Loaded(start: Self.newest, entries: 10)
    let rest = Self.place(0, days: 2_000, start: Self.newest, blank: after)
    let atRest = reveal.scroll(
      from: Self.place(0, days: 6_000, start: Self.older, blank: blank), to: rest, loaded: loaded)
    #expect(!atRest)
    #expect(reveal.blank(unloaded: 90, screen: Self.screen) == after)
    // The height is the same as before the days went. Scrolling down still loads them again.
    let scrolling = reveal.scroll(
      from: rest, to: Self.place(900, days: 2_000, start: Self.newest, blank: after),
      loaded: loaded)
    #expect(scrolling)
  }

  @Test func blankSpaceIsNeverNegative() {
    var reveal = Self.revealed()
    _ = Self.load(&reveal, Self.newest, entries: 10, days: -50)
    #expect(reveal.blank(unloaded: 500, screen: Self.screen) == 0)
  }
}
