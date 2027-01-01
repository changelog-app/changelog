import Core
import Foundation
import Supabase

/// Syncs one encrypted log. The key is read from the Keychain for each step, so a scan or an erase
/// counts at once.
struct EncryptedLogTransport: PracticeListeningTransport {
  let requests: EncryptedLogRequests
  let scope: SyncScope
  /// This phone's own ID in the log, and its recovery nonce.
  let caregiverID: UUID
  let readNonce: @Sendable () async throws -> UUID
  let readKey: @Sendable () throws -> LogKey
  /// The log's own value for its key.
  let check: Data
  /// Waits for the others' uploads. Its connection has its own place, as tests have none.
  let ear: @Sendable (_ heard: Heard) async throws -> Void

  struct Heard: Sendable {
    let subscribed: @Sendable () async throws -> Void
    let upload: @Sendable () async throws -> Void
  }

  func membership(scope: SyncScope) async throws -> MembershipStatus {
    try await answer(scope) {
      // `log_status` goes by account. Someone removed and invited again on another iPhone is in the
      // log there, and this one must stay out.
      let own = try await requests.myLog(nonce: readNonce())
      return own?.logID == scope.logID && own?.caregiverID == caregiverID ? .active : .none
    }
  }

  func checkKey(scope: SyncScope) async throws {
    _ = try await answer(scope) { try key() }
  }

  func read(scope: SyncScope, after: SyncCursor?) async throws -> ArrivedUploads {
    try await answer(scope) { try await requests.uploads(after: after, with: key()) }
  }

  func pack(
    _ entries: [[String]], unreadable: Set<UUID>, scope: SyncScope
  ) async throws -> OutgoingUploads {
    try await answer(scope) {
      let packed = try PackedUploads(entries, with: key(), unopened: unreadable)
      return OutgoingUploads(
        uploads: packed.uploads.map { .init(id: $0.id, box: $0.box, entries: $0.entries) },
        kept: packed.handedBack.map(\.entry))
    }
  }

  func send(
    _ upload: OutgoingUpload, seen: UUID?, widget: WidgetContent?, scope: SyncScope
  ) async throws -> UploadAnswer {
    try await answer(scope) {
      let sealed = SealedUpload(
        logID: scope.logID, id: upload.id, box: upload.box, entries: upload.entries)
      let answer = try await requests.add(sealed, seen: seen, widget: widget, with: key())
      return UploadAnswer(
        wasThere: answer.upload == .there, tookWidgetBox: answer.widgetBox == .taken)
    }
  }

  func putWidgetBox(
    _ content: WidgetContent, through upload: UUID, scope: SyncScope
  ) async throws -> WidgetBoxAnswer {
    try await answer(scope) {
      do {
        let answer = try await requests.putWidgetBox(content, through: upload, with: key())
        return answer == .behind ? .behind : .done
      } catch LogRequestFailure.tooLong {
        // It never fits. Widgets show what their own phone knows.
        return .done
      }
    }
  }

  func listen(
    onSubscribed: @escaping @Sendable (SyncScope) async throws -> Void,
    onInsert: @escaping @Sendable (SyncScope) async throws -> Void
  ) async throws {
    let scope = scope
    try await ear(
      Heard(
        subscribed: { try await onSubscribed(scope) }, upload: { try await onInsert(scope) }))
  }

  private func key() throws -> CheckedLogKey {
    try CheckedLogKey(readKey(), logID: scope.logID, check: check)
  }

  private func answer<Value>(
    _ asked: SyncScope, _ request: () async throws -> Value
  ) async throws -> Value {
    guard asked == scope, requests.accountID == scope.accountID else {
      throw SyncFailure.unauthorized
    }
    do {
      return try await request()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw SyncFailure.reason(error)
    }
  }
}
