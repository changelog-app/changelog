import AppIntents
import Core
import Foundation

@MainActor
struct ShortcutEnvironment {
  let journal: Journal
  let defaults: UserDefaults
  var publisher: SnapshotPublisher = .live
  var protectedDataAvailable: @MainActor @Sendable () -> Bool = CareLog.protectedDataAvailable

  static var live: Self { Self(journal: CareJournal.shared, defaults: .standard) }

  fileprivate func saveVerified(
    _ kind: CareEvent.Kind, label: String, noun: String
  ) async throws -> String {
    let result = await CareLog.commit(
      CareEvent(kind: kind), journal: journal, publisher: publisher,
      protectedDataAvailable: protectedDataAvailable)
    return switch result {
    case .saved: "\(label) saved on this iPhone."
    case .alreadyRunning(let start):
      "A feed is already running, started \(start.date.formatted(date: .omitted, time: .shortened))."
    case .notRunning: "No feed is running."
    case .feedChanged: "The running feed changed. Open Changelog to check."
    case .needsFirstUnlock: throw CareIntentError(message: Self.unlockReply)
    case .invalidCorrection, .notConfirmed:
      throw CareIntentError(message: "Couldn't save the \(noun). Open Changelog to check.")
    }
  }

  fileprivate func save(_ kind: CareEvent.Kind, label: String, noun: String) async -> String {
    do {
      return try await saveVerified(kind, label: label, noun: noun)
    } catch {
      return error.localizedDescription
    }
  }

  fileprivate static let unlockReply = "Unlock your iPhone once, then try again."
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

enum DiaperKindOption: String, AppEnum {
  case wet, dirty, mixed

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Diaper kind"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .wet: "Wet", .dirty: "Dirty", .mixed: "Mixed",
  ]

  fileprivate var diaperKind: DiaperKind {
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
    var volume: Volume?
    if let amount {
      guard amount.isFinite, amount > 0 else {
        throw CareIntentError(message: "Enter an amount greater than zero, or leave it blank.")
      }
      let unit = env.defaults.string(forKey: "bottleVolumeUnit").flatMap(VolumeUnit.init(rawValue:))
      volume = Volume(value: amount, unit: unit ?? .milliliters)
    }
    return try await env.saveVerified(.bottle(amount: volume), label: "Bottle", noun: "bottle")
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
    do {
      guard let start = Core.Summary(events: try await env.journal.load()).openNursing else {
        return "No feed is running."
      }
      return await env.save(.nursingStop(startID: start.id), label: "Feed", noun: "feed")
    } catch {
      return CareLog.needsFirstUnlock(error, protectedDataAvailable: env.protectedDataAvailable())
        ? ShortcutEnvironment.unlockReply : "Couldn't save the feed. Open Changelog to check."
    }
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .live)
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
      let summary = Core.Summary(events: try await env.journal.load())
      let bottle = summary.lastBottle
      let end = summary.lastNursingEnd
      let priorDate = max(bottle?.date ?? .distantPast, end ?? .distantPast)
      if let start = summary.openNursing, start.date >= priorDate {
        let time = start.date.formatted(date: .omitted, time: .shortened)
        return "\(nursingTitle(summary.openSide)), started \(time), still running."
      }
      if let end, end >= (bottle?.date ?? .distantPast) {
        return "\(nursingTitle(summary.lastNursingSide)), ended \(relativeTime(end))."
      }
      if let bottle, case .bottle(let volume) = bottle.kind {
        let amount =
          volume.map {
            ", \($0.value.formatted()) \($0.unit == .milliliters ? "mL" : "fl oz")"
          } ?? ""
        return "Last feed: bottle\(amount), \(relativeTime(bottle.date))."
      }
      return "No feeds yet."
    } catch {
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

  private func relativeTime(_ date: Date) -> String {
    let now = Date.now
    let interval = now.timeIntervalSince(date)
    guard abs(interval) < 86_400 else {
      return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
    }
    let minutes = Int(abs(interval)) / 60
    guard minutes > 0 else { return "just now" }
    let hours = minutes / 60
    let remainder = minutes % 60
    let parts = [hours > 0 ? "\(hours) h" : nil, remainder > 0 ? "\(remainder) min" : nil]
    let duration = parts.compactMap { $0 }.joined(separator: " ")
    return interval >= 0 ? "\(duration) ago" : "in \(duration)"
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
  }
}
