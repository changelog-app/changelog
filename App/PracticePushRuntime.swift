import Core
import Supabase
import UIKit
import WidgetKit

@MainActor
final class PracticePushRuntime {
  static let shared = PracticePushRuntime(store: makeStore())
  let store: QuickLogStore
  lazy var live = PracticeLiveSync(timers: { [unowned self] in
    self.reconcileTimers($0, member: $1, localStart: $2)
  })
  lazy var account: any AccountService = AccountServices.make(
    storeURLs: store.accountFiles?.storeURLs ?? [],
    stopSync: { [unowned self] in await self.stopAccountSync() },
    drainWrites: { [unowned self] in await self.flow?.drainForErase() },
    cleanup: { [unowned self] in try await self.cleanUp(erase: $0) })
  lazy var flow: CaregiverFlow? = store.accountFiles.map { files in
    CaregiversScreen.makeFlow(
      store: store, account: account, directory: files.directory,
      stopSync: { [unowned self] in await self.stopMembershipSync() })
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
    FeedTimers.reconcile(events, practiceAuthor: member.join, localStart: localStart)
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
    // Local erase drops credentials before erasing files. Unregister while still signed in.
    if account.isErasing {
      await stopMembershipSync()
    } else {
      flow?.disconnectingUser = flow?.currentUser
      await live.stop()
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
      // Explicit local recovery may have no usable session. Keep a failed removal
      // on disk; it must finish under the old identity before another device binds.
      try? await devices.update(member: nil, token: nil, eligible: { nil })
    case .deletionRecovery(confirmed: true, _, _):
      // The account DELETE already cascaded to its devices.
      try await devices.update(
        member: nil, token: nil, eligible: { nil }, deletedUser: account.confirmedDeletedUser)
    default:
      try await devices.update(member: nil, token: nil, eligible: { nil })
    }
  }

  private var allowsPush: Bool {
    guard !SyncPolicy.realDataEnabled, store.sharingSourceJournal === CareJournal.shared else {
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

  func selectForegroundWidget() {
    let mode: CareWidgetFile.Mode = allowsPush && member != nil ? .membershipPractice : .real
    if (try? CareWidgetFile.selectForPublication(mode, normalLaunch: true)) == true {
      SnapshotPublisher.reloadNow()
    }
  }

  func accountChanged() {
    if flow?.disconnectingUser != flow?.currentUser { flow?.disconnectingUser = nil }
  }

  func membershipChanged(previous: CaregiverFlow.LiveMembership?) async {
    if allowsPush, previous != nil, previous != member {
      timerTokens.select(nil)
      await FeedTimers.clear(practice: true)
      try? clearSnapshot()
    }
    await reconcile(requestToken: true)
  }

  func reconcile(requestToken: Bool) async {
    guard allowsPush else { return }
    let current = member
    timerTokens.select(current)
    if current == nil { try? clearSnapshot() }
    if current != nil, requestToken { UIApplication.shared.registerForRemoteNotifications() }
    try? await devices.update(
      member: current, token: requestToken ? nil : token, eligible: { self.member })
  }

  func registered(_ value: Data) async {
    guard allowsPush else { return }
    token = value
    guard member != nil else { return }
    await reconcile(requestToken: false)
  }

  func restoreTimerObservers() async {
    // ActivityKit can wake the process for a token without presenting a scene.
    guard allowsPush, let flow, flow.currentUser != nil else { return }
    try? await flow.restoreForPush()
    guard let current = member else { return }
    timerTokens.select(current)
    await live.restoreTimers(flow: flow)
  }

  func fetch() async -> PracticeLiveSync.FetchResult {
    guard allowsPush, let flow else { return .noData }
    guard let user = flow.currentUser, flow.disconnectingUser != user else {
      try? clearSnapshot()
      return .noData
    }
    do { try await flow.restoreForPush() } catch { return .failed }
    guard member != nil else {
      try? clearSnapshot()
      return .noData
    }
    guard !Task.isCancelled else { return .noData }
    let result = await live.fetch(flow: flow)
    if member == nil { await reconcile(requestToken: false) }
    return result
  }

  private func clearSnapshot() throws {
    let cleared = try CareWidgetFile.clearPractice()
    // An unreadable selection already hides the snapshot; it must not prevent sign-out.
    let selected = (try? CareWidgetFile.selectForPublication(.real)) == true
    if cleared || selected {
      WidgetCenter.shared.reloadTimelines(ofKind: CareWidgetFile.kind)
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
    let file = PushDeviceFile(
      directory: URL.applicationSupportDirectory.appending(path: "PushDevice"),
      project: CaregiverIdentity.project)
    return PushDevices(
      load: file.read, save: file.write,
      connect: { user in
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
        return Connection(
          register: { binding, token in
            try await database.rpc(
              "register_push_device",
              params: [
                "p_device": binding.device.uuidString, "p_log": binding.member.log.uuidString,
                "p_token": token, "p_caregiver": binding.member.join.uuidString,
              ]
            ).execute()
          },
          remove: { binding in
            try await database.from("devices").delete().eq("id", value: binding.device)
              .eq("user_id", value: user).eq("log_id", value: binding.member.log).execute()
          },
          registerTimer: { binding, token, sessionID in
            var params = [
              "p_device": binding.device.uuidString, "p_log": binding.member.log.uuidString,
              "p_token": token, "p_caregiver": binding.member.join.uuidString,
            ]
            params["p_session"] = sessionID?.uuidString
            try await database.rpc("register_timer_token", params: params).execute()
          })
      })
  }

  private static let network: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    return URLSession(configuration: configuration)
  }()
}
