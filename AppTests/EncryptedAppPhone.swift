#if DEBUG
  import Core
  import Foundation
  import Testing

  /// One account's requests and Keychain, with the pretend server at the other end.
  @MainActor
  final class SharingWire {
    typealias Hook = @MainActor () async throws -> Void

    let server: PretendLogServer
    let phone: LogTestPhone
    /// By server function. Before one the request hasn't left. After one its answer is lost if the
    /// hook throws.
    var before: [String: Hook] = [:]
    var after: [String: Hook] = [:]
    /// Nil: signed out.
    var account: UUID?
    /// The app ends at its request with this number, before it leaves or once it has arrived.
    var end: (request: Int, arrives: Bool)?
    private var sent = 0

    init(_ server: PretendLogServer = PretendLogServer(), account: UUID? = UUID()) {
      self.server = server
      self.account = account
      phone = LogTestPhone(server, account: account ?? UUID())
    }

    func relaunch() {
      (end, sent) = (nil, 0)
      phone.relaunch()
    }

    var client: MembershipClient {
      MembershipClient(
        currentUser: { self.account }, requests: { self.requests(of: $0) },
        keychain: phone.keychain, transport: { self.transport($0, $1, $2) })
    }

    private func transport(
      _ scope: SyncScope, _ record: CaregiverMembershipRecord,
      _ nonce: @escaping MembershipClient.ReadNonce
    ) -> EncryptedLogTransport {
      let (phone, check) = (phone, record.keyCheck)
      return EncryptedLogTransport(
        requests: requests(of: scope.accountID), scope: scope, caregiverID: record.joinID,
        readNonce: nonce,
        readKey: { try phone.keychain.read(for: scope.logID, check: check) }, check: check,
        ear: { heard in
          try await heard.subscribed()
          try await Task.sleep(for: .seconds(3_600))
        })
    }

    private func requests(of account: UUID) -> EncryptedLogRequests {
      EncryptedLogRequests(
        accountID: account, url: PretendLogServer.url,
        fetch: { [self] in try await send($0) })
    }

    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
      let function = request.url?.lastPathComponent ?? ""
      try phone.checkRunning()
      sent += 1
      let ends = end?.request == sent
      if ends, end?.arrives == false { phone.end() }
      try phone.checkRunning()
      try await before[function]?()
      let answer = try await server.fetch(request)
      if ends { phone.end() }
      try phone.checkRunning()
      try await after[function]?()
      return answer
    }
  }

  /// A whole made-up iPhone: its files, its Keychain and the app's sharing and sync, which send
  /// their real requests to the pretend server.
  @MainActor
  final class EncryptedAppPhone {
    let directory: URL
    let wire: SharingWire
    private(set) var flow: CaregiverFlow
    private(set) var live: PracticeLiveSync

    init(_ server: PretendLogServer, account: UUID = UUID()) {
      wire = SharingWire(server, account: account)
      directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      live = PracticeLiveSync { _, _ in nil }
      flow = CaregiverFlow(
        account: Self.signedIn, client: nil, directory: directory, project: "test",
        realJournal: Journal(url: directory), recoveryKey: { marker, _, _ in marker })
      launch()
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private static var signedIn: SessionAccountService {
      SessionAccountService(
        state: .signedIn, authenticate: {}, logout: {}, deleteRemote: {}, cleanup: { _ in })
    }

    var server: PretendLogServer { wire.server }
    var phone: LogTestPhone { wire.phone }
    var journal: Journal { flow.selectedJournal() }
    var journalFile: URL { directory.appending(path: "private/events.jsonl") }
    var member: CaregiverFlow.LiveMembership? { flow.liveMembership }

    /// The app again, from its files. What was running before ends.
    func launch() {
      wire.relaunch()
      let live = PracticeLiveSync { flow, scope in flow.transport(for: scope) }
      live.erasing = { false }
      live.pause = { _ in try await Task.sleep(for: .seconds(3_600)) }
      live.prepareJournal = { _ in }
      let flow = CaregiverFlow(
        account: Self.signedIn, client: wire.client, directory: directory, project: "test",
        realJournal: Journal(url: journalFile), recoveryKey: { marker, _, _ in marker },
        stopSync: { await live.stop() })
      flow.catchUp = { [weak self] in
        guard let self, try await !self.sync(readsOnly: true).catchUpFailed else {
          throw SyncFailure.unavailable
        }
      }
      (self.live, self.flow) = (live, flow)
    }

    // MARK: What people do

    func create(name: String = "Robin") async {
      await flow.refresh()
      flow.startCreate()
      await flow.submit(name: name)
    }

    func inviteCode() async throws -> String {
      await flow.makeInvite()
      return try #require(flow.invite).code
    }

    func join(
      _ owner: EncryptedAppPhone, name: String = "Sage", choice: JoinChoice = .add
    ) async throws {
      await scan(try await owner.inviteCode(), name: name)
      if case .choice = flow.page { await flow.choose(choice) }
      await owner.flow.refresh()
    }

    func scan(_ code: String, name: String = "Sage") async {
      await flow.refresh()
      await flow.scan(code)
      if case .join = flow.page { await flow.submit(name: name) }
    }

    @discardableResult
    func log(_ kind: CareEvent.Kind = .diaper(.wet)) async throws -> CareEvent {
      let event = CareEvent(kind: kind, by: flow.record?.joinID)
      try await journal.append(event)
      return event
    }

    /// One pass like the running app makes it. Nothing listens or repeats.
    @discardableResult
    func sync(readsOnly: Bool = false) async throws -> SyncStateSnapshot {
      let member = try #require(flow.liveMembership)
      let scope = member.scope
      let transport = try #require(flow.transport(for: scope))
      return try await SyncSession.live(
        journal: journal, transport: transport, scope: scope, caregiverID: member.join
      ).synchronize(readsOnly: readsOnly)
    }

    /// Who the app says logged an entry.
    func author(of entry: UUID) async -> String? {
      let store = QuickLogStore(journal: journal, publisher: .discarding)
      store.sharing = flow
      await store.refresh()
      return store.attribution(for: entry)
    }

    func entries() async throws -> Set<UUID> { Set(try await journal.load().map(\.id)) }
  }

  extension CaregiverMembershipRecord {
    /// For tests that never use the key.
    init(logID: UUID, joinID: UUID, completed: Bool = false, wasOwner: Bool? = nil) {
      self.init(
        logID: logID, joinID: joinID, keyCheck: Data(count: 32), completed: completed,
        wasOwner: wasOwner)
    }
  }

  extension PretendLogServer {
    /// Every byte that left the phones, also decoded from the boxes' base64 wrapping.
    func carries(_ text: String) -> Bool {
      let needle = Data(text.utf8)
      return requests.contains { request in
        let parts = [
          request.httpBody ?? Data(), Data((request.url?.absoluteString ?? "").utf8),
          Data("\(request.allHTTPHeaderFields ?? [:])".utf8),
        ]
        return parts.contains { $0.range(of: needle) != nil }
      }
    }

    func boxes(in log: UUID) -> [Data] { state.logs[log]?.uploads.map(\.box) ?? [] }
  }
#endif
