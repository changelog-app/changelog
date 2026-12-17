import UIKit
import XCTest

extension ShippedFlowsTests {
  @MainActor
  func growthAndNotes(_ tour: QATour, mode: String) {
    measurements(tour, mode: mode)
    notes(tour)
  }

  @MainActor
  private func measurements(_ tour: QATour, mode: String) {
    let app = tour.app
    let save = app.buttons["entrySave"]
    let addMeasurement = app.buttons["Add measurement"]
    for (units, weight, length, weightUnit, lengthUnit) in [
      ("metric", "4", "52", "kg", "cm"),
      ("imperial", "9", "21", "lb", "in"),
    ] {
      tour.launch(mode, extra: ["-growthUnits", units])
      if units == "imperial" {
        tour.step("timeline-add-entry") {
          try tour.press(tour.tab("Timeline"))
          try tour.press(app.buttons["addEntry"])
          try tour.require(app.buttons["Add note"])
          try tour.require(addMeasurement)
        }
      }
      tour.step("measurement-\(units)-editor") {
        if units == "metric" {
          try tour.press(tour.tab("Growth"))
          try tour.press(app.buttons["addMeasurement"])
        } else {
          try tour.press(addMeasurement)
        }
        try tour.require(app.navigationBars["Add measurement"])
        try tour.require(save)
        try tour.check(!save.isEnabled, "An empty measurement can be saved")
        for (id, label, value) in [
          ("measurementWeight", "Weight (\(weightUnit))", weight),
          ("measurementLength", "Length (\(lengthUnit))", length),
        ] {
          let field = app.textFields[id]
          try tour.press(field)
          try tour.require(app.keyboards.firstMatch)
          try tour.check(field.label == label, "Expected \(label), got \(field.label)")
          field.typeText(value)
          try tour.check(field.value as? String == value, "Expected \(value) in \(label)")
        }
      }
      tour.step("growth-\(units)-saved") {
        try tour.press(save)
        try tour.require(tour.banner("Measurement saved on this iPhone"))
        if units == "imperial" { try tour.press(tour.tab("Growth")) }
        let title = "Weight \(weight) \(weightUnit), Length \(length) \(lengthUnit)"
        let row = app.buttons.matching(identifier: "growthRow")
          .matching(NSPredicate(format: "label == %@", title)).firstMatch
        try tour.require(row)
        try tour.check(row.isHittable, "Measurement is not visible in Growth")
      }
    }
  }

  @MainActor
  private func notes(_ tour: QATour) {
    let app = tour.app
    let save = app.buttons["entrySave"]
    let note = tour.element("noteText")
    let original = "Quiet afternoon."
    let addition = " Walk outside."
    let originalRow = tour.rows("Note: \(original)")
      .matching(NSPredicate(format: "label == %@", "Note: \(original)")).firstMatch
    let editedRow = tour.row("Note: \(original + addition)")
    tour.step("note-editor") {
      try tour.press(tour.tab("Today"))
      try tour.press(app.buttons["addNote"])
      try tour.require(app.navigationBars["Add note"])
      try tour.require(save)
      try tour.check(!save.isEnabled, "An empty note can be saved")
      try tour.press(note)
      try tour.require(app.keyboards.firstMatch)
      note.typeText(original)
      try tour.check(note.value as? String == original, "Note text did not match")
    }
    tour.step("note-saved") {
      try tour.press(save)
      try tour.require(tour.banner("Note saved on this iPhone"))
      try tour.press(tour.tab("Timeline"))
      try tour.require(originalRow)
    }
    tour.step("note-edited") {
      try tour.press(originalRow)
      try tour.require(app.navigationBars["Edit note"])
      try tour.press(note)
      try tour.require(app.keyboards.firstMatch)
      note.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
      note.typeText(addition)
      try tour.check(note.value as? String == original + addition, "Edited note text did not match")
      try tour.press(save)
      try tour.require(tour.banner("Changes saved on this iPhone"))
      try tour.require(editedRow)
      try tour.check(originalRow.waitForNonExistence(timeout: 5), "Original note still appears")
    }
    tour.step("note-deleted") {
      try tour.press(editedRow)
      try tour.press(app.buttons["entryDelete"])
      try tour.press(app.buttons["Remove from timeline"])
      try tour.require(tour.banner("Entry removed from Timeline"))
      try tour.check(editedRow.waitForNonExistence(timeout: 5), "Note still appears in Timeline")
    }
  }
}
