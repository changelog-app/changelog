import Core
import Foundation
import WidgetKit

struct CareWidgetEntry: WidgetKit.TimelineEntry {
  let date: Date
  let content: CareWidgetContent

  var isEmptyPractice: Bool {
    guard case .ready(let snapshot) = content, snapshot.practice == true else { return false }
    return snapshot.runningFeedStart == nil && snapshot.lastFeedStart == nil
      && snapshot.lastDiaper == nil
  }

  var retryDate: Date? {
    switch content {
    case .unavailable, .practiceUnavailable, .demoMode: return date.addingTimeInterval(15 * 60)
    case .ready where isEmptyPractice: return date.addingTimeInterval(60 * 60)
    default: return nil
    }
  }

  private var estimateMinute: TimeInterval? {
    guard !content.practice, let snapshot = content.snapshot, snapshot.runningFeedStart == nil
    else { return nil }
    return snapshot.nextFeedAround.map(EstimateStage.minute)
  }

  var timeline: WidgetKit.Timeline<Self> {
    guard case .ready = content, !isEmptyPractice else {
      return .init(entries: [self], policy: retryDate.map { .after($0) } ?? .never)
    }
    let minute = floor(date.timeIntervalSinceReferenceDate / 60) * 60
    let exact = (1...60).map { minute + Double($0 * 60) }
    // iOS stores a drawing of every entry and rejects them all past 10 MB. The ten-minute steps
    // show only when its refresh is late.
    let late = stride(
      from: (floor((minute + 60 * 60) / 600) + 1) * 600, through: minute + 180 * 60, by: 600)
    var steps = exact + late
    // One more where “around now” begins between two of the late steps.
    if let passing = estimateMinute, !steps.contains(passing) {
      steps += [passing].filter { $0 > exact[59] && $0 <= minute + 180 * 60 }
      steps.sort()
    }
    let entries =
      [self]
      + steps.map {
        Self(date: Date(timeIntervalSinceReferenceDate: $0), content: content)
      }
    return .init(entries: entries, policy: .after(date.addingTimeInterval(60 * 60)))
  }
}

struct CareWidgetProvider: TimelineProvider {
  struct Sources: Sendable {
    var projection: @Sendable () throws -> DemoModeProjection = CareWidgetFile.demoProjection
    var selection: @Sendable () throws -> CareWidgetFile.Selection? = {
      guard !WidgetCredentials.eraseBlocked else { throw CocoaError(.fileReadNoPermission) }
      return try CareWidgetFile.selection()
    }
    var access: @Sendable () throws -> WidgetCredentials.Access? = WidgetCredentials.read
    var fallback: @Sendable (CareWidgetFile.Member) throws -> CareWidgetFile.Fallback? = {
      try CareWidgetFile.fallback(for: $0)
    }
    var known: @Sendable (CareWidgetFile.Member) throws -> CareWidgetFile.Known? = {
      try CareWidgetFile.known(for: $0)
    }
    var phone: @Sendable () throws -> PhoneWidgetState? = { try CareWidgetFile.phone() }
    var fetch: @Sendable (URL, Data) async throws -> PracticeWidgetTimes = PracticeWidgetRequest
      .fetch
  }

  let read: @Sendable () throws -> WidgetSnapshot?
  let sources: Sources
  private let previewEstimate: Bool

  init(
    sources: Sources = Sources(),
    previewEstimate: Bool = false,
    read: @escaping @Sendable () throws -> WidgetSnapshot? = CareWidgetFile.read
  ) {
    self.sources = sources
    self.previewEstimate = previewEstimate
    self.read = read
  }

  func placeholder(in context: Context) -> CareWidgetEntry {
    entry(isPreview: true)
  }

  func getSnapshot(in context: Context, completion: @escaping @Sendable (CareWidgetEntry) -> Void) {
    let preview = context.isPreview
    Task { completion(await refreshedEntry(isPreview: preview)) }
  }

  func getTimeline(
    in context: Context,
    completion: @escaping @Sendable (WidgetKit.Timeline<CareWidgetEntry>) -> Void
  ) {
    let preview = context.isPreview
    Task { completion(await refreshedEntry(isPreview: preview).timeline) }
  }

  func refreshedEntry(isPreview: Bool) async -> CareWidgetEntry {
    guard !isPreview else { return entry(isPreview: true) }
    do {
      let projection = try sources.projection()
      if let hidden = hiddenEntry(for: projection) { return hidden }
      let legacy = await refreshExistingSelection()
      let latest = try sources.projection()
      guard latest == projection else {
        return hiddenEntry(for: latest) ?? CareWidgetEntry(date: .now, content: .unavailable)
      }
      return legacy
    } catch {
      return CareWidgetEntry(date: .now, content: .unavailable)
    }
  }

  private func hiddenEntry(for projection: DemoModeProjection) -> CareWidgetEntry? {
    switch projection {
    case .demo: CareWidgetEntry(date: .now, content: .demoMode)
    case .unavailable: CareWidgetEntry(date: .now, content: .unavailable)
    case .real: nil
    }
  }

