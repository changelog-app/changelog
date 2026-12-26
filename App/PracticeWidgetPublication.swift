import Core
import Foundation

@MainActor
enum PracticeWidgetPublication {
  static func publish(
    _ events: [CareEvent], member: CaregiverFlow.LiveMembership, pending: Bool,
    in container: URL? = CareWidgetFile.container, reload: () -> Void = SnapshotPublisher.reloadNow
  ) throws -> Bool {
    guard !PhoneErase.blocked, member.practice else { return false }
    let scope = CareWidgetFile.Member(user: member.user, log: member.log, join: member.join)
    let changed = try CareWidgetFile.writePractice(
      events, for: scope, hasPendingUploads: pending, in: container)
    let selected = try CareWidgetFile.selectMember(scope, in: container)
    guard changed || selected else { return false }
    reload()
    return true
  }

  static func publishKnown(
    _ times: WidgetSnapshot, member: CaregiverFlow.LiveMembership,
    in container: URL? = CareWidgetFile.container
  ) throws -> Bool {
    guard !PhoneErase.blocked else { return false }
    let automatic: Bool
    if case .automatic = SnapshotPublisher.preferences(in: .standard).estimate {
      automatic = true
    } else {
      automatic = false
    }
    return try CareWidgetFile.writeKnown(
      .init(
        member: .init(user: member.user, log: member.log, join: member.join), times: times,
        automaticEstimate: automatic), in: container)
  }
}
