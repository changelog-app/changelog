import Core
import Foundation
import WidgetKit

struct CareWidgetEntry: WidgetKit.TimelineEntry, Equatable {
  let date: Date
  let content: CareWidgetContent

  var isEmptyPractice: Bool {
    guard case .ready(let snapshot) = content, snapshot.practice == true else { return false }
    return snapshot.runningFeedStart == nil && snapshot.lastFeedStart == nil
      && snapshot.lastDiaper == nil
  }

  /// Times stay. What this phone has is no total while it lacks a part of the log.
  var withoutTotals: Self {
    guard case .ready(let snapshot) = content else { return self }
    return Self(date: date, content: .ready(snapshot.withoutTotals))
  }

  var retryDate: Date? {
    switch content {
    case .unavailable, .demoMode: return date.addingTimeInterval(15 * 60)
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
    var known: @Sendable (CareWidgetFile.Member) throws -> CareWidgetFile.Known? = {
      try CareWidgetFile.known(for: $0)
    }
    var phone: @Sendable () throws -> PhoneWidgetState? = { try CareWidgetFile.phone() }
    var fetch: @Sendable (WidgetCredentials.Access) async throws -> LogWidgetAnswer = {
      try await WidgetLogRequest.fetch($0)
    }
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
        return try await refreshReal(selection, member: member)
      }
      let local = entry(isPreview: false)
      guard selection == (try sources.selection()) else {
        return CareWidgetEntry(date: .now, content: .unavailable)
      }
      return local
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
      let answer = try? await sources.fetch(access),
      (try? sources.access()) == access, try read() == local, (try? sources.phone()) == phone,
      try sources.selection() == selected
    else {
      let latest = entry(isPreview: false)
      guard try sources.selection() == selected else {
        return CareWidgetEntry(date: .now, content: .unavailable)
      }
      return known?.hasGap == true ? latest.withoutTotals : latest
    }
    guard
      let snapshot = WidgetSnapshot.showing(
        answer, known: known?.upload, shared: known?.shared, local: local, phone: phone)
    else { return CareWidgetEntry(date: .now, content: .empty) }
    let shown = CareWidgetEntry(date: .now, content: .ready(snapshot))
    return known?.hasGap == true ? shown.withoutTotals : shown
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

extension WidgetCredentials.Access {
  fileprivate var member: CareWidgetFile.Member { .init(user: user, log: log, join: join) }
}
