#if DEBUG
  import Foundation
  import Testing

  @testable import Core

  /// What an unfinished erase blocks, and whom its warning names.
  extension PracticeLiveSyncTests {
    @Test func interruptedEraseKeepsLiveWidgetDataFromReturning() throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let marker = directory.appending(path: "PhoneErase")
      try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
      let container = directory.appending(path: "widget")
      let member = SyncPolicy.$realDataOverride.withValue(false) {
        PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
      }
      let events = [CareEvent(kind: .diaper(.wet))]
      let times = WidgetSnapshot(summary: Core.Summary(events: events), generatedAt: .now)
      let known = (times: times, shared: UUID())
      try PhoneErase.recordDirectory.withValue(marker) {
        let published = try PracticeWidgetPublication.publish(
          events, member: member, pending: false, in: container,
          reload: { Issue.record("Reloaded after interrupted erase") })
        let publishedKnown = try PracticeWidgetPublication.publishKnown(
          known, member: member, in: container)
        let containerAbsent = try LocalErase.isAbsent(container)
        #expect(!published)
        #expect(!publishedKnown)
        #expect(containerAbsent)
      }
      #expect(
        try PracticeWidgetPublication.publish(
          events, member: member, pending: false, in: container, reload: {}))
      #expect(try PracticeWidgetPublication.publishKnown(known, member: member, in: container))
      let scope = CareWidgetFile.Member(user: member.user, log: member.log, join: member.join)
      #expect(try CareWidgetFile.known(for: scope, in: container)?.shared == known.shared)
    }

    @Test func eraseWarningUsesOnlyCurrentMembershipRole() throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let user = UUID()
      let flow = makeFlow(PracticeLiveSync { _, _ in nil }, directory: directory, user: user)
      flow.page = .home
      #expect(flow.ownerBeforeErase == nil)
      flow.page = .owner
      #expect(flow.ownerBeforeErase == true)
      flow.page = .joined(conflicts: nil)
      #expect(flow.ownerBeforeErase == false)
      flow.page = .home
      try flow.scope().file.write(
        CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true, wasOwner: true))
      #expect(flow.ownerBeforeErase == true)
      // The same account on a second phone: only the member list can tell that it owns the log.
      try flow.scope().file.write(
        CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true, wasOwner: false))
      #expect(flow.ownerBeforeErase == nil)
      for role in [RosterEntry.Role.owner, .partner] {
        flow.roster = [.init(id: user, displayName: "Alex", role: role, isSelf: true, joinID: nil)]
        #expect(flow.ownerBeforeErase == (role == .owner))
      }
      flow.roster = nil
      try flow.scope().file.write(
        CaregiverMembershipRecord(logID: UUID(), joinID: UUID(), completed: true, wasOwner: true))
      flow.sharingEnded = true
      #expect(flow.ownerBeforeErase == nil)
      flow.sharingEnded = false
      flow.recordedUser = UUID()
      #expect(flow.ownerBeforeErase == nil)
    }
  }
#endif
