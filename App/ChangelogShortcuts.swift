import AppIntents
import Core
import Foundation

extension MilkTypeOption {
  fileprivate var milk: MilkType { self == .breastMilk ? .breastMilk : .formula }
}

enum NursingSideOption: String, AppEnum {
  case left, right, both

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Nursing side"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .left: "the left side", .right: "the right side", .both: "both sides",
  ]

  fileprivate var side: Side {
    switch self {
    case .left: .left
    case .right: .right
    case .both: .both
    }
  }
}

extension DiaperKindOption {
  var diaperKind: DiaperKind {
    switch self {
    case .wet: .wet
    case .dirty: .dirty
    case .mixed: .mixed
    }
  }
}

extension LogBottleIntent {
  @MainActor
  func reply(env: ShortcutEnvironment) async throws -> String {
    let access = try await env.realAccess()
    var volume: Volume?
    if let amount {
      guard amount.isFinite, amount > 0 else {
        throw CareIntentError(message: "Enter an amount greater than zero, or leave it blank.")
      }
      volume = env.volume(amount)
    }
    return try await env.saveVerified(
      .bottle(amount: volume, milk: milk?.milk), label: "Bottle", noun: "bottle", access: access)
  }
}

struct StartNursingIntent: AppIntent {
  static let title: LocalizedStringResource = "Start nursing"
  static let openAppWhenRun = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @Parameter(title: "Side") var side: NursingSideOption?

  @MainActor
  func reply(env: ShortcutEnvironment) async -> String {
    await env.save(.nursingStart(side: side?.side), label: "Feed", noun: "feed")
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    // Not counted: nothing in reports tells that a timer was started.
    let text = await reply(env: .live)
    return .result(dialog: "\(text)")
  }
}

struct StopNursingIntent: AppIntent {
  static let title: LocalizedStringResource = "Stop nursing"
  static let openAppWhenRun = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @MainActor
  func reply(env: ShortcutEnvironment) async -> String {
    await NursingTimer.stop(env: env, idle: "Nursing isn't running.")
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .fromSiri())
    return .result(dialog: "\(text)")
  }
}

@MainActor
struct NursingTimer {
  let open: CareEvent?
  let access: DemoModeStore.Access

  init(env: ShortcutEnvironment, access: DemoModeStore.Access? = nil) async throws {
    let access = if let access { access } else { try await env.realAccess() }
    self.access = access
    open = try await env.withJournal(access) { try Core.Summary(events: $0.load()).openNursing }
  }

  static func stop(env: ShortcutEnvironment, idle: String) async -> String {
    do {
      return try await Self(env: env).stop(env: env, idle: idle)
    } catch {
      return failure(error, env: env)
    }
  }

  static func failure(_ error: any Error, env: ShortcutEnvironment) -> String {
    if let error = error as? CareIntentError { return error.message }
    return CareLog.needsFirstUnlock(error, protectedDataAvailable: env.protectedDataAvailable())
      ? ShortcutEnvironment.unlockReply : ShortcutEnvironment.saveFailed
  }

  func stop(
    env: ShortcutEnvironment, idle: String, now: @escaping @Sendable () -> Date = { .now }
  ) async -> String {
    guard let open else { return idle }
    do {
      let store = try await env.enrolledStore(access)
      let author = store?.localAuthor
      let publisher = env.publisher
      let stop = try await env.withJournal(access) { journal in
        try CareLog.stopObserved(
          nursingID: open.id, at: now(), journal: journal, publisher: publisher, author: author)
      }
      guard let stop else { return "The timer changed. Open Changelog to check." }
      try await env.finishSave(store, access: access)
      let duration = FeedText.pastDuration(
        seconds: stop.date.timeIntervalSince(open.date), spoken: true, startsSentence: true)
      return "Nursing stopped. \(duration)."
    } catch {
      return Self.failure(error, env: env)
    }
  }
}

