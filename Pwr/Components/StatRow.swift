import SwiftUI

struct StatRow: View {
    let label: String
    let value: String
    var detail: String? = nil
    var valueStyle: AnyShapeStyle = AnyShapeStyle(.primary)

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            if let detail {
                Text(detail)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            Text(value)
                .foregroundStyle(valueStyle)
                .fontWeight(.medium)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .font(.system(size: 12.5))
    }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.tertiary)
            .textCase(.uppercase)
            .kerning(0.6)
    }
}
