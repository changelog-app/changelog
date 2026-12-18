import Foundation
public protocol TimelineEntry {}
public protocol TimelineProvider {}
public struct Context { public let isPreview: Bool }
public enum TimelineReloadPolicy { case never, after(Date) }
public struct Timeline<E: TimelineEntry> { public let entries: [E]; public init(entries: [E], policy: TimelineReloadPolicy) { self.entries = entries } }
