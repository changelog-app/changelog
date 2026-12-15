import AppIntents
import Foundation

struct CareIntentError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

enum MilkTypeOption: String, AppEnum {
  case breastMilk, formula

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Milk type"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .breastMilk: "Breast milk", .formula: "Formula",
  ]
}

struct LogBottleIntent: AppIntent {
  static let title: LocalizedStringResource = "Log a bottle"
  static let supportedModes: IntentModes = .background
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif

  @Parameter(title: "Amount") var amount: Double?
  @Parameter(title: "Milk type") var milk: MilkTypeOption?

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let text = try await saveBottle()
    return .result(dialog: "\(text)")
  }

  @MainActor
  private func saveBottle() async throws -> String {
    #if CONTROL_EXTENSION
      // Never create a second journal in the extension's sandbox.
      throw CareIntentError(message: "Couldn't save the bottle. Open Changelog to check.")
    #else
      return try await reply(env: .live)
    #endif
  }
}
