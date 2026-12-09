import SwiftUI

enum Theme {
    /// Terracotta accent, #ED7650.
    static let accent = Color(red: 0xED / 255, green: 0x76 / 255, blue: 0x50 / 255)
    /// Background behind the video, #0A0D12.
    static let videoBackground = Color(red: 0x0A / 255, green: 0x0D / 255, blue: 0x12 / 255)
}

/// A small uppercase monospaced label above a value, used for status readouts.
struct Readout: View {
    let label: String
    let value: String
    var emphasized = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.footnote.weight(.medium))
                .foregroundStyle(emphasized ? Theme.accent : Color.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.capitalized)
        .accessibilityValue(value)
    }
}
