import SwiftUI

/// Draws its content again each minute and nothing around it. For what shows how long ago something was.
struct EachMinute<Content: View>: View {
  private let store: QuickLogStore
  private let clock: () -> Date
  private let content: (Date) -> Content
  @State private var minute: Date

  init(
    store: QuickLogStore, clock: @escaping () -> Date = { .now },
    @ViewBuilder content: @escaping (Date) -> Content
  ) {
    self.store = store
    self.clock = clock
    self.content = content
    _minute = State(initialValue: Self.minute(of: clock()))
  }

  var body: some View {
    content(store.shownNow(tick: minute))
      // A `TimelineView` in a row of Today's list never stops laying it out.
      .task {
        while !Task.isCancelled {
          let now = clock()
          let current = Self.minute(of: now)
          if minute != current { minute = current }
          // An idle app's sleep may otherwise end seconds late.
          try? await Task.sleep(
            for: .seconds(current.addingTimeInterval(60).timeIntervalSince(now)), tolerance: .zero)
        }
      }
  }

  private static func minute(of date: Date) -> Date {
    let seconds = date.timeIntervalSinceReferenceDate
    return Date(timeIntervalSinceReferenceDate: (seconds / 60).rounded(.down) * 60)
  }
}

extension QuickLogStore {
  func shownNow(tick: Date) -> Date {
    #if DEBUG && targetEnvironment(simulator) && !CORE_APP_TESTS
      QAHooks.date(journalNow(tick: tick))
    #else
      journalNow(tick: tick)
    #endif
  }
}
