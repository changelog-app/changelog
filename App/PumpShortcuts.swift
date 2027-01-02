import AppIntents
import Core
import Foundation

struct OpenTodayForTimerIntent: AppIntent {
  static let title: LocalizedStringResource = "Open Today in Changelog"
  static let supportedModes: IntentModes = .foreground(.immediate)
  static let isDiscoverable = false
  static let notification = Notification.Name("OpenTodayForTimer")

  @MainActor
  func perform() async throws -> some IntentResult {
    NotificationCenter.default.post(name: Self.notification, object: nil)
    return .result()
  }
}

struct LogPumpIntent: AppIntent {
  static let title: LocalizedStringResource = "Log a pump"
  static let openAppWhenRun = false
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @Parameter(title: "Amount") var amount: Double?
  @Parameter(title: "Duration in minutes") var minutes: Int?
  @Parameter(title: "Ended") var ended: Date?
  @Parameter(title: "Started") var started: Date?

  @MainActor
  func reply(env: ShortcutEnvironment, now: Date = .now) async -> String {
    do {
      return try await save(env: env, now: now, access: env.realAccess())
    } catch {
      return error.localizedDescription
    }
  }

  @MainActor
  private func save(
    env: ShortcutEnvironment, now: Date, access: DemoModeStore.Access
  ) async throws -> String {
    if let amount, !amount.isFinite || amount <= 0 {
      return "Enter an amount greater than zero, or leave it blank."
    }
    if let minutes, !(1...90).contains(minutes) {
      return "Enter a duration from 1 to 90 minutes, or leave it blank."
    }
    guard started == nil || ended == nil else { return "Give either Started or Ended." }
    let date = started ?? ended ?? now
    guard (0...86_400).contains(now.timeIntervalSince(date)) else {
      return "Choose \(started == nil ? "an end" : "a start") time in the past 24 hours."
    }
    let amount = amount.map(env.volume)
    let duration = minutes.map { TimeInterval($0 * 60) }
    let startGiven = started != nil
    let (end, issue) = try await read(env: env, access: access) { timeline in
      // Without a length only the start is saved: the given one, or counted back from the end.
      let moved =
        startGiven
        ? duration ?? 0
        : duration == nil ? -60 * Double(Core.Summary(timeline: timeline).pumpCountBack) : 0
      let end = date.addingTimeInterval(moved)
      return (
        end,
        CorrectionValidator.logSessionIssue(
          .pump(end: end, amount: amount, duration: duration), timeline: timeline, now: now)
      )
    }
    if let issue { return issue.logSheetMessage(pumpLength: duration) }
    return try await env.saveVerified(
      .pump(amount: amount, duration: duration), label: "Pump", noun: "pump", at: end,
      access: access)
  }

  @MainActor
  private func read<Value: Sendable>(
    env: ShortcutEnvironment, access: DemoModeStore.Access,
    _ use: @escaping @Sendable (Timeline) -> Value
  ) async throws -> Value {
    do {
      return try await env.withJournal(access) { use(Timeline(events: try $0.load())) }
    } catch {
      throw CareIntentError(message: NursingTimer.failure(error, env: env))
    }
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .fromSiri())
    return .result(dialog: "\(text)")
  }
}
