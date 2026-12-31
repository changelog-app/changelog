import Core
import Foundation
import Testing

@MainActor
struct PercentileHintTests {
  private let birth = BirthDate(text: "2026-08-06")!

  private func hint(
    _ values: BirthDetailValues, wasRead: Bool = true, measured: Bool = true, hidden: Bool = false
  ) -> PercentileHint? {
    PercentileHint(
      birth: BirthDetailsState(values: values, wasRead: wasRead), hasMeasurement: measured,
      hidden: hidden)
  }

  @Test func namesWhatIsMissing() throws {
    let both = try #require(hint(BirthDetailValues()))
    #expect(both.sentence == "Set birth date and sex to see growth percentiles.")
    #expect(both.field == .birthDate)
    let date = try #require(hint(BirthDetailValues(sex: .female)))
    #expect(date.sentence == "Set birth date to see growth percentiles.")
    #expect(date.field == .birthDate)
    let sex = try #require(hint(BirthDetailValues(birthDate: birth)))
    #expect(sex.sentence == "Set sex to see growth percentiles.")
    #expect(sex.field == .sex)
    #expect(hint(BirthDetailValues(birthDate: birth, sex: .female)) == nil)
  }

  @Test func staysAwayUntilItIsSure() {
    #expect(hint(BirthDetailValues(), wasRead: false) == nil)
    #expect(hint(BirthDetailValues(), measured: false) == nil)
    #expect(hint(BirthDetailValues(), hidden: true) == nil)
    #expect(hint(BirthDetailValues(birthDate: birth), hidden: true) == nil)
  }

  private func shown(_ store: QuickLogStore) -> PercentileHint? {
    PercentileHint(birth: store.birth, hasMeasurement: true, hidden: false)
  }

  private func withStore(
    _ body: (QuickLogStore, URL) async throws -> Void
  ) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = Journal(url: directory.appending(path: "events.jsonl"))
    try await journal.append(CareEvent(kind: .diaper(.wet)))
    try await body(
      QuickLogStore(source: .local(journal), widgetPublisher: .discarding),
      directory.appending(path: "birth-details.json"))
  }

  @Test func waitsForASuccessfulRead() async throws {
    try await withStore { store, file in
      #expect(shown(store) == nil)
      try Data("no details".utf8).write(to: file)
      await store.loadBirthDetails()
      #expect(!store.birth.wasRead && shown(store) == nil)
      try FileManager.default.removeItem(at: file)
      await store.loadBirthDetails()
      #expect(shown(store) == .both)
    }
  }

  @Test func closingADrawerSavesOneChange() async throws {
    try await withStore { store, file in
      await store.loadBirthDetails()
      await store.saveBirthDetails(BirthDetailEdit())
      #expect(!FileManager.default.fileExists(atPath: file.path))
      await store.saveBirthDetails(BirthDetailEdit(birthDate: birth))
      #expect(shown(store) == .sex)
      let saved = try Data(contentsOf: file)
      await store.saveBirthDetails(BirthDetailEdit(birthDate: birth))
      #expect(try Data(contentsOf: file) == saved)
      await store.saveBirthDetails(BirthDetailEdit(sex: .female))
      #expect(shown(store) == nil && store.birth.values.sex == .female)
    }
  }

  @Test(arguments: [true, false])
  func onlyAnEraseBringsItBack(erase: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      try? FileManager.default.removeItem(at: directory)
      defaults.removePersistentDomain(forName: suite)
    }
    let journal = Journal(url: directory.appending(path: "CareJournal/events.jsonl"))
    try await journal.changeBirthDetails(.sex(.female))
    let store = QuickLogStore(
      source: .local(journal), widgetPublisher: .discarding,
      accountFiles: AccountJournalFiles(directory: directory) {})
    await store.loadBirthDetails()
    defaults.set(true, forKey: PercentileHint.hiddenKey)
    try await store.cleanUpAccount(eraseThisIPhone: erase, defaults: defaults)
    #expect(defaults.bool(forKey: PercentileHint.hiddenKey) != erase)
    #expect(shown(store) == (erase ? .both : .birthDate))
  }
}
