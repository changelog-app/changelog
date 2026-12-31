import Core
import SwiftUI

/// Ticks on each full local hour. A tick of the whole app draws Today's list again, so it can't be the minute's.
struct EveryHour: TimelineSchedule {
  var calendar = Calendar.autoupdatingCurrent

  func entries(from date: Date, mode: Mode) -> some Sequence<Date> {
    sequence(first: TimelineHour(containing: date, calendar: calendar).start) {
      TimelineHour(containing: $0, calendar: calendar).end
    }
  }
}
