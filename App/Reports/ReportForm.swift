import Core
import Foundation

extension ReportFilter {
  /// What a value must look like to leave the iPhone.
  enum Form {
    case release, version, digits, number, word, model, address, uuid, failure, numbers, file,
      thread
    case cause, times, problem
    case oneOf([String])

    fileprivate func fits(_ text: String) -> Bool {
      switch self {
      case .oneOf(let values): values.contains(text)
      case .cause: ReportCause.isKnown(text)
      case .problem: ReportProblem(rawValue: text) != nil
      case .release:
        text.wholeMatch(of: /com\.kivarsha\.changelog@[0-9.]{1,12}\+[0-9]{1,10}/) != nil
      case .version: text.wholeMatch(of: /[0-9]{1,4}(\.[0-9]{1,4}){0,3}/) != nil
      case .digits: text.wholeMatch(of: /[0-9]{1,10}/) != nil
      case .number: text.wholeMatch(of: /[0-9]{1,20}/) != nil
      case .times: text.wholeMatch(of: /[0-9]{1,5}/) != nil
      case .word:
        Self.words.contains(text) || text.wholeMatch(of: /[0-9]{2}[A-Z][0-9]{1,5}[a-z]?/) != nil
      case .model: text.wholeMatch(of: /(iPhone|iPad)[0-9]{1,3},[0-9]{1,3}|simulator/) != nil
      case .address: text.wholeMatch(of: /0x[0-9a-f]{1,16}/) != nil
      case .uuid: UUID(uuidString: text) != nil
      case .failure:
        text.wholeMatch(
          of:
            /EXC_[A-Z_]{1,30}|SIG[A-Z]{2,6}|MX[A-Za-z]{1,40}|NS[A-Za-z]{1,40}Exception|C\+\+ Exception/
        ) != nil
      case .numbers:
        text.wholeMatch(
          of:
            /(MXHangDiagnostic hang|MXAppLaunchDiagnostic launch)Duration:[0-9.,]{1,12} ?[a-z]{1,4}\.?/
        )
          != nil
          || text.wholeMatch(
            of:
              /MachException Type:(nil|[0-9]{1,6}) Code:(nil|-?[0-9]{1,12}) Signal:(nil|[0-9]{1,3})/
          ) != nil
      // A system library or ours. Nobody's text ends up as the name of a loaded file.
      case .file: text.wholeMatch(of: /[A-Za-z0-9_.+\-]{1,80}/) != nil
      // iOS's and the libraries' own names.
      case .thread:
        text == "main"
          || text.wholeMatch(of: /(com\.apple|com\.kivarsha|io\.sentry)\.[A-Za-z0-9_.\-]{1,80}/)
            != nil
      }
    }

    private static let words: Set<String> = [
      "iOS", "iPhone", "iPad", "arm64", "arm64e", "x86_64", "macho", "mach", "signal",
      "nsexception", "cpp_exception", "MXCrashDiagnostic", "mx_hang_diagnostic",
      "mx_app_launch_diagnostic", "mx_memory_exception",
    ]
  }

  static func text(_ value: Any?, _ form: Form) -> String? {
    guard let text = value as? String, form.fits(text) else { return nil }
    return text
  }

  /// The path holds the ID of this installation's folder.
  static func file(_ path: String?) -> String? {
    text(path?.split(separator: "/").last.map(String.init), .file)
  }

  static let environment = "production"

  // MARK: What we say ourselves

  static let problem = "problem"
  static let cause = "cause"
  static let request = "request"
  /// How often it happened since the last report about it.
  static let times = "times"
  /// When it was said. Sentry has no place for that in a log, so it travels like this up to the filter.
  static let time = "time"

  /// The fields of a note, with what each can say.
  static let said: [String: Form] = {
    let words = Form.oneOf(ReportWord.allCases.map(\.rawValue))
    return ReportField.allCases.reduce(
      into: [
        problem: .problem, cause: .cause,
        request: .oneOf(ReportRequest.allCases.map(\.rawValue)), times: .times,
      ]
    ) { $0[$1.rawValue] = words }
  }()

  /// What Sentry adds to each log and number about the app and the iPhone.
  static let phone: [String: Form] = [
    "sentry.release": .release, "sentry.sdk.name": .oneOf(["sentry.cocoa"]),
    "sentry.sdk.version": .version, "os.name": .word, "os.version": .version,
    "device.model": .model, "device.family": .word,
  ]
}
