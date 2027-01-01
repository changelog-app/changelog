import Core
import Foundation

/// Asks before a birth date or a sex saved on this phone goes to a shared log.
struct BirthDetailsQuestion: Equatable {
  /// Creating a log under this name. Nil: adding entries to a joined one.
  let name: String?
  let values: BirthDetailValues
  /// The log's row at that time. A yes covers this one only.
  let row: BirthDetailsRow
  var log: BirthDetailValues { row.details.values }
  /// The answer came too late: something differs from what the last question showed.
  var changed = false

  static let changedNote = "Something changed, so nothing was sent. Choose again."
}

struct BirthDetailsAnswer {
  let question: BirthDetailsQuestion
  let includes: Bool
}

enum BirthDetailsDecision {
  case skip
  case include(BirthDetailValues, seeing: BirthDetailsRow)
}

extension CaregiverFlow {
  func answerDetails(including includes: Bool) async {
    guard !busy, let question = detailsQuestion else { return }
    let answer = BirthDetailsAnswer(question: question, includes: includes)
    if let name = question.name {
      await submit(name: name, details: answer)
    } else {
      await choose(.add, details: answer)
    }
    if detailsQuestion == question { detailsQuestion = nil }
  }

  /// - Returns: Nil if the question shows now.
  func decideDetails(
    _ answer: BirthDetailsAnswer?, name: String? = nil, _ scope: Scope,
    joined: CaregiverMembershipRecord? = nil
  ) async throws -> BirthDetailsDecision? {
    if let answer, !answer.includes { return .skip }
    let values = try await selectedJournal().birthDetails().details.values
    try check(scope)
    guard !values.isEmpty else { return .skip }
    var row = BirthDetailsRow()
    if let joined {
      let arrived = try await scope.client.arrived(in: joined.logID, check: joined.keyCheck)
      try check(scope)
      row = try await selectedJournal().stageBirthDetails(
        arrived, joinID: joined.joinID, scope: binding(scope, joined).scope)
      try check(scope)
      // What this phone can't read may hold them already. Entries are still added.
      guard arrived.isWhole else { return .skip }
    }
    let question = answer?.question
    if question?.values == values, question?.row == row, row.details.values.isEmpty {
      return .include(values, seeing: row)
    }
    detailsQuestion = BirthDetailsQuestion(
      name: name, values: values, row: row, changed: answer != nil)
    return nil
  }

  /// - Returns: Nil if the question shows now. An archive never sends either detail.
  func details(
    for choice: JoinChoice, _ answer: BirthDetailsAnswer?, _ record: CaregiverMembershipRecord,
    _ scope: Scope
  ) async throws -> BirthDetailsDecision? {
    guard choice == .add else { return .skip }
    return try await decideDetails(answer, scope, joined: record)
  }

  /// Call before `finishJoin`: from then on the log takes what is kept here.
  func keepDetails(
    _ decision: BirthDetailsDecision, _ record: CaregiverMembershipRecord, _ scope: Scope
  ) async throws {
    let journal = selectedJournal()
    let syncScope = binding(scope, record).scope
    switch decision {
    case .skip: try await journal.skipBirthDetails(joinID: record.joinID, scope: syncScope)
    case .include(let values, let row):
      guard
        try await journal.includeBirthDetails(
          values, seeing: row, joinID: record.joinID, scope: syncScope)
      else { throw MembershipError.unavailable }
    }
    try check(scope)
  }
}
