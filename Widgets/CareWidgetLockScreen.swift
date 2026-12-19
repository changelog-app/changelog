import Core
import SwiftUI

struct CareWidgetLockScreen: View {
  let content: CareWidgetContent
  let now: Date

  var body: some View {
    let snapshot = content.snapshot
    let feed = snapshot?.runningFeedStart ?? snapshot?.lastFeedStart
    VStack(alignment: .leading, spacing: 0) {
      if let snapshot {
        if content.practice {
          Text("Practice · Updated \(snapshot.generatedAt, format: .dateTime.hour().minute())")
            .font(.caption2).lineLimit(1).minimumScaleFactor(0.5)
        } else {
          Text("Updated \(snapshot.generatedAt, format: .dateTime.hour().minute())").font(.caption2)
        }
      } else if content.practice {
        Text("Practice").font(.caption2)
      }
      if feed == nil && snapshot?.lastDiaper == nil {
        Text(content.unavailable ? "Unavailable" : "No entries yet.")
      } else {
        compactRow(snapshot?.runningFeedStart == nil ? "Last feed" : "Feed started", date: feed)
        compactRow("Diaper", date: snapshot?.lastDiaper)
      }
    }
    .font(.caption)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .privacySensitive()
  }

  private func compactRow(_ label: LocalizedStringKey, date: Date?) -> some View {
    HStack(spacing: 3) {
      Text(label)
      Spacer(minLength: 0)
      if let date {
        if date > now {
          Text(date, format: .dateTime.hour().minute())
        } else {
          Text(MinuteText.ago(date, now: now))
        }
      } else {
        Text("Not logged")
      }
    }
    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
  }
}
