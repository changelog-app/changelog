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
    let date = ended ?? now
    guard (0...86_400).contains(now.timeIntervalSince(date)) else {
      return "Choose an end time in the past 24 hours."
    }
    return try await env.saveVerified(
      .pump(amount: amount.map(env.volume), duration: minutes.map { Double($0 * 60) }),
      label: "Pump", noun: "pump", at: date, access: access)
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = await reply(env: .fromSiri())
    return .result(dialog: "\(text)")
  }
}
