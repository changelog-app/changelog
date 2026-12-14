import Core
import SwiftUI

struct QuickLogView: View {
  let store: QuickLogStore

  @Environment(\.locale) private var locale
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @State private var amount = ""
  @State private var side: Side?
  @FocusState private var editingAmount: Bool

  var body: some View {
    Group {
      if scenePhase == .active {
        journalContent
      } else {
        Color(.systemBackground).ignoresSafeArea().accessibilityHidden(true)
      }
    }
    .task(id: scenePhase) {
      if scenePhase == .active { await store.refresh() }
    }
  }

  private var journalContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Quick log")
          .font(.largeTitle.bold())
          .accessibilityAddTraits(.isHeader)
        if let summary = store.summary {
          bottleSection(summary)
          Divider()
          nursingSection(summary)
          Divider()
          diaperSection(summary)
        } else if store.phase != .unavailable {
          ProgressView("Opening journal")
        }
      }
      .padding()
      .frame(maxWidth: .infinity, alignment: .leading)
      .disabled(store.phase != .ready)
    }
    .scrollDismissesKeyboard(.interactively)
    .safeAreaInset(edge: .top) {
      if let notice = store.notice {
        VStack(alignment: .leading, spacing: 4) {
          Text(notice)
          if store.phase == .unavailable {
            Button("Reload journal") { Task { await store.refresh() } }
              .frame(minHeight: 44)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.regularMaterial)
      }
    }
  }

  private func bottleSection(_ summary: Summary) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      heading("Bottle")
      lastLogged(
        "Last bottle", date: summary.lastBottle?.date, detail: bottleDetail(summary.lastBottle)
      )
      .accessibilityIdentifier("lastBottle")
      logButton("Log bottle", symbol: "drop.fill", id: "logBottle") {
        let volume = parsedAmount.map { Volume(value: $0, unit: unit) }
        editingAmount = false
        Task {
          if await store.save(.bottle(amount: volume)) { amount = "" }
        }
      }
      .disabled(!amount.isEmpty && parsedAmount == nil)
      DisclosureGroup {
        VStack(alignment: .leading, spacing: 8) {
          TextField("Amount", text: $amount)
            .keyboardType(.decimalPad)
            .textFieldStyle(.roundedBorder)
            .focused($editingAmount)
          if !amount.isEmpty && parsedAmount == nil {
            Text("Enter an amount greater than zero, or leave it blank.")
          }
          Picker("Unit", selection: $unit) {
            ForEach(VolumeUnit.allCases, id: \.self) { unit in
              Text(unitName(unit))
                .accessibilityLabel(unit == .milliliters ? "Milliliters" : "Fluid ounces")
                .tag(unit)
            }
          }
          .pickerStyle(.segmented)
        }
        .padding(.vertical, 4)
      } label: {
        Text(
          amount.isEmpty ? "Bottle amount (optional)" : "Bottle amount: \(amount) \(unitName(unit))"
        )
      }
    }
  }

  private func nursingSection(_ summary: Summary) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      heading("Nursing")
      lastLogged(
        "Last nursing session", date: summary.lastNursingEnd, detail: sideName(summary.lastNursing))
      if let open = summary.openNursing {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let elapsed = Duration.seconds(max(0, context.date.timeIntervalSince(open.date)))
          let label = sideName(open).map { "Nursing (\($0))" } ?? "Nursing"
          Text("\(label): \(elapsed.formatted(.time(pattern: .hourMinuteSecond)))")
            .monospacedDigit()
            .accessibilityLabel("\(label), elapsed time")
            .accessibilityValue(
              elapsed.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))
        }
        logButton("Stop nursing", symbol: "stop.fill", id: "stopNursing") {
          Task { _ = await store.save(.nursingStop(startID: open.id)) }
        }
      } else {
        Picker("Nursing side", selection: $side) {
          Text("No side selected").tag(nil as Side?)
          ForEach(Side.allCases, id: \.self) { side in
            Text(side.rawValue.capitalized).tag(Optional(side))
          }
        }
        .pickerStyle(.menu)
        logButton("Start nursing", symbol: "play.fill", id: "startNursing") {
          Task {
            if await store.save(.nursingStart(side: side)) { side = nil }
          }
        }
      }
    }
  }

  private func diaperSection(_ summary: Summary) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      heading("Diaper")
      lastLogged(
        "Last diaper", date: summary.lastDiaper?.date, detail: diaperDetail(summary.lastDiaper))
      ForEach(DiaperKind.allCases, id: \.self) { kind in
        let name = kind.rawValue.capitalized
        logButton("\(name) diaper", symbol: "plus", id: "log\(name)") {
          Task { _ = await store.save(.diaper(kind)) }
        }
      }
    }
  }

  private var parsedAmount: Double? {
    let separator = locale.decimalSeparator ?? "."
    let parts = amount.components(separatedBy: separator)
    guard parts.count <= 2,
      parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) })
    else { return nil }
    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .decimal
    guard let value = formatter.number(from: amount)?.doubleValue, value.isFinite, value > 0 else {
      return nil
    }
    return value
  }

  private func unitName(_ unit: VolumeUnit) -> String {
    switch unit {
    case .milliliters: "mL"
    case .fluidOunces: "fl oz"
    }
  }

  private func bottleDetail(_ event: CareEvent?) -> String? {
    guard case .bottle(let volume?) = event?.kind else { return nil }
    return "\(volume.value.formatted()) \(unitName(volume.unit))"
  }

  private func sideName(_ event: CareEvent?) -> String? {
    guard case .nursingStart(let side?) = event?.kind else { return nil }
    return side.rawValue.capitalized
  }

  private func diaperDetail(_ event: CareEvent?) -> String? {
    guard case .diaper(let kind) = event?.kind else { return nil }
    return kind.rawValue.capitalized
  }

  private func heading(_ title: String) -> some View {
    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
  }

  private func lastLogged(_ label: String, date: Date?, detail: String?) -> some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let text = date.map { date in
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        let relative =
          abs(date.timeIntervalSince(context.date)) < 60
          ? "just now" : formatter.localizedString(for: date, relativeTo: context.date)
        return [relative, detail].compactMap { $0 }.joined(separator: ", ")
      }
      Text("\(label): \(text ?? "none yet")")
        .foregroundStyle(.secondary)
    }
  }

  private func logButton(
    _ title: String,
    symbol: String,
    id: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Label(title, systemImage: symbol)
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: 60)
    }
    .buttonStyle(.borderedProminent)
    .accessibilityIdentifier(id)
  }
}
