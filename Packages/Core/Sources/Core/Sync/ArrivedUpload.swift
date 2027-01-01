import Foundation

/// One upload of the shared log, as this phone could read it. The only way from outside into the
/// journal and the birth details: catch-up, joining and return all take it.
public struct ArrivedUpload: Equatable, Sendable {
  public let position: SyncCursor
  let entries: [String]
  let birthDetails: [BirthDetailsLine]
  /// Lines no phone may take.
  public let refused: Int
  /// Its box didn't open.
  public let isUnreadable: Bool

  /// - Parameter lines: As they were in the box, unchecked. Nil stands for one that isn't text.
  public init(position: SyncCursor, lines: [String?]) {
    var entries: [String] = []
    var details: [BirthDetailsLine] = []
    var refused = 0
    for line in lines {
      switch line.map(ArrivingLine.init(checking:)) {
      case .entry: entries += [line].compactMap(\.self)
      case .birthDetails:
        if let change = line.flatMap(BirthDetailsLine.init) {
          details.append(change)
        } else {
          refused += 1
        }
      case .refused, nil: refused += 1
      }
    }
    self.position = position
    (self.entries, self.birthDetails, self.refused) = (entries, details, refused)
    isUnreadable = false
  }

  public init(unreadableAt position: SyncCursor) {
    self.position = position
    (entries, birthDetails, refused, isUnreadable) = ([], [], 0, true)
  }

  /// This phone has all of it.
  public var isWhole: Bool { !isUnreadable && refused == 0 }
}

/// Everything after a position, oldest first.
public struct ArrivedUploads: Equatable, Sendable {
  public var uploads: [ArrivedUpload]
  /// The next upload comes from a newer version of the app. Nothing after it was read.
  public var needsUpdate: Bool
  /// This phone has all of what it read.
  public var isWhole: Bool { uploads.allSatisfy(\.isWhole) }

  public init(uploads: [ArrivedUpload] = [], needsUpdate: Bool = false) {
    self.uploads = uploads
    self.needsUpdate = needsUpdate
  }
}
