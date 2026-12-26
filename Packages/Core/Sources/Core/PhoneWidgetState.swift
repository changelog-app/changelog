import Foundation

/// What only this phone knows about its widgets. The app writes it before each snapshot, so
/// another phone's `WidgetContent` completes it even if the snapshot is gone.
public struct PhoneWidgetState: Codable, Equatable, Sendable {
  /// The entries behind the snapshot. The server knows them all once a sync recorded the same.
  let revision: UUID?
  let volumeUnit: VolumeUnit
  let estimate: EstimatePreference
  let nursingStart: Date?
  let nursingSide: Side?
  let pumpStart: Date?

  public init(
    summary: Summary, revision: UUID?, estimate: EstimatePreference, volumeUnit: VolumeUnit
  ) {
    self.revision = revision
    self.volumeUnit = volumeUnit
    self.estimate = estimate
    nursingStart = summary.openNursing?.date
    nursingSide = summary.openSide
    pumpStart = summary.openPump?.date
  }

  var isAutomatic: Bool {
    if case .automatic = estimate { true } else { false }
  }
}

extension [CareEvent] {
  /// Names this set of entries, in any order. An edit, a deletion and an Undo are entries too.
  public var revision: UUID {
    var bits = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    Swift.withUnsafeMutableBytes(of: &bits) { bits in
      for event in self {
        Swift.withUnsafeBytes(of: event.id.uuid) { id in
          for index in bits.indices { bits[index] ^= id[index] }
        }
      }
    }
    return UUID(uuid: bits)
  }
}
