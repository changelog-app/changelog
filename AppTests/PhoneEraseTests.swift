import Core
import Foundation
import Supabase
import Synchronization
import Testing

@MainActor
struct PhoneEraseTests {
  enum Server: CaseIterable { case online, offline, error, stalled }

  @MainActor
  private final class Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var marker: URL { root.appending(path: "PhoneErase") }
    var flag: URL { root.appending(path: "paused") }
    var journal: URL { root.appending(path: "journal") }
    let member = PushDevices.Member(user: UUID(), log: UUID(), join: UUID())
    let device = UUID()
    var session: DeletionSession?
    var registered = true
    var steps: [String] = []
    var server = Server.online
    var stalled: CheckedContinuation<Void, Never>?
    var stallLogout = false
    var failClear = false
    var retainJournal = false

    init() throws {
      session = .init(id: member.user, appleSubjects: [], canInvoke: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try Data().write(to: journal)
    }

    func phone() -> PhoneErase {
      let devices = PushDevices(
        load: { self.registered ? .init(device: self.device, member: self.member) : nil },
        save: { _ in Issue.record("Restored binding") },
        connect: { user in
          #expect(user == self.member.user)
          return .init(
            register: { _, _ in Issue.record("Registered during erase") },
            remove: { target in
              #expect(target.device == self.device)
              self.steps.append("remove")
              switch self.server {
              case .online: return
              case .offline: throw URLError(.notConnectedToInternet)
              case .error: throw URLError(.badServerResponse)
              case .stalled: await withCheckedContinuation { self.stalled = $0 }
              }
            })
        })
      return PhoneErase(
        directory: marker, flag: flag, devices: devices,
        requests: EraseRequests(limit: .milliseconds(50)),
        fenceSession: { self.steps.append("fence") },
        logout: {
          self.steps.append("logout")
          if self.stallLogout { await withCheckedContinuation { self.stalled = $0 } }
          throw URLError(.notConnectedToInternet)
        },
        clear: {
          if self.failClear { throw AccountRequestError.unavailable }
          self.steps.append("clear")
          self.session = nil
          self.registered = false
        })
    }

    func account() -> SessionAccountService {
      let deletion = AccountDeletion(
        store: AccountDeletionStore(), session: { self.session },
        authorize: { throw CancellationError() },
        submit: { _, _ in Issue.record("Deleted account") })
      return SessionAccountService(
        deletion: deletion, authenticate: { Issue.record("Signed in") }, logout: {},
        cleanup: { erase in
          #expect(erase)
          #expect(try !LocalErase.isAbsent(self.marker))
          self.steps.append("stores")
          if !self.retainJournal { try LocalErase.remove(self.journal) }
        }, storeURLs: [journal],
        stopSync: {
          #expect((try? LocalErase.isAbsent(self.flag)) == false)
          self.steps.append("stop")
        }, drainWrites: { self.steps.append("drain") }, phone: phone(),
        verifyCredentials: { self.steps.append("verify") })
    }
  }

