import Core
import Foundation

@MainActor
enum PracticeWidgetPublication {
  static func publishKnown(
    _ known: (upload: UUID?, shared: UUID?), member: CaregiverFlow.LiveMembership,
    in container: URL? = CareWidgetFile.container
  ) throws -> Bool {
    guard !PhoneErase.blocked else { return false }
    return try CareWidgetFile.writeKnown(
      .init(
        member: .init(user: member.user, log: member.log, join: member.join),
        upload: known.upload, shared: known.shared), in: container)
  }
}
