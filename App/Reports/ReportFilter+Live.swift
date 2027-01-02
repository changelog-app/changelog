import Core
import Foundation
import SentryWithoutUIKit

/// Logs, the steps before a crash, and numbers.
extension ReportFilter {
  func log(_ log: SentryLog) -> SentryLog? {
    guard ReportNote(rawValue: log.body) != nil else { return nil }
    let clean = SentryLog(level: log.level, body: log.body)
    clean.traceId = log.traceId
    clean.severityNumber = log.severityNumber
    clean.timestamp =
      (log.attributes[Self.time]?.value as? Double).map(Date.init(timeIntervalSince1970:))
      ?? log.timestamp
    for (name, form) in Self.said.merging(Self.phone, uniquingKeysWith: { $1 }) {
      guard let text = Self.text(log.attributes[name]?.value, form) else { continue }
      clean.setAttribute(.init(string: text), forKey: name)
    }
    clean.setAttribute(.init(string: id), forKey: "user.id")
    clean.setAttribute(.init(string: Self.environment), forKey: "sentry.environment")
    return clean
  }

  func crumb(_ crumb: Breadcrumb) -> Breadcrumb? {
    guard ReportNote(rawValue: crumb.category) != nil else { return nil }
    let clean = Breadcrumb(level: crumb.level, category: crumb.category)
    clean.timestamp = crumb.timestamp
    clean.type = "default"
    for (name, form) in Self.said {
      guard let text = Self.text(crumb.data?[name], form) else { continue }
      clean.setData(value: text, key: name)
    }
    return clean
  }

  // MARK: Numbers

  static let used = "app.used"
  static var late: SentryUnit { .generic("ms_per_s") }

  func metric(_ metric: SentryMetric) -> SentryMetric? {
    let trace = ReportTrace.allCases.first { $0.metric == metric.name }
    guard metric.name == Self.used || trace != nil else { return nil }
    var clean = metric
    clean.spanId = nil
    clean.unit = trace.map { $0 == .scroll ? Self.late : .millisecond }
    let features = Form.oneOf(ReportFeature.allCases.map(\.rawValue))
    clean.attributes = Self.phone.merging(["feature": features], uniquingKeysWith: { $1 })
      .reduce(into: [:]) { result, attribute in
        guard case .string(let value) = metric.attributes[attribute.key] else { return }
        result[attribute.key] = Self.text(value, attribute.value).map { .string($0) }
      }
    clean.attributes["user.id"] = .string(id)
    clean.attributes["sentry.environment"] = .string(Self.environment)
    return clean
  }
}
