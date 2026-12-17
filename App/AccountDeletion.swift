import Foundation

struct DeletionSession {
  let id: UUID
  let appleSubjects: Set<String>
  let canInvoke: Bool
}

struct AccountDeletionIntent: Codable, Equatable {
  let project: String
  let accountID: UUID
  let appleSubjectDigest: String
  var eraseRequested: Bool
  var confirmed: Bool
}

@MainActor
final class AccountDeletionStore {
  private let url: URL?
  private var memory: AccountDeletionIntent?

  init(url: URL? = nil) { self.url = url }

  func read() throws -> AccountDeletionIntent? {
    guard let url else { return memory }
    do {
      return try JSONDecoder().decode(AccountDeletionIntent.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  func save(_ intent: AccountDeletionIntent?) throws {
    guard let url else {
      memory = intent
      return
    }
    guard let intent else {
      try FileManager.default.removeItem(at: url)
      return
    }
    var directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    #if os(iOS)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try directory.setResourceValues(values)
    #endif
    try JSONEncoder().encode(intent).write(to: url, options: [.atomic, .completeFileProtection])
  }
}

@MainActor
struct AccountDeletion {
  var project = "synthetic"
  let store: AccountDeletionStore
  let session: @MainActor () -> DeletionSession?
  let authorize: @MainActor () async throws -> (subject: String, code: String)
  var verifyLink: @MainActor (UUID, String) async throws -> Void = { _, _ in }
  let submit: @MainActor (UUID, String) async throws -> Void

  func state() throws -> AccountState {
    let active = session()
    guard let pending = try store.read() else { return active == nil ? .signedOut : .signedIn }
    guard project == pending.project else { return .recoveryUnavailable }
    if let active, active.id != pending.accountID { return .recoveryUnavailable }
    return .deletionRecovery(
      confirmed: pending.confirmed, eraseRequested: pending.eraseRequested,
      canRetryRemote: !pending.confirmed && active?.canInvoke == true)
  }

  func request(erase: Bool) async throws -> AccountDeletionIntent {
    let previous = try store.read()
    if let previous {
      try checkOwner(previous)
      guard !previous.confirmed, !erase || previous.eraseRequested else {
        throw AccountRequestError.unavailable
      }
    }
    guard let starting = session(), starting.canInvoke else {
      throw AccountRequestError.unavailable
    }
    let apple = try await authorize()
    try Task.checkCancellation()
    guard let active = session(), active.id == starting.id, active.canInvoke,
      !apple.subject.isEmpty, active.appleSubjects.contains(apple.subject),
      previous.map({ $0.appleSubjectDigest == apple.subject }) ?? true
    else { throw AccountRequestError.incompleteAuthorization }

    if previous == nil { try await verifyLink(active.id, apple.subject) }
    try Task.checkCancellation()
    guard session()?.id == active.id, try store.read() == previous else {
      throw AccountRequestError.unavailable
    }
    var intent = AccountDeletionIntent(
      project: project, accountID: active.id, appleSubjectDigest: apple.subject,
      eraseRequested: erase,
      confirmed: false)
    try store.save(intent)
    do {
      try await submit(active.id, apple.code)
    } catch AccountRequestError.deletionStatus(410) {
      // The authenticated original user no longer exists.
    } catch AccountRequestError.deletionStatus(let status) where [400, 403].contains(status) {
      if previous == nil, session()?.id == active.id, try store.read() == intent {
        try store.save(nil)
      }
      throw AccountRequestError.deletionStatus(status)
    }
    guard session()?.id == active.id else { throw AccountRequestError.unavailable }
    try checkOwner(intent)
    intent.confirmed = true
    try store.save(intent)
    return intent
  }

  func localChoice(erase: Bool) async throws -> AccountDeletionIntent {
    guard var pending = try store.read(), !erase || pending.eraseRequested else {
      throw AccountRequestError.unavailable
    }
    try checkOwner(pending)
    if !pending.confirmed, erase || session()?.canInvoke != true {
      let apple = try await authorize()
      try Task.checkCancellation()
      guard apple.subject == pending.appleSubjectDigest else {
        throw AccountRequestError.incompleteAuthorization
      }
      try checkOwner(pending)
    }
    pending.eraseRequested = erase
    try store.save(pending)
    return pending
  }

  func checkOwner(_ intent: AccountDeletionIntent) throws {
    guard project == intent.project, try store.read() == intent else {
      throw AccountRequestError.unavailable
    }
    if let current = session(), current.id != intent.accountID {
      throw AccountRequestError.unavailable
    }
  }
}
