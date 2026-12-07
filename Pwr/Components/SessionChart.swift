import Charts
import SwiftUI

/// Wattage over the current session: since plug-in while charging, since
/// unplugging while on battery. Hover to inspect any moment.
struct SessionChart: View {
    let session: ChargeSession.Summary
    /// The charger's rated watts, drawn as a reference line when the data gets near it.
    var chargerRating: Int? = nil

    @State private var selectedDate: Date?

    private var primaryTint: Color { session.onAC ? .green : .orange }
    private var batteryTint: Color { .teal }

    var body: some View {
        let points = session.points
        let showsBattery = session.onAC && points.contains { ($0.battery ?? 0) > 0.5 }
        // The raw peak is included so a short spike that bucket-averaging smooths
        // out still fits on the axis and agrees with the "Peak" stat.
        let values = points.map(\.primary) + (session.peak.map { [$0] } ?? [])
            + (showsBattery ? points.compactMap { $0.battery.map { max(0, $0) } } : [])
        // Show the charger's limit only when the session came within ~30% of it;
        // otherwise it would squash the interesting part of the graph.
        let rating = session.onAC ? chargerRating.map(Double.init).flatMap { r in
            (session.peak ?? 0) >= r * 0.7 ? r : nil
        } : nil
        let scale = ChartScale.y(for: values, including: rating)

        VStack(alignment: .leading, spacing: 8) {
            header(showsBattery: showsBattery)

            if points.count >= 2 {
                chart(points: points, scale: scale, showsBattery: showsBattery, rating: rating)
                timeAxis
                stats
            } else {
                placeholder
            }
        }
    }

    // MARK: - Header

    private func header(showsBattery: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SectionHeader(title: session.onAC ? "This Charge" : "On Battery")
            Spacer()
            HStack(spacing: 10) {
                LegendDot(color: primaryTint, label: session.onAC ? "Charger" : "System")
                if showsBattery { LegendDot(color: batteryTint, label: "Battery") }
            }
        }
    }

    // MARK: - Chart

    private func chart(points: [ChargeSession.ChartPoint], scale: ChartScale.YScale,
                       showsBattery: Bool, rating: Double?) -> some View {
        let selected = selectedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }

        return Chart {
            ForEach(points) { p in
                AreaMark(x: .value("Time", p.date),
                         yStart: .value("Base", scale.lower),
                         yEnd: .value("Watts", p.primary),
                         series: .value("Series", "primary-\(p.segment)"))
                    .foregroundStyle(LinearGradient(
                        colors: [primaryTint.opacity(0.32), primaryTint.opacity(0.03)],
                        startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)

                LineMark(x: .value("Time", p.date), y: .value("Watts", p.primary),
                         series: .value("Series", "primary-\(p.segment)"))
                    .foregroundStyle(primaryTint)
                    .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)

                if showsBattery, let b = p.battery {
                    LineMark(x: .value("Time", p.date), y: .value("Watts", max(scale.lower, b)),
                             series: .value("Series", "battery-\(p.segment)"))
                        .foregroundStyle(batteryTint.opacity(0.9))
                        .lineStyle(StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
            }

            if let rating {
                RuleMark(y: .value("Charger limit", rating))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 0.75, dash: [4, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("\(Int(rating)) W charger")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
            }

            if let selected {
                RuleMark(x: .value("Selected", selected.date))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        Callout(point: selected, onAC: session.onAC, showsBattery: showsBattery)
                    }
                PointMark(x: .value("Time", selected.date), y: .value("Watts", selected.primary))
                    .foregroundStyle(primaryTint)
                    .symbolSize(28)
            }
        }
        .chartXScale(domain: session.start...max(session.end, session.start.addingTimeInterval(60)))
        .chartYScale(domain: scale.lower...scale.upper)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: scale.ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    .foregroundStyle(.quaternary)
                AxisValueLabel {
                    if let w = value.as(Double.self) {
                        Text(w.formatted(.number.precision(.fractionLength(0...1))) + " W")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { $0.clipped() }
        .chartXSelection(value: $selectedDate)
        .frame(height: 120)
    }

    // MARK: - Below the chart

    private var timeAxis: some View {
        HStack {
            // A session that began when the app launched has an unknown real start.
            Text((session.observedStart ? "" : "Since ")
                 + session.start.formatted(.dateTime.hour().minute()))
            Spacer()
            Text(Format.duration(minutes: max(1, Int(session.duration / 60))))
                .foregroundStyle(.quaternary)
            Spacer()
            Text("Now")
        }
        .font(.system(size: 9.5))
        .foregroundStyle(.tertiary)
        .monospacedDigit()
        .padding(.trailing, 34) // align with the plot area, not the y labels
    }

    private var stats: some View {
        HStack(spacing: 0) {
            if let peak = session.peak { Stat(label: "Peak", value: Format.watts(peak)) }
            if let avg = session.average { Stat(label: "Average", value: Format.watts(avg)) }
            if let wh = session.energyWh {
                Stat(label: session.onAC ? "Delivered" : "Used",
                     value: wh.formatted(.number.precision(.fractionLength(wh < 10 ? 1 : 0))) + " Wh")
            }
        }
        .padding(.top, 4)
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.quaternary.opacity(0.4))
            .frame(height: 72)
            .overlay {
                Text("Collecting data…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
    }
}

// MARK: - Pieces

private struct LegendDot: View {
    let color: Color
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
    }
}

private struct Stat: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Callout: View {
    let point: ChargeSession.ChartPoint
    let onAC: Bool
    let showsBattery: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(point.date, format: .dateTime.hour().minute())
                .foregroundStyle(.secondary)
            Text(Format.watts(point.primary))
                .fontWeight(.semibold)
            if showsBattery, let b = point.battery {
                Text(Format.watts(b, signed: true))
                    .foregroundStyle(.teal)
            }
            if let p = point.percent {
                Text("\(p)%").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 10.5))
        .monospacedDigit()
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.5))
        .fixedSize()
    }
}
