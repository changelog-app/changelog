import Core
import CryptoKit
import Supabase
import UIKit

@MainActor
final class PracticePushRuntime {
  static let shared = PracticePushRuntime(store: makeStore())
  let store: QuickLogStore
  lazy var live: PracticeLiveSync = {
    let sync = PracticeLiveSync(timers: { [unowned self] in
      self.reconcileTimers($0, member: $1, localStart: $2)
    })
    sync.store = store
    return sync
  }()
  lazy var account: any AccountService = AccountServices.make(
    storeURLs: store.accountFiles?.storeURLs ?? [],
    stopSync: { [unowned self] in await self.stopAccountSync() },
    drainWrites: { [unowned self] in await self.flow?.drainForErase() },
    devices: devices,
    cleanup: { [unowned self] in try await self.cleanUp(erase: $0) })
  lazy var flow: CaregiverFlow? = store.accountFiles.map { files in
    let flow = CaregiversScreen.makeFlow(
      store: store, account: account, directory: files.directory,
      stopSync: { [unowned self] in await self.stopMembershipSync() })
    store.sharing = flow
    return flow
  }
  private var token: Data?
  private lazy var devices = PushDevices.live()
  private lazy var timerTokens = PracticeTimerTokens(
    devices: devices, current: { [unowned self] in self.member })
  private var timerRevision = 0

  init(store: QuickLogStore) { self.store = store }

  private func reconcileTimers(
    _ events: [CareEvent], member: PushDevices.Member, localStart: UUID?
  ) {
    guard allowsPush, self.member == member else { return }
    timerRevision += 1
    let revision = timerRevision
    if member.practice {
      FeedTimers.reconcile(events, practiceAuthor: member.join, localStart: localStart)
    }
    Task {
      await FeedTimers.drain()
      guard self.member == member, timerRevision == revision else { return }
      timerTokens.observe(Timeline(events: events, now: .now).openSessions, member: member)
    }
  }

  private func stopMembershipSync() async {
    await live.stop()
    guard allowsPush, member == nil else { return }
    timerTokens.select(nil)
    await FeedTimers.clear(practice: true)
    token = nil
    try? clearSnapshot()
    try? await devices.update(member: nil, token: nil, eligible: { nil })
  }

  private func stopAccountSync() async {
    flow?.disconnectingUser = flow?.currentUser
    await live.stop()
    if allowsPush || (account.isErasing && store.journal === CareJournal.shared) {
      timerTokens.select(nil)
      await FeedTimers.clear(practice: true)
      if !account.isErasing { try? clearSnapshot() }
    }
  }

  private func cleanUp(erase: Bool) async throws {
    let original = flow?.currentUser
    flow?.disconnectingUser = original
    token = nil
    await live.stop()
    if allowsPush {
      do {
        timerTokens.select(nil)
        await FeedTimers.clear(practice: true)
        try clearSnapshot()
        if !account.isErasing { try await removeDevice() }
      } catch {
        // No journal state has been cleared. The same signed-in account may resume.
        if original != nil, flow?.currentUser == original { flow?.disconnectingUser = nil }
        throw error
      }
    }
    try await store.cleanUpAccount(eraseThisIPhone: erase)
  }

  private func removeDevice() async throws {
    switch account.state {
    case .deletionRecovery(confirmed: false, _, _):
      try await devices.update(
        member: nil, token: nil, eligible: { nil }, recoveringUser: account.deletionUser)
    case .deletionRecovery(confirmed: true, _, _):
      // The account DELETE already cascaded to its devices.
      try await devices.update(
        member: nil, token: nil, eligible: { nil }, deletedUser: account.deletionUser)
    default:
      try await devices.update(member: nil, token: nil, eligible: { nil })
    }
  }

  private var allowsPush: Bool {
    guard !PhoneErase.blocked, store.sharingSourceJournal === CareJournal.shared else {
      return false
    }
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled || SyntheticSaveScenario.current != nil { return false }
    #endif
    #if DEBUG
      if PracticeLaunch.requested { return false }
    #endif
    return SyncClient.shared != nil
  }

