import SwiftUI

/// The CDC's conditions for its files: source, no endorsement, unchanged, free on its site.
struct GrowthStandardsCredit: View {
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(
        """
        Growth percentiles use the WHO growth standards for weight, length and head \
        circumference by age, birth to 24 months. Source: Centers for Disease Control and \
        Prevention (CDC).
        """)
      Text(
        """
        The values appear here unchanged. The [original file]\
        (https://www.cdc.gov/growth-chart-training/hcp/computer-programs/sas-who.html) \
        is available free of charge on the CDC website.
        """
      )
      .tint(palette.logButtonGlyph)
      Text(
        """
        Using it here does not imply endorsement by CDC, ATSDR, HHS or the United States \
        Government.
        """
      )
      .accessibilityIdentifier("growthStandardsCredit")
    }
    .font(.body)
    .foregroundStyle(palette.textSecondary)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, Pebble.Size.SettingsGroup.rowPadding.leading)
    .padding(.top, 8)
  }
}