  private func refreshExistingSelection() async -> CareWidgetEntry {
    do {
      let selection = try sources.selection()
      if selection?.mode == .practice { return CareWidgetEntry(date: .now, content: .emptyDemo) }
      if let selection, selection.mode == .real, let member = selection.member {
        if SyncPolicy.realDataEnabled { return try await refreshReal(selection, member: member) }
      }
      guard let selected = selection, selected.mode == .membershipPractice else {
        let local = entry(isPreview: false)
        guard selection == (try sources.selection()) else {
          return CareWidgetEntry(date: .now, content: .unavailable)
        }
        return local
      }
      let unavailable = CareWidgetEntry(date: .now, content: .practiceUnavailable)
      guard !SyncPolicy.realDataEnabled, let member = selected.member else { return unavailable }
      guard let result = try await refreshPractice(selected, member: member) else {
        return CareWidgetEntry(date: .now, content: .unavailable)
      }
      guard
        let snapshot = PracticeWidgetTimes.choose(
          server: result.server, fallback: result.local?.snapshot,
          hasPendingUploads: result.local?.hasPendingUploads == true)
      else { return unavailable }
      return CareWidgetEntry(date: .now, content: .ready(snapshot))
    } catch { return CareWidgetEntry(date: .now, content: .unavailable) }
  }

  private func refreshReal(
    _ selected: CareWidgetFile.Selection, member: CareWidgetFile.Member
  ) async throws -> CareWidgetEntry {
    // A save in between must not look shared. The app writes the last of these first.
    let known = try? sources.known(member)
    let local = try read()
    let phone = try? sources.phone()
    guard local?.practice != true else { return CareWidgetEntry(date: .now, content: .unavailable) }
    guard let access = try? sources.access(), access.real == true, access.member == member,
      let server = try? await sources.fetch(access.endpoint, access.key),
      (try? sources.access()) == access, try read() == local, (try? sources.phone()) == phone,
      try sources.selection() == selected
    else {
      let latest = entry(isPreview: false)
      guard try sources.selection() == selected else {
        return CareWidgetEntry(date: .now, content: .unavailable)
      }
      return latest
    }
    let snapshot = WidgetSnapshot.showing(
      server: server, known: known?.times, shared: known?.shared, local: local, phone: phone)
    return CareWidgetEntry(date: .now, content: .ready(snapshot))
  }

  private func refreshPractice(
    _ selected: CareWidgetFile.Selection, member: CareWidgetFile.Member
  ) async throws -> (server: PracticeWidgetTimes?, local: CareWidgetFile.Fallback?)? {
    var local = try sources.fallback(member)
    guard let access = try? sources.access(), access.real != true, member == access.member else {
      return selected == (try sources.selection()) ? (nil, local) : nil
    }

    // If a save raced the first request, give the server one chance to catch up.
    for attempt in 0...1 {
      let server = try? await sources.fetch(access.endpoint, access.key)
      let latest = try sources.fallback(member)
      guard selected == (try sources.selection()), local == nil || latest != nil else {
        return nil
      }
      guard (try? sources.access()) == access else { return (nil, latest) }
      if latest == local { return (server, latest) }
      if attempt == 1 { return (nil, latest) }
      local = latest
    }
    return (nil, local)
  }

  func entry(isPreview: Bool, now: Date = .now) -> CareWidgetEntry {
    if isPreview {
      if previewEstimate {
        let feed = CareEvent(date: now - 125 * 60, kind: .bottle(amount: nil))
        let snapshot = WidgetSnapshot(
          summary: Core.Summary(events: [feed]), generatedAt: now, intervalMinutes: 180)
        return CareWidgetEntry(date: now, content: .ready(snapshot))
      }
      let sample = Core.Summary(events: [
        CareEvent(date: now.addingTimeInterval(-8 * 60), kind: .nursingStart(side: .left)),
        CareEvent(date: now.addingTimeInterval(-45 * 60), kind: .diaper(.wet)),
        CareEvent(
          date: now.addingTimeInterval(-95 * 60),
          kind: .bottle(amount: Volume(value: 90, unit: .milliliters))),
        CareEvent(date: now.addingTimeInterval(-130 * 60), kind: .diaper(.mixed)),
        CareEvent(
          date: now.addingTimeInterval(-215 * 60),
          kind: .bottle(amount: Volume(value: 60, unit: .milliliters))),
      ])
      return CareWidgetEntry(
        date: now, content: .ready(WidgetSnapshot(summary: sample, generatedAt: now)))
    }

    do {
      guard let snapshot = try read() else { return CareWidgetEntry(date: now, content: .empty) }
      let dates = [
        snapshot.runningFeedStart, snapshot.lastFeedStart, snapshot.lastDiaper,
      ]
      if dates.allSatisfy({ $0 == nil }) && snapshot.practice != true {
        return CareWidgetEntry(date: now, content: .empty)
      }
      return CareWidgetEntry(date: now, content: .ready(snapshot))
    } catch {
      return CareWidgetEntry(date: now, content: .unavailable)
    }
  }
}

private final class PracticeWidgetRequest: NSObject, URLSessionTaskDelegate {
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 5
    configuration.timeoutIntervalForResource = 5
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    return URLSession(
      configuration: configuration, delegate: PracticeWidgetRequest(), delegateQueue: nil)
  }()

  static func fetch(endpoint: URL, key: Data) async throws -> PracticeWidgetTimes {
    guard endpoint.scheme == "https", key.count == 32 else { throw URLError(.badURL) }
    var request = URLRequest(
      url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
    let header = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    request.setValue(header, forHTTPHeaderField: "x-widget-key")
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }

    return try JSONDecoder().decode(PracticeWidgetTimes.self, from: data)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    // Never forward the widget key to a redirected endpoint.
    completionHandler(nil)
  }
}

extension WidgetCredentials.Access {
  fileprivate var member: CareWidgetFile.Member { .init(user: user, log: log, join: join) }
}
