import Core
import SwiftUI

struct BirthDetailsState: Equatable {
  var values = BirthDetailValues()
  /// Everyone in the log sees and changes them.
  var shared = false
  var saveFailed = false
  /// False until the details were read once: until then nobody knows whether something is missing.
  var wasRead = false

  static let saveFailedText = "Couldn’t save this change. Try again."
}

extension QuickLogStore {
  var hasPendingPastFeed: Bool { failures.contains { pastFeedStops[$0.id] != nil } }

  func loadBirthDetails() async {
    let read: (details: BirthDetails, shared: Bool)
    do { read = try await journal.birthDetails() } catch {
      return Report.problem(.readJournal, error)
    }
    let state = BirthDetailsState(
      values: read.details.values, shared: read.shared, saveFailed: birth.saveFailed,
      wasRead: true)
    if birth != state { birth = state }
  }

  /// Every way of closing a drawer ends here, once.
  func saveBirthDetails(_ edit: BirthDetailEdit) async {
    guard let change = edit.change(from: birth.values) else { return }
    await changeBirthDetails(change)
  }

  /// From the introduction. A value that came with the log meanwhile stays.
  func addBirthDetails(_ values: BirthDetailValues) async {
    await loadBirthDetails()
    if let date = values.birthDate, birth.values.birthDate == nil {
      await changeBirthDetails(.birthDate(date))
    }
    if let sex = values.sex, birth.values.sex == nil {
      await changeBirthDetails(.sex(sex))
    }
  }

  func changeBirthDetails(_ change: BirthDetailChange) async {
    do {
      try await journal.changeBirthDetails(change)
      birth.saveFailed = false
      if syncEnabled { live?.localSave() }
    } catch {
      // By the name of every other save: this one is only for the birth date and sex.
      Report.problem(.saveEntry, error)
      birth.saveFailed = true
    }
    await loadBirthDetails()
  }
}

enum BirthDetailField: String, Identifiable, CaseIterable {
  case birthDate, sex

  var id: String { rawValue }
  var title: String { self == .birthDate ? "Birth date" : "Sex" }

  func text(_ values: BirthDetailValues) -> String? {
    switch self {
    case .birthDate:
      values.birthDate.map {
        $0.start(in: .current).formatted(.dateTime.month(.abbreviated).day().year())
      }
    case .sex: values.sex?.title
    }
  }
}

extension BabySex {
  var title: String { self == .female ? "Female" : "Male" }
}

extension BirthDetailValues {
  /// `birth date`, `sex` or both, for a sentence.
  var names: String? {
    switch (birthDate != nil, sex != nil) {
    case (true, true): "birth date and sex"
    case (true, false): "birth date"
    case (false, true): "sex"
    case (false, false): nil
    }
  }
}

/// What the drawer changed. Nothing touched: nothing to save.
struct BirthDetailEdit: Equatable {
  var birthDate: BirthDate?
  var sex: BabySex?
  var removes: BirthDetailField?

  func change(from saved: BirthDetailValues) -> BirthDetailChange? {
    switch removes {
    case .birthDate: return .birthDate(nil)
    case .sex: return .sex(nil)
    case nil: break
    }
    if let birthDate, birthDate != saved.birthDate { return .birthDate(birthDate) }
    if let sex, sex != saved.sex { return .sex(sex) }
    return nil
  }
}
