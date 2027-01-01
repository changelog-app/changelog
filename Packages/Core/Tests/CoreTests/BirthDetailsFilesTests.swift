#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// Birth date and sex in the real files. A catch-up writes three: birth details, the journal, the
  /// position. The app can end between any two.
  struct BirthDetailsFilesTests {
    /// How many of the three were written.
    static let writes = 0...3

    private let store = RealStore()
    private let logID = UUID()

    private func date(_ day: Int) -> BirthDate? {
      BirthDate(text: "2025-11-" + (day < 10 ? "0" : "") + "\(day)")
    }

    /// Nil: not there yet.
    private func files(_ phone: SharedPhone) throws -> [(url: URL, bytes: Data?)] {
      let folder = phone.url.deletingLastPathComponent()
      let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      let position = names.first { $0.hasPrefix("live-log-") }
      let urls = [
        folder.appendingPathComponent("birth-details.json"), phone.url,
        folder.appendingPathComponent(try #require(position)),
      ]
      return urls.map { ($0, try? Data(contentsOf: $0)) }
    }

    private func put(_ files: [(url: URL, bytes: Data?)]) throws {
      for (url, bytes) in files {
        if let bytes {
          try bytes.write(to: url)
        } else if FileManager.default.fileExists(atPath: url.path) {
          try FileManager.default.removeItem(at: url)
        }
      }
    }

    @Test(arguments: writes, [0, 150])
    func stoppedCatchUpEndsLikeAWholeOne(written: Int, offlineChanges: Int) async throws {
      try await withJournalFile { first in
        try await withJournalFile { second in
          let mine = try await SharedPhone(at: first, store: store, logID: logID)
          let theirs = try await SharedPhone(at: second, store: store, logID: logID)
          try await mine.log(-60, .diaper(.wet))
          for phone in [mine, theirs] { try await phone.live.synchronize() }

          try await theirs.log(-30, .bottle(amount: nil))
          try await theirs.journal.changeBirthDetails(.birthDate(date(6)))
          try await theirs.live.synchronize()
          for number in 0..<offlineChanges / 2 {
            try await mine.journal.changeBirthDetails(.birthDate(date(number % 28 + 1)))
            try await mine.journal.changeBirthDetails(
              .sex(number.isMultiple(of: 2) ? .male : .female))
          }

          let before = try files(mine)
          try await mine.live.synchronize(readsOnly: true)
          let after = try files(mine)
          for (old, new) in zip(before, after) { #expect(old.bytes != new.bytes) }
          try put(Array(after.prefix(written)) + Array(before.dropFirst(written)))

          let opened = try mine.restarted(store)
          try await opened.live.synchronize()
          try await theirs.live.synchronize()
          // Sent again after another stop, before its answer was kept.
          try put(Array(after))
          let again = try mine.restarted(store)
          try await again.live.synchronize()
          try await theirs.live.synchronize()

          #expect(await store.log.count == (offlineChanges == 0 ? 2 : 3))
          let log = await store.details.details.values
          #expect(log.birthDate != nil && (log.sex == .male) == (offlineChanges > 0))
          try await withJournalFile { third in
            let new = try await SharedPhone(at: third, store: store, logID: logID)
            try await new.live.synchronize()
            let ids = Set(try await theirs.journal.load().map(\.id))
            #expect(ids.count == 2)
            for journal in [again.journal, theirs.journal, new.journal] {
              #expect(try await journal.birthDetails().details.values == log)
              #expect(Set(try await journal.load().map(\.id)) == ids)
            }
          }
        }
      }
    }
  }
#endif
