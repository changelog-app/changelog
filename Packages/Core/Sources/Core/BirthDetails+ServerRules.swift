import Foundation

/// The rules for changes of birth date and sex. A readable log's server runs them as
/// `put_birth_details`. In an encrypted log every phone runs them here, over the uploads in their
/// order, and all get the same (ADR 0028).
public struct BirthDetailsServer: Equatable, Sendable {
  public private(set) var row: BirthDetailsRow
  /// Every change decided about, taken or not, and all that its phone had replaced with it.
  private(set) var decided: Set<UUID> = []

  public init(row: BirthDetailsRow = BirthDetailsRow()) { self.row = row }

  /// Goes on from what a phone has kept.
  init(row: BirthDetailsRow, decided: Set<UUID>) {
    self.row = row
    self.decided = decided
  }

  public mutating func put(
    _ waiting: WaitingBirthDetails, now: Date = Date()
  ) -> BirthDetailsRow {
    let before = row
    decide(waiting.birthDate, \.birthDate, now)
    decide(waiting.sex, \.sex, now)
    if row.details != before.details { row.revision += 1 }
    return row
  }

  /// An impossible value has no effect, but its phone must stop sending it.
  mutating func ignore(_ change: UUID) { decided.insert(change) }

  private mutating func decide<Value>(
    _ waiting: WaitingDetail<Value>?,
    _ field: WritableKeyPath<BirthDetails, BirthDetail<Value>?>, _ now: Date
  ) {
    guard let waiting, !decided.contains(waiting.change.id) else { return }
    decided.formUnion(waiting.seen + [waiting.change.id])
    let stamp = waiting.change.stamp
    let latest = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
    let change = BirthDetail(
      id: waiting.change.id, value: waiting.change.value,
      stamp: .init(wall: min(stamp.wall, latest), counter: stamp.counter))
    let agreed = waiting.agreedRevision.map { $0 == row.revision } ?? true
    guard agreed, Self.takes(change, seen: waiting.seen, over: row.details[keyPath: field])
    else { return }
    row.details[keyPath: field] = change
  }

  private static func takes<Value>(
    _ change: BirthDetail<Value>, seen: [UUID], over current: BirthDetail<Value>?
  ) -> Bool {
    guard let current, !seen.contains(current.id) else { return true }
    if current.value == nil { return false }
    if change.value == nil { return true }
    return (change.stamp, change.id.uuidString) > (current.stamp, current.id.uuidString)
  }
}
