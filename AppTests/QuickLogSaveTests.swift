import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import Core

/// A new entry shows at once, however long the log is. Counts what a save does, not how long it takes.
@MainActor
struct QuickLogSaveTests {
  private func withStore(
    readBack: (@Sendable (URL, UInt64) throws -> Data)? = nil,
    _ test: @MainActor (QuickLogStore) async throws -> Void
  ) async throws {
    try await CareShortcutsTests.withEnvironment(readBack: readBack) { env, _ in
      let store = QuickLogStore(journal: env.journal, publisher: .discarding)
      await store.refresh()
      try await test(store)
    }
  }

  private nonisolated static func suffix(_ url: URL, _ offset: UInt64) throws -> Data {
    try Data(contentsOf: url).dropFirst(Int(offset))
  }

  /// Once to check and write, once for everything the screen and the widgets show after it.
  @Test(arguments: [
    CareEvent.Kind.bottle(amount: nil), .diaper(.wet), .nursingStart(side: .left),
    .pump(amount: nil, duration: nil),
  ])
  func aSaveReadsTheWholeLogTwice(kind: CareEvent.Kind) async throws {
    try await withStore { store in
      try #require(await store.save(.diaper(.dirty)))
      let before = await store.journal.reads
      #expect(await store.save(kind))
      #expect(await store.journal.reads == before + 2)

      let entry = try #require(store.entries.first)
      let removal = await store.journal.reads
      if !entry.value.isRunning {
        #expect(await store.correct(entry.id, replacement: nil, expecting: entry.value))
        #expect(await store.journal.reads == removal + 2)
      }
    }
  }

  /// Nothing waits between the entry, its message and the buttons: the screen is drawn once for all of them. And none
  /// of it comes before the entry was read back from the disk.
  @Test func entryMessageAndButtonsComeInOneUpdate() async throws {
    let verified = Mutex(0)
    let readBack: @Sendable (URL, UInt64) throws -> Data = { url, offset in
      verified.withLock { $0 += 1 }
      return try Self.suffix(url, offset)
    }
    try await withStore(readBack: readBack) { store in
      let event = CareEvent(kind: .bottle(amount: nil))
      let update = await withCheckedContinuation { (shown: CheckedContinuation<Update, Never>) in
        withObservationTracking {
          _ = store.entries
        } onChange: {
          let verified = verified.withLock { $0 }
          // The entries change right after this. The next turn of the main thread sees the whole update.
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              shown.resume(
                returning: Update(
                  verified: verified, entries: store.entries.map(\.id), banner: store.banner,
                  phase: store.phase))
            }
          }
        }
        Task { _ = await store.save(event) }
      }
      #expect(
        update
          == Update(verified: 1, entries: [event.id], banner: .saved(event), phase: .ready))
    }
  }

  @Test func aSecondLogDuringASaveIsNeverThereTwiceOrHalf() async throws {
    try await withStore { store in
      let (wet, bottle) = (CareEvent(kind: .diaper(.wet)), CareEvent(kind: .bottle(amount: nil)))
      async let first = store.save(wet)
      async let second = store.save(bottle)
      let results = await [first, second]
      #expect(results.count(where: \.self) == 1)
      #expect(store.entries.count == 1 && store.phase == .ready)
      #expect(await store.save(results[0] ? bottle : wet))
      #expect(await !store.save(wet))
      #expect(Set(store.entries.map(\.id)) == [wet.id, bottle.id] && store.entries.count == 2)
      let stored = try await store.journal.load()
      #expect(stored.count == 2)
    }
  }

  @Test func aLogThatCannotBeReadAfterTheSaveSaysSo() async throws {
    let breaksAfter: @Sendable (URL, UInt64) throws -> Data = { url, offset in
      let stored = try Self.suffix(url, offset)
      try Data("invalid\n".utf8).write(to: url)
      return stored
    }
    try await withStore(readBack: breaksAfter) { store in
      #expect(await store.save(.diaper(.wet)))
      #expect(store.entries.isEmpty && store.phase == .unavailable)
      #expect(store.banner == .unreadable && store.savedCount == 1)
      #expect(store.failures.isEmpty)
    }
  }

  /// Today's list around these controls is the slow part of the screen.
  @Test func aSaveThatStartsOrEndsDrawsOnlyItsControls() async throws {
    try await withStore { store in
      try #require(await store.save(.diaper(.wet)))
      let id = try #require(store.entries.first).id
      var (rows, enabled) = (0, [Bool]())
      let list = List {
        Counted { rows += 1 }
          .modifier(SwipeToDelete(id: id, store: store) {})
        EnabledProbe { enabled.append($0) }.modifier(OffWhileSaving(store: store))
      }
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
      window.rootViewController = UIHostingController(rootView: list)
      window.isHidden = false
      window.layoutIfNeeded()
      let before = rows
      for phase in [QuickLogStore.Phase.working, .ready] {
        store.phase = phase
        try await Task.sleep(for: .milliseconds(200))
      }
      #expect(before > 0 && rows == before)
      #expect(enabled == [true, false, true])
    }
  }

  private struct Update: Equatable {
    let verified: Int
    let entries: [UUID]
    let banner: QuickLogStore.Banner?
    let phase: QuickLogStore.Phase
  }
}

private struct Counted: View {
  let draw: () -> Void

  var body: some View {
    draw()
    return Text("Row")
  }
}

private struct EnabledProbe: View {
  let draw: (Bool) -> Void
  @Environment(\.isEnabled) private var enabled

  var body: some View {
    draw(enabled)
    return Text("Button")
  }
}
