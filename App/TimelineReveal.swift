import SwiftUI

/// When Today's days are built, when its scroll bar shows and how much blank space stands in for days not loaded.
struct TimelineReveal: Equatable {
  /// The days in the list: from which day on, and how many entries.
  struct Loaded: Equatable {
    let start: Date
    let entries: Int
  }

  /// What the list was told to show. Its content height follows a moment later.
  struct Layout: Equatable {
    var start: Date?
    var blank: CGFloat
  }

  enum Depth { case above, top, below, page }

  /// Where the list is. Scrolling publishes only a change of this.
  struct Place: Equatable {
    let depth: Depth
    /// The loaded days end less than two screens below the visible part.
    let nearEnd: Bool
    let height: CGFloat
    let content: CGFloat
    let layout: Layout

    /// `offset`: 0 at the top, negative while pulled down. `content`: everything in the list, with the blank space.
    init(offset: CGFloat, height: CGFloat, content: CGFloat, layout: Layout) {
      depth = offset < -1 ? .above : offset <= 1 ? .top : offset < height ? .below : .page
      nearEnd = content - layout.blank - (offset + height) < 2 * height
      self.height = height
      self.content = content
      self.layout = layout
    }
  }

  private(set) var showsDays = false
  private(set) var showsBar = false
  /// Goes up each time the bar becomes allowed.
  private(set) var barFlashes = 0
  private var rested = false
  /// The content height from before the list followed its newest layout.
  private var outdated: CGFloat?
  private var firstScreen: CGFloat = 0
  private var average: CGFloat?
  private var measuredStart: Date?

  /// Nothing of the days exists before `build` runs.
  @discardableResult
  func days<Days>(_ build: () -> Days) -> Days? { showsDays ? build() : nil }

  /// VoiceOver and Switch Control ask for the days without a scroll.
  mutating func showDays() { showsDays = true }

  /// Returns whether the next older days have to load. Rows change the content height all the time while scrolling,
  /// so nothing here keeps it: each change of this value groups the days again.
  mutating func scroll(from old: Place? = nil, to place: Place, loaded: Loaded?) -> Bool {
    guard place.height > 0 else { return false }
    switch place.depth {
    case .above: break
    case .top: (rested, showsBar) = (true, false)
    case .below, .page:
      if rested { showsDays = true }
      if showsDays, !showsBar, place.depth == .page {
        showsBar = true
        barFlashes += 1
      }
    }
    guard follows(place, after: old) else { return false }
    let end = place.content - place.layout.blank
    guard let loaded, loaded.start == place.layout.start else {
      if place.layout.start == nil { firstScreen = end }
      return false
    }
    if measuredStart != loaded.start, loaded.entries > 0 {
      measuredStart = loaded.start
      average = max(0, end - firstScreen) / CGFloat(loaded.entries)
    }
    return place.nearEnd
  }

  /// One screen until the days are measured, then the height the entries not loaded yet will need.
  func blank(unloaded: Int?, screen: CGFloat) -> CGFloat {
    guard showsDays, let unloaded else { return screen }
    guard unloaded > 0 else { return 0 }
    return average.map { $0 * CGFloat(unloaded) } ?? screen
  }

  private mutating func follows(_ place: Place, after old: Place?) -> Bool {
    if let old, old.layout != place.layout {
      // Days that went left their average height as blank space: the old height is still right.
      let went = (place.layout.start ?? .distantPast) > (old.layout.start ?? .distantFuture)
      outdated = went ? nil : old.content
    }
    if outdated != place.content { outdated = nil }
    return outdated == nil
  }
}
