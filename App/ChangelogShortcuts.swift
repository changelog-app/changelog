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
    await TimerStops.named(.nursing, env: env)
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .live)
    return .result(dialog: "\(text)")
  }
}

enum TimerChoice: Sendable { case nursing, pumping, both }

@MainActor
struct TimerStops {
  let nursing: CareEvent?
  let pump: CareEvent?
  let access: DemoModeStore.Access

  init(env: ShortcutEnvironment, access: DemoModeStore.Access? = nil) async throws {
    let access = if let access { access } else { try await env.realAccess() }
    self.access = access
    let summary = try await env.withJournal(access) { Core.Summary(events: try $0.load()) }
    nursing = summary.openNursing
    pump = summary.openPump
  }

  static func named(_ choice: TimerChoice, env: ShortcutEnvironment) async -> String {
    do {
      let stops = try await Self(env: env)
      return await stops.stop(choice, env: env)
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
    _ choice: TimerChoice, env: ShortcutEnvironment, now: @escaping @Sendable () -> Date = { .now }
  ) async -> String {
    let observedNursing = choice == .pumping ? nil : nursing
    let observedPump = choice == .nursing ? nil : pump
    do {
      let store = try await env.enrolledStore(access)
      let author = store?.localAuthor
      let publisher = env.publisher
      let stops = try await env.withJournal(access) { journal in
        try CareLog.stopObserved(
          nursingID: observedNursing?.id, pumpID: observedPump?.id, at: now(), journal: journal,
          publisher: publisher, author: author)
      }
      if !stops.isEmpty { try await env.finishSave(store, access: access) }
      if stops.count == 2 { return "Both stopped and saved." }
      if let stop = stops.first {
        switch (stop.kind, observedNursing, observedPump) {
        case (.nursingStop, let start?, _):
          let duration = FeedText.pastDuration(
            seconds: stop.date.timeIntervalSince(start.date), spoken: true, startsSentence: true)
          return "Nursing stopped. \(duration)."
        case (.pumpStop, _, let start?):
          let duration = FeedText.pastDuration(
            seconds: stop.date.timeIntervalSince(start.date), spoken: true, startsSentence: true)
          return "Pumping stopped. \(duration). Add the amount in Changelog."
        default: return ShortcutEnvironment.saveFailed
        }
      }
      if observedNursing != nil || observedPump != nil {
        return "The timers changed. Open Changelog to check."
      }
      switch choice {
      case .nursing: return "Nursing isn't running."
      case .pumping: return "Pumping isn't running."
      case .both: return "Nothing is running."
      }
    } catch {
      return Self.failure(error, env: env)
    }
  }
}

struct StopTimerIntent: AppIntent {
  static let title: LocalizedStringResource = "Stop timer"
  static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  private func chooseTimers() async throws -> TimerChoice {
    let nursing = IntentChoiceOption(title: "Nursing")
    let pump = IntentChoiceOption(title: "Pumping")
    let both = IntentChoiceOption(title: "Both")
    let selected = try await requestChoice(
      between: [nursing, pump, both, .cancel], dialog: "Stop nursing, pumping, or both?")
    if selected == nursing { return .nursing }
    if selected == pump { return .pumping }
    if selected == both { return .both }
    throw CancellationError()
  }

  @MainActor
  func reply(
    env: ShortcutEnvironment, choose: @MainActor () async throws -> TimerChoice
  ) async throws -> String {
    let stops: TimerStops
    do {
      stops = try await TimerStops(env: env)
    } catch {
      return TimerStops.failure(error, env: env)
    }
    let choice: TimerChoice
    switch (stops.nursing, stops.pump) {
    case (nil, nil): return "Nothing is running."
    case (_, nil): choice = .nursing
    case (nil, _): choice = .pumping
    default:
      do {
        choice = try await choose()
      } catch {
        if error is CancellationError || (error as? CocoaError)?.code == .userCancelled {
          throw error
        }
        do {
          try await env.check(stops.access)
        } catch {
          return TimerStops.failure(error, env: env)
        }
        throw error
      }
    }
    try Task.checkCancellation()
    return await stops.stop(choice, env: env)
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog & OpensIntent {
    do {
      let text = try await reply(env: .live) { try await chooseTimers() }
      return .result(dialog: "\(text)")
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as CocoaError where error.code == .userCancelled {
      throw error
    } catch {
      try Task.checkCancellation()
      let dialog: IntentDialog = "Open Changelog to choose which timer to stop."
      if systemContext.currentMode.canContinueInForeground {
        let result: IntentResultContainer<Never, Never, Never, IntentDialog> =
          .result(opensIntent: OpenTodayForTimerIntent(), dialog: dialog)
        return result
      }
      return .result(dialog: dialog)
    }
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
    let text = await reply(env: .live)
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
        return "\(nursingTitle(summary.openSide)), started \(time), still running."
      }
      if let end, end >= (bottle?.date ?? .distantPast) {
        let age = FeedText.ago(end, now: .now, spoken: true)
        return "\(nursingTitle(summary.lastNursingSide)), ended \(age)."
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

  private func nursingTitle(_ side: Side?) -> String {
    switch side {
    case .left: "Nursing, left side"
    case .right: "Nursing, right side"
    case .both: "Nursing, both sides"
    case nil: "Nursing"
    }
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .live)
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
      intent: StartPumpingIntent(), phrases: ["Start pumping in \(.applicationName)"],
      shortTitle: "Start pumping", systemImageName: "timer")
    AppShortcut(
      intent: StopPumpingIntent(), phrases: ["Stop pumping in \(.applicationName)"],
      shortTitle: "Stop pumping", systemImageName: "stop.circle")
    AppShortcut(
      intent: LogPumpIntent(), phrases: ["Log a pump in \(.applicationName)"],
      shortTitle: "Log a pump", systemImageName: "drop")
    AppShortcut(
      intent: StopTimerIntent(),
      phrases: ["Stop timer in \(.applicationName)", "Stop in \(.applicationName)"],
      shortTitle: "Stop timer", systemImageName: "stop.circle")
  }
}
