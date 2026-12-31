import SwiftUI
import Testing

@testable import Core

@MainActor
struct EachMinuteTests {
  @Test func aTickDrawsNothingAroundIt() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let store = QuickLogStore(
      journal: Journal(url: directory.appending(path: "events.jsonl")), publisher: .discarding)
    // The clock runs a day ahead, half a second before a full minute.
    let real = Date.now.timeIntervalSinceReferenceDate
    let ahead = 86_400 + 59.5 - real.truncatingRemainder(dividingBy: 60)
    let late: () -> Date = { .now + ahead }
    var rows = 0
    var shown: [Date] = []
    let list = List {
      Counted { rows += 1 }
      EachMinute(store: store, clock: late) { now in
        Counted { shown.append(now) }
      }
    }
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
    window.rootViewController = UIHostingController(rootView: list)
    window.isHidden = false
    window.layoutIfNeeded()
    let before = rows
    let clock = ContinuousClock()
    let limit = clock.now + .seconds(20)
    while Set(shown).count < 2, clock.now < limit { try await Task.sleep(for: .milliseconds(50)) }
    try await Task.sleep(for: .milliseconds(500))

    let minutes = Set(shown).sorted()
    #expect(minutes.count == 2)
    #expect(minutes.last?.timeIntervalSince(minutes[0]) == 60)
    #expect(minutes.last?.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) == 0)
    #expect(shown.count <= 4, "Asleep between two minutes")
    #expect(before > 0)
    #expect(rows == before)
  }
}

private struct Counted: View {
  let draw: () -> Void

  var body: some View {
    draw()
    return Text("Row")
  }
}