  var member: CaregiverFlow.LiveMembership? {
    flow?.liveMembership
  }

  func selectForegroundWidget() async {
    if allowsPush, member == nil { try? await flow?.restoreForPush() }
    guard !Task.isCancelled else { return }
    selectWidget(normalLaunch: true)
  }

  private func selectWidget(normalLaunch: Bool = false) {
    guard !PhoneErase.blocked else { return }
    let changed: Bool?
    if allowsPush, let member {
      changed = try? CareWidgetFile.selectMember(
        .init(user: member.user, log: member.log, join: member.join), practice: member.practice,
        normalLaunch: normalLaunch)
    } else if allowsPush, let flow {
      changed = try? flow.selectWidgetWithoutLiveMembership(normalLaunch: normalLaunch)
    } else {
      changed = try? CareWidgetFile.selectForPublication(.real, normalLaunch: normalLaunch)
    }
    if changed == true {
      SnapshotPublisher.reloadNow()
    }
  }

  func accountChanged() {
    if flow?.disconnectingUser != flow?.currentUser { flow?.disconnectingUser = nil }
  }

  func liveActivityChanged() {
    guard allowsPush else { return }
    timerTokens.select(member)
  }

  func membershipChanged(previous: CaregiverFlow.LiveMembership?) async {
    guard previous != member else { return }
    if allowsPush, previous != nil {
      timerTokens.select(nil)
      await FeedTimers.clear(practice: true)
      try? clearSnapshot()
    }
    await reconcile(requestToken: true)
  }

  func reconcile(requestToken: Bool) async {
    guard allowsPush else { return }
    selectWidget()
    let current = member
    timerTokens.select(current)
    guard flow?.widgetSelectionUnresolved != true else { return }
    if current == nil { try? clearSnapshot() }
    if current != nil, requestToken { UIApplication.shared.registerForRemoteNotifications() }
    try? await devices.update(
      member: current, token: requestToken ? nil : token, eligible: { self.member })
  }

  func registered(_ value: Data) async {
    guard allowsPush, account.state == .signedIn else { return }
    token = value
    guard member != nil else { return }
    await reconcile(requestToken: false)
  }

  func restoreTimerObservers() async {
    // ActivityKit can wake the process for a token without presenting a scene.
    guard allowsPush, let flow else { return }
    if account.state == .signedOut {
      await FeedTimers.endUnmatched(in: store.journal)
      return
    }
    guard flow.currentUser != nil else { return }
    if !UserDefaults.standard.liveActivityEnabled {
      try? await devices.clearPushToStart()
    }
    try? await flow.restoreForPush()
    guard let current = member else { return }
    timerTokens.select(current)
    await live.restoreTimers(flow: flow)
  }

  func fetch() async -> PracticeLiveSync.FetchResult {
    guard allowsPush, let flow else { return .noData }
    if account.state == .signedOut {
      await FeedTimers.endUnmatched(in: store.journal)
      return .noData
    }
    guard let user = flow.currentUser, flow.disconnectingUser != user else {
      await reconcile(requestToken: false)
      return .noData
    }
    do { try await flow.restoreForPush() } catch {
      selectWidget()
      return .failed
    }
    guard member != nil else {
      await reconcile(requestToken: false)
      return .noData
    }
    guard !Task.isCancelled else { return .noData }
    let result = await live.fetch(flow: flow)
    await reconcile(requestToken: false)
    return result
  }

  private func clearSnapshot() throws {
    let cleared = try CareWidgetFile.clearPractice()
    // An unreadable selection already hides the snapshot; it must not prevent sign-out.
    let selected = (try? CareWidgetFile.selectForPublication(.real)) == true
    if cleared || selected {
      SnapshotPublisher.reloadNow()
    }
  }

