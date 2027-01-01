#if DEBUG
  import Foundation
  import Synchronization
  import Testing

  @testable import Core

  struct WidgetProviderContentTests {
    private let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
    private let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())

    private func record(_ events: [CareEvent]) -> PhoneWidgetState {
      PhoneWidgetState(
        summary: Core.Summary(events: events), revision: events.revision, estimate: .off,
        volumeUnit: .milliliters)
    }

    private func answer(_ events: [CareEvent]) -> LogWidgetAnswer {
      LogWidgetAnswer(
        upload: UUID(), uploadedAt: now,
        content: WidgetContent(events: events, now: now, calendar: .current))
    }

    /// A save while the request was out: only this phone's new snapshot has it.
    @Test(arguments: [false, true])
    func saveDuringTheRequestKeepsTheWholeOwnSnapshot(saves: Bool) async throws {
      let own = [CareEvent(date: now, kind: .diaper(.wet))]
      let answer = answer(own + [CareEvent(date: now, kind: .bottle(amount: nil))])
      let phone = Mutex(record(own))
      let after = record(own + [CareEvent(date: now, kind: .diaper(.dirty))])
      let access = WidgetCredentials.Access(
        device: UUID(), user: member.user, log: member.log, join: member.join,
        endpoint: try #require(URL(string: "https://example.invalid")), key: Data(), real: true)
      let known = CareWidgetFile.Known(
        member: member, upload: UUID(), shared: own.revision)
      let sources = CareWidgetProvider.Sources(
        projection: { [member] in .real(generation: member.log) },
        selection: { [member] in .init(mode: .real, member: member) }, access: { access },
        known: { _ in known }, phone: { phone.withLock { $0 } },
        fetch: { _ in
          if saves { phone.withLock { $0 = after } }
          return answer
        })
      let local = WidgetSnapshot(summary: Core.Summary(events: own), generatedAt: now)
      let entry = await CareWidgetProvider(sources: sources, read: { local })
        .refreshedEntry(isPreview: false)
      #expect((entry.content.snapshot == local) == saves)
      #expect((entry.content.snapshot?.lastFeed == nil) == saves)
      #expect(entry.content.snapshot?.totals(now: now)?.feeds == (saves ? 0 : 1))
    }
  }
#endif