struct StopTimerIntent: AppIntent {
  static let title: LocalizedStringResource = "Stop timer"
  static let openAppWhenRun = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @MainActor
  func reply(env: ShortcutEnvironment) async -> String {
    await NursingTimer.stop(env: env, idle: "Nothing is running.")
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .fromSiri())
    return .result(dialog: "\(text)")
  }
}

struct LogDiaperIntent: AppIntent {
  static let title: LocalizedStringResource = "Log a diaper"
  static let openAppWhenRun = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @Parameter(title: "Kind") var kind: DiaperKindOption

  @MainActor
  func reply(env: ShortcutEnvironment) async -> String {
    await env.save(
      .diaper(kind.diaperKind), label: "\(kind.rawValue.capitalized) diaper", noun: "diaper")
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .fromSiri())
    return .result(dialog: "\(text)")
  }
}

struct LastFeedIntent: AppIntent {
  static let title: LocalizedStringResource = "When was the last feed?"
  static let openAppWhenRun = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @MainActor
  func reply(env: ShortcutEnvironment) async -> String {
    do {
      let access = try await env.realAccess()
      let summary = try await env.withJournal(access) { Core.Summary(events: try $0.load()) }
      let bottle = summary.lastBottle
      let end = summary.lastNursingEnd
      let priorDate = max(bottle?.date ?? .distantPast, end ?? .distantPast)
      if let start = summary.openNursing, start.date >= priorDate {
        let time = start.date.formatted(date: .omitted, time: .shortened)
        return "\(FeedText.nursingTitle(summary.openSide)), started \(time), still running."
      }
      if let end, end >= (bottle?.date ?? .distantPast) {
        let age = FeedText.ago(end, now: .now, spoken: true)
        if let split = summary.lastNursingSplit {
          return "\(FeedText.nursingSplitLines(split).spoken) Ended \(age)."
        }
        return "\(FeedText.nursingTitle(summary.lastNursingSide)), ended \(age)."
      }
      if let bottle, case .bottle(let volume, _) = bottle.kind {
        let unit = env.volumeUnit
        let amount =
          volume.map {
            ", \($0.formattedValue(in: unit)) \(unit.displayName)"
          } ?? ""
        return "Last feed: bottle\(amount), \(FeedText.ago(bottle.date, now: .now, spoken: true))."
      }
      return "No feeds yet."
    } catch {
      if let error = error as? CareIntentError { return error.message }
      return CareLog.needsFirstUnlock(error, protectedDataAvailable: env.protectedDataAvailable())
        ? ShortcutEnvironment.unlockReply : "Couldn't read the last feed. Open Changelog to check."
    }
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .fromSiri())
    return .result(dialog: "\(text)")
  }
}

struct ChangelogShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: LogBottleIntent(), phrases: ["Log a bottle in \(.applicationName)"],
      shortTitle: "Log a bottle", systemImageName: "waterbottle")
    AppShortcut(
      intent: StartNursingIntent(),
      phrases: [
        "Start nursing in \(.applicationName)",
        "Start nursing on \(\.$side) in \(.applicationName)",
      ], shortTitle: "Start nursing", systemImageName: "timer")
    AppShortcut(
      intent: StopNursingIntent(), phrases: ["Stop nursing in \(.applicationName)"],
      shortTitle: "Stop nursing", systemImageName: "stop.circle")
    AppShortcut(
      intent: LogDiaperIntent(), phrases: ["Log a \(\.$kind) diaper in \(.applicationName)"],
      shortTitle: "Log a diaper", systemImageName: "drop")
    AppShortcut(
      intent: LastFeedIntent(), phrases: ["When was the last feed in \(.applicationName)"],
      shortTitle: "Last feed", systemImageName: "clock")
    AppShortcut(
      intent: LogPumpIntent(), phrases: ["Log a pump in \(.applicationName)"],
      shortTitle: "Log a pump", systemImageName: "drop")
    AppShortcut(
      intent: StopTimerIntent(),
      phrases: ["Stop timer in \(.applicationName)", "Stop in \(.applicationName)"],
      shortTitle: "Stop timer", systemImageName: "stop.circle")
  }
}
