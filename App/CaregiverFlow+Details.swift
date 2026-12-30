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
    _ answer: BirthDetailsAnswer?, name: String? = nil, _ scope: Scope, logID: UUID? = nil,
    changed: Bool = false
  ) async throws -> BirthDetailsDecision? {
    guard SyncPolicy.realDataEnabled else { return .skip }
    if let answer, !answer.includes { return .skip }
    let values = try await selectedJournal().birthDetails().details.values
    try check(scope)
    guard !values.isEmpty else { return .skip }
    var row = BirthDetailsRow()
    if let logID {
      row = try await scope.client.birthDetails(logID: logID)
      try check(scope)
    }
    let question = answer?.question
    if question?.values == values, question?.row == row, row.details.values.isEmpty {
      return .include(values, seeing: row)
    }
    detailsQuestion = BirthDetailsQuestion(
      name: name, values: values, row: row, changed: changed || answer != nil)
    return nil
  }

  /// - Returns: Nil if the question shows now. An archive never sends either detail.
  func details(
    for choice: JoinChoice, _ answer: BirthDetailsAnswer?, _ record: CaregiverMembershipRecord,
    _ scope: Scope, changed: Bool = false
  ) async throws -> BirthDetailsDecision? {
    guard choice == .add else { return .skip }
    return try await decideDetails(answer, scope, logID: record.logID, changed: changed)
  }

  /// - Returns: False if the question shows now. A choice made earlier already has its answer,
  /// asked again only if this phone's details or the log's changed since.
  func settleDetails(
    _ choice: JoinChoice, _ answer: BirthDetailsAnswer?, _ record: CaregiverMembershipRecord,
    _ scope: Scope
  ) async throws -> Bool {
    let resumes = record.choice != nil && answer == nil
    if resumes, try await answerHolds(record, scope) { return true }
    guard let decision = try await details(for: choice, answer, record, scope, changed: resumes)
    else { return false }
    try await keepDetails(decision, record, scope)
    return true
  }

  func answerHolds(_ record: CaregiverMembershipRecord, _ scope: Scope) async throws -> Bool {
    guard SyncPolicy.realDataEnabled else { return true }
    let journal = try selectedJournal()
    let syncScope = binding(scope, record).scope
    let holdsHere = try await journal.birthDetailsAnswerHolds(
      joinID: record.joinID, scope: syncScope)
    let open = try await journal.hasOpenBirthDetailsAnswer(joinID: record.joinID, scope: syncScope)
    try check(scope)
    guard holdsHere, open else { return holdsHere }
    let row = try await scope.client.birthDetails(logID: record.logID)
    try check(scope)
    let holds = try await journal.birthDetailsAnswerHolds(
      joinID: record.joinID, scope: syncScope, seeing: row)
    try check(scope)
    return holds
  }

  /// Call before `finishJoin`: from then on the log takes what is kept here.
  func keepDetails(
    _ decision: BirthDetailsDecision, _ record: CaregiverMembershipRecord, _ scope: Scope
  ) async throws {
    guard SyncPolicy.realDataEnabled else { return }
    let journal = try selectedJournal()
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
