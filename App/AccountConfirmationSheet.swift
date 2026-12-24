import SwiftUI

private struct AccountInfoRow: View {
  let symbol: String
  let title: String
  var subtitle: String?

  var body: some View {
    SettingsRow(title: "\(title)", symbol: symbol, subtitle: subtitle) {}
      .accessibilityElement(children: .combine)
  }
}

enum AccountConfirmation: Hashable, Identifiable {
  case delete(allowErase: Bool, retrying: Bool)
  case localErase(remoteConfirmed: Bool)

  var id: Self { self }

  var isDelete: Bool {
    if case .delete = self { return true }
    return false
  }
}

struct AccountConfirmationSheet: View {
  let sheet: AccountConfirmation
  let confirm: (AccountAction) -> Void
  @State private var erase = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    NavigationStack {
      SettingsPage(
        title: sheet.isDelete ? "Delete account?" : "Erase journal?",
        spacing: Pebble.Size.SettingsGroup.sectionGap
      ) {
        SettingsTray(title: "What happens") {
          switch sheet {
          case .delete(let allowErase, let retrying):
            deleteSummary(allowErase: allowErase, retrying: retrying)
          case .localErase(let remoteConfirmed):
            eraseSummary(remoteConfirmed: remoteConfirmed)
          }
        }
        if case .delete(let allowErase, _) = sheet {
          VStack(alignment: .leading, spacing: Pebble.Size.captionGap) {
            if allowErase { eraseSwitch }
            AccountCaption(text: "Apple will ask you to confirm it's you.")
          }
        }
        if typeSize.isAccessibilitySize { confirmButton }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if !typeSize.isAccessibilitySize {
          confirmButton
            .padding(.horizontal, Pebble.Size.DestructiveButton.sideMargin)
            .padding(.bottom, Pebble.Size.DestructiveButton.bottomGap)
            .background { PebbleBackground() }
        }
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier(sheet.isDelete ? "cancelAccountDelete" : "cancelLocalErase")
        }
      }
    }
    .presentationDetents([.large])
    .presentationBackground(palette.background)
    .accessibilityHidden(scenePhase != .active)
    .overlay {
      if scenePhase != .active { palette.background.ignoresSafeArea() }
    }
  }

  @ViewBuilder private func deleteSummary(allowErase: Bool, retrying: Bool) -> some View {
    AccountInfoRow(
      symbol: "trash", title: "Your account is deleted",
      subtitle: "With any shared logs you own. You leave logs you joined.")
    AccountInfoRow(
      symbol: "person.2", title: "Other caregivers keep their entries",
      subtitle: "Entries already on their phones stay there.")
    let eraseDetail = "With any practice journal. This can't be undone."
    let eraseSubtitle =
      retrying
      ? "\(eraseDetail) This includes entries added since your first request." : eraseDetail
    let eraseOffTitle =
      retrying ? "This retry won't erase journal entries" : "Your journal stays on this iPhone"
    ZStack(alignment: .leading) {
      AccountInfoRow(
        symbol: "iphone",
        title: erase
          ? "Your journal is erased from this iPhone" : eraseOffTitle,
        subtitle: erase
          ? eraseSubtitle : (allowErase ? "Unless you turn on the switch below." : nil)
      )
      .id(erase)
      .transition(.opacity)
    }
    .animation(
      reduceMotion ? nil : .easeOut(duration: 0.2), value: erase)
  }

  @ViewBuilder private func eraseSummary(remoteConfirmed: Bool) -> some View {
    AccountInfoRow(
      symbol: "iphone", title: "Your journal is erased from this iPhone",
      subtitle:
        "With any practice journal, including entries added since your deletion request. This can't be undone."
    )
    AccountInfoRow(
      symbol: "person.2", title: "Other caregivers keep their entries",
      subtitle: "Entries on their phones stay there.")
    if !remoteConfirmed {
      AccountInfoRow(
        symbol: "person.crop.circle", title: "Your account isn't deleted by this",
        subtitle:
          "It only affects this iPhone. Apple will ask you to verify the account that asked for deletion."
      )
    }
  }

  private var eraseSwitch: some View {
    let title: LocalizedStringKey = "Also erase the journal on this iPhone"
    return Toggle(isOn: $erase) {
      HStack(spacing: Pebble.Size.SettingsGroup.gap) {
        AccountChipLabel(symbol: "iphone") {
          Text(title).font(.headline)
        }
        PebbleSwitchTrack(isOn: erase)
      }
      .accountActionFrame()
      .contentShape(Rectangle())
    }
    .toggleStyle(PebbleSwitchStyle(label: title))
    .accessibilityHint("Also erases entries from this iPhone.")
    .accessibilityIdentifier("eraseThisIPhone")
  }

  private var confirmButton: some View {
    let title =
      sheet.isDelete
      ? (erase ? "Delete account and erase journal" : "Delete account")
      : "Erase journal"
    let hint =
      sheet.isDelete
      ? (erase
        ? "Deletes your account and erases the journal on this iPhone. Apple will ask you to confirm."
        : "Deletes your account. Apple will ask you to confirm.")
      : "Erases the journal on this iPhone."
    return Button(title, role: .destructive) {
      switch sheet {
      case .delete(let allowErase, let retrying):
        confirm(.delete(erase: allowErase && erase, retrying: retrying))
      case .localErase(let confirmed):
        confirm(.finishLocally(erase: true, remoteConfirmed: confirmed))
      }
    }
    .buttonStyle(PebbleDestructiveButtonStyle())
    .accessibilityHint(hint)
    .accessibilityIdentifier(sheet.isDelete ? "confirmAccountDelete" : "confirmLocalErase")
  }
}
