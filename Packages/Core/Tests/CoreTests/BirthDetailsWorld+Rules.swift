import Foundation

@testable import Core

/// The rules a parent would expect, without the IDs and stamps the code under test keeps for them.
extension BirthDetailsWorld {
  /// Whoever sees a change knows of everything its author had seen.
  mutating func look(_ index: Int) {
    guard phones[index].joined else { return }
    for field in Field.allCases { see(phones[index].shown, field, index) }
  }

  mutating func see(_ details: BirthDetails, _ field: Field, _ index: Int) {
    guard let id = mark(details, field)?.id else { return }
    phones[index].seen[field, default: []].formUnion((made[id]?.saw ?? []).union([id]))
  }

  mutating func judge(
    _ line: BirthDetailsLine, before: BirthDetails, after: BirthDetails
  ) throws {
    var arrived: [UUID] = []
    for field in Field.allCases {
      let (old, new) = (mark(before, field), mark(after, field))
      guard let change = mark(line, field) else {
        if new != old { throw Wrong(description: "The other field changed") }
        continue
      }
      arrived.append(change.id)
      guard let made = made[change.id] else { continue }
      if let wrong = judge(change, made, before, old: old, new: new) {
        throw Wrong(description: wrong)
      }
    }
    for id in arrived {
      past.formUnion(made[id]?.saw ?? [])
      if past.insert(id).inserted { made[id]?.arrived = minute }
    }
  }

  /// Nil: right.
  private func judge(
    _ change: Mark, _ made: Made, _ before: BirthDetails, old: Mark?, new: Mark?
  ) -> String? {
    let unseen = old.flatMap { made.saw.contains($0.id) ? nil : $0 }
    if new == old {
      if past.contains(change.id) || made.agreed.map({ $0 != before }) == true { return nil }
      // Removed twice is removed.
      if made.removes, old?.removed == true { return nil }
      guard let unseen, let other = self.made[unseen.id] else { return "A change was dropped" }
      if unseen.removed { return nil }
      if made.removes { return "A removal lost to a value" }
      return isLater(other, than: made) ? nil : "A value lost to an earlier one"
    }
    guard new == change else { return "The log made something up" }
    if past.contains(change.id) { return "An old change came back" }
    if let agreed = made.agreed, agreed != before { return "Joining replaced the log's details" }
    guard let unseen, let other = self.made[unseen.id] else { return nil }
    if made.removes { return nil }
    if unseen.removed { return "A value undid a removal nobody there had seen" }
    let ahead = phones[made.phone].clockAhead > 0
    return ahead || isLater(made, than: other) ? nil : "A value replaced a later one"
  }

  /// With a clock that runs ahead, a value counts from when it reached the log.
  private func isLater(_ made: Made, than other: Made) -> Bool {
    (phones[made.phone].clockAhead > 0 ? made.arrived : made.minute) > other.minute
  }

  /// The last change of one field, of either type.
  struct Mark: Equatable {
    let id: UUID
    let removed: Bool
    fileprivate init<Value>(_ detail: BirthDetail<Value>) {
      (id, removed) = (detail.id, detail.value == nil)
    }
  }

  func mark(_ details: BirthDetails, _ field: Field) -> Mark? {
    switch field {
    case .birthDate: details.birthDate.map(Mark.init)
    case .sex: details.sex.map(Mark.init)
    }
  }

  func mark(_ waiting: WaitingBirthDetails, _ field: Field) -> Mark? {
    switch field {
    case .birthDate: waiting.birthDate.map { Mark($0.change) }
    case .sex: waiting.sex.map { Mark($0.change) }
    }
  }

  private func mark(_ line: BirthDetailsLine, _ field: Field) -> Mark? {
    switch field {
    case .birthDate:
      if case .change(let change) = line.birthDate { Mark(change.change) } else { nil }
    case .sex: if case .change(let change) = line.sex { Mark(change.change) } else { nil }
    }
  }
}
