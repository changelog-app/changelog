import ActivityKit
import Core
import Foundation

/// Only open nursing sessions in the enrolled projection can register a token.
/// While real sync is off, real-journal timers request no ActivityKit push token.
@MainActor
final class PracticeTimerTokens {
  typealias Member = PushDevices.Member
  typealias Kind = PushDevices.TokenKind
  typealias Timer = Activity<FeedTimerAttributes>

  private var member: Member?
  private var generation = 0
  private var eligible: Set<UUID> = []
  private var pushToStart: Task<Void, Never>?
  private var observations: [String: Task<Void, Never>] = [:]
  private var sources: [Kind: String] = [:]
  private var sent: [Kind: Data] = [:]
  private let current: () -> Member?
  private let devices: PushDevices

  init(devices: PushDevices, current: @escaping () -> Member?) {
    self.devices = devices
    self.current = current
  }

  func select(_ requested: Member?) {
    let enabled = UserDefaults.standard.liveActivityEnabled
    let next = enabled ? requested : nil
    if next != member {
      generation += 1
      pushToStart?.cancel()
      pushToStart = nil
      for task in observations.values { task.cancel() }
      observations.removeAll()
      sources.removeAll()
      sent.removeAll()
      eligible = []
      member = next
    }
    guard enabled else {
      Task { try? await devices.clearPushToStart() }
      return
    }
    guard let next, current() == next else { return }
    if pushToStart == nil {
      pushToStart = Task {
        for await token in Timer.pushToStartTokenUpdates {
          guard !Task.isCancelled else { return }
          await upload(token, kind: .pushToStart, member: next)
        }
      }
    }
    if let token = Timer.pushToStartToken {
      Task { await upload(token, kind: .pushToStart, member: next) }
    }
  }

  func observe(_ sessions: [Timeline.Session], member: Member) {
    guard current() == member else { return }
    select(member)
    guard self.member == member else { return }
    eligible = FeedTimerPlan.tokenSessions(
      sessions, realAuthor: member.practice ? nil : member.join)
    sources.removeAll()
    var active = Set<String>()
    for timer in Timer.activities {
      let attr = timer.attributes
      guard
        let session = FeedTimerPlan.eligibleToken(
          sessionID: attr.sessionID, byID: attr.byID, practiceAuthor: member.join,
          practiceSessions: eligible, practice: member.practice),
        timer.activityState == .active || timer.activityState == .stale
      else { continue }
      let kind = Kind.activity(session)
      sources[kind] = timer.id
      active.insert(timer.id)
      if observations[timer.id] == nil {
        observations[timer.id] = Task {
          for await token in timer.pushTokenUpdates {
            guard !Task.isCancelled else { return }
            await upload(token, kind: kind, member: member, source: timer.id)
          }
        }
      }
      if let token = timer.pushToken {
        Task { await upload(token, kind: kind, member: member, source: timer.id) }
      }
    }
    for id in Set(observations.keys).subtracting(active) {
      observations.removeValue(forKey: id)?.cancel()
    }
    sent = sent.filter { key, _ in permits(key, for: member, source: sources[key]) }
  }

  private func permits(_ kind: Kind, for member: Member, source: String?) -> Bool {
    guard UserDefaults.standard.liveActivityEnabled, member.practice == !SyncPolicy.realDataEnabled,
      self.member == member, current() == member
    else {
      return false
    }
    switch kind {
    case .pushToStart: return true
    case .activity(let id): return eligible.contains(id) && source != nil && sources[kind] == source
    case .notifications: return false
    }
  }

  private func upload(_ token: Data, kind: Kind, member: Member, source: String? = nil) async {
    guard !Task.isCancelled, !token.isEmpty, permits(kind, for: member, source: source),
      sent[kind] != token
    else { return }
    let revision = generation
    do {
      try await devices.update(
        member: member, token: token,
        eligible: {
          revision == self.generation && self.permits(kind, for: member, source: source)
            ? member : nil
        },
        kind: kind)
      if revision == generation, permits(kind, for: member, source: source) { sent[kind] = token }
    } catch {
      // The next foreground reconciliation retries the current ActivityKit token.
    }
  }
}