  private static func makeStore() -> QuickLogStore {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled { return QAHooks.makeStore() }
      if let scenario = SyntheticSaveScenario.current {
        return QuickLogStore(journal: scenario.journal, publisher: .disabled)
      }
    #endif
    return QuickLogStore(journal: CareJournal.shared)
  }
}

extension PushDevices {
  fileprivate static func live() -> PushDevices {
    let file = PushDeviceFile<Binding>(
      directory: URL.applicationSupportDirectory.appending(path: "PushDevice"),
      project: CaregiverIdentity.project)
    let pending = PushDeviceFile<Revocation>(
      directory: URL.applicationSupportDirectory.appending(path: "PendingDeviceRevocation"),
      project: CaregiverIdentity.project)
    return PushDevices(
      load: {
        if let binding = try file.read() { return binding }
        // Keychain can outlive the app container after reinstall.
        guard let access = try WidgetCredentials.readForErase() else { return nil }
        guard case .configured(let url, _) = SyncConfig.current,
          access.endpoint == url.appending(path: "functions/v1/widget-summary")
        else { throw AccountRequestError.unavailable }
        return Binding(
          device: access.device,
          member: Member(user: access.user, log: access.log, join: access.join))
      }, save: file.write, stagedToken: WidgetCredentials.staged, clearKey: WidgetCredentials.clear,
      quarantine: .init(read: pending.read, write: pending.write),
      blocked: { PhoneErase.blocked },
      connect: connect)
  }

  private static func connect(user: UUID) async throws -> Connection {
    guard let client = SyncClient.shared, client.auth.currentUser?.id == user,
      case .configured(let url, let key) = SyncConfig.current
    else { throw AccountRequestError.unavailable }
    let session = try await client.auth.session
    guard session.user.id == user, client.auth.currentUser?.id == user else {
      throw AccountRequestError.unavailable
    }
    let database = PostgrestClient(
      url: url.appending(path: "rest/v1"), headers: ["apikey": key],
      logger: nil, fetch: { try await network.data(for: $0) }, retryEnabled: false
    ).setAuth(session.accessToken)
    return connection(database: database, user: user, url: url)
  }

  private static func connection(database: PostgrestClient, user: UUID, url: URL) -> Connection {
    return Connection(
      register: { binding, token in
        try await database.rpc(
          "register_push_device",
          params: [
            "p_device": binding.device.uuidString, "p_log": binding.member.log.uuidString,
            "p_token": token, "p_caregiver": binding.member.join.uuidString,
          ] as [String: String?]
        ).execute()
      },
      remove: { target in
        try await database.from("devices").delete().eq("id", value: target.device)
          .eq("user_id", value: user).execute()
      },
      registerWidgetKey: { binding in
        let member = binding.member
        let access = try WidgetCredentials.provision(
          device: binding.device, user: member.user, log: member.log, join: member.join,
          endpoint: url.appending(path: "functions/v1/widget-summary"), practice: member.practice)
        let digest = hex(Data(SHA256.hash(data: access.key)))
        try await database.rpc(
          "register_widget_key",
          params: ["device_id": binding.device.uuidString, "key_hash": "\\x" + digest]
        ).execute()
      },
      uploadWidgetToken: { binding, token in
        try await database.from("devices").update(["widget_token": token])
          .eq("id", value: binding.device).eq("user_id", value: user)
          .eq("log_id", value: binding.member.log).select("id").single().execute()
      },
      registerTimer: { binding, token, sessionID in
        var params = [
          "p_device": binding.device.uuidString, "p_log": binding.member.log.uuidString,
          "p_token": token, "p_caregiver": binding.member.join.uuidString,
        ]
        params["p_session"] = sessionID?.uuidString
        try await database.rpc("register_timer_token", params: params).execute()
      },
      clearPushToStart: { binding in
        try await database.from("devices").update(["pts_token": nil as String?])
          .eq("id", value: binding.device).eq("user_id", value: user)
          .eq("log_id", value: binding.member.log).select("id").single().execute()
      })
  }

  private static let network: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    return URLSession(configuration: configuration)
  }()
}