  @Test(arguments: Server.allCases)
  func localCleanupAlwaysFollowsRemoval(_ server: Server) async throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.server = server
    let account = fixture.account()
    let outcome = try await account.erasePhone()
    #expect(outcome == (server == .online ? .removed : .unconfirmed))
    #expect(
      fixture.steps == [
        "stop", "drain", "remove", "fence", "logout", "clear", "verify", "stores", "verify",
      ])
    #expect(account.state == .signedOut)
    if server == .stalled {
      await #expect(throws: AccountRequestError.self) { try await account.signIn() }
      fixture.stalled?.resume()
    }
    try LocalErase.verifyAbsent([fixture.journal, fixture.flag, fixture.marker])
  }

  @Test func stalledLogoutDoesNotBlockUnregisteredPhone() async throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.registered = false
    fixture.stallLogout = true
    let account = fixture.account()
    let result = try await account.erasePhone()
    defer { fixture.stalled?.resume() }
    #expect(result == .notRegistered)
    #expect(!fixture.steps.contains("remove"))
    #expect(account.state == .signedOut)
    await #expect(throws: AccountRequestError.self) { try await account.signIn() }
    try LocalErase.verifyAbsent([fixture.journal, fixture.flag, fixture.marker])
  }

  enum Interruption: CaseIterable {
    case beforeRequest, afterRemoval, retainedStore, storesCleared, flagCleared, corrupt

    var journalRetained: Bool { self != .storesCleared && self != .flagCleared }
  }

  @Test(arguments: Interruption.allCases)
  func relaunchRequiresConfirmationAndRetainsRemovalOutcome(_ point: Interruption) async throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    switch point {
    case .beforeRequest, .corrupt:
      try fixture.phone().begin()
      if point == .corrupt {
        try Data([0]).write(to: fixture.marker.appending(path: "pending.json"))
      }
    case .afterRemoval:
      fixture.failClear = true
      await #expect(throws: AccountRequestError.self) { try await fixture.account().erasePhone() }
      fixture.failClear = false
    case .retainedStore:
      fixture.server = .offline
      fixture.retainJournal = true
      await #expect(throws: JournalError.self) { try await fixture.account().erasePhone() }
      fixture.retainJournal = false
    case .storesCleared, .flagCleared:
      let interrupted = fixture.phone()
      try interrupted.begin()
      #expect(try await interrupted.eraseCredentials() == .removed)
      try LocalErase.remove(fixture.journal)
      if point == .flagCleared { try LocalErase.remove(fixture.flag) }
    }
    fixture.registered = false
    fixture.steps.removeAll()
    let relaunched = fixture.account()
    #expect(try LocalErase.isAbsent(fixture.journal) != point.journalRetained)
    #expect(throws: AccountRequestError.self) { try fixture.phone().checkSignIn() }
    #expect(fixture.steps.isEmpty)
    let result = try await relaunched.erasePhone()
    #expect(result == (point == .corrupt || point == .retainedStore ? .unconfirmed : .removed))
    #expect(
      fixture.steps.contains("remove") == (point == .beforeRequest || point == .retainedStore))
    try LocalErase.verifyAbsent([fixture.journal, fixture.flag, fixture.marker])
  }

  @Test(arguments: [false, true])
  func relaunchBlocksDeviceWritesEvenWithoutSharedFlag(corrupt: Bool) async throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.phone().begin()
    try LocalErase.remove(fixture.flag)
    if corrupt { try Data([0]).write(to: fixture.marker.appending(path: "pending.json")) }
    try await PhoneErase.recordDirectory.withValue(fixture.marker) {
      #expect(PhoneErase.blocked)
      let devices = PushDevices(
        load: {
          Issue.record("Read device binding during interrupted erase")
          return nil
        }, save: { _ in Issue.record("Saved device binding during interrupted erase") },
        connect: { _ in throw AccountRequestError.unavailable })
      try await devices.update(
        member: fixture.member, token: Data([1]), eligible: { fixture.member })
    }
  }

  private final class Storage: AuthLocalStorage {
    let data = Mutex<Data?>(nil)
    func store(key: String, value: Data) { data.withLock { $0 = value } }
    func retrieve(key: String) -> Data? { data.withLock { $0 } }
    func remove(key: String) { data.withLock { $0 = nil } }
  }

  @Test func lateRefreshCannotRestoreSessionOrAffectNewSignIn() throws {
    let storage = Storage()
    let old = EraseAuthStorage(storage)
    try old.store(key: "session", value: Data([1]))
    old.fence()
    try old.remove(key: "session")
    #expect(throws: AccountRequestError.self) { try old.store(key: "session", value: Data([2])) }
    #expect(storage.retrieve(key: "session") == nil)
    old.retire()
    try EraseAuthStorage(storage).store(key: "session", value: Data([3]))
    try old.remove(key: "session")
    #expect(try old.retrieve(key: "session") == nil)
    #expect(storage.retrieve(key: "session") == Data([3]))
  }
}
