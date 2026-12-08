import AppKit
import SwiftUI

/// "Using Power": where the Mac's watts are going right now, by chip component
/// and by app.
struct UsingPowerSection: View {
    let report: EnergyReport?
    /// The Mac's total draw from battery telemetry, if known.
    let systemLoad: Double?

    private static let maxApps = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(title: "Using Power")
                Spacer()
                if let total {
                    Text(Format.watts(total))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
            }

            if let report {
                let parts = parts(report)
                BreakdownBar(parts: parts)
                legend(parts)
                apps(report)
            } else {
                Text("Measuring…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
        }
        .animation(.smooth(duration: 0.4), value: report)
    }

    private var total: Double? { systemLoad ?? report?.chipTotal }

    /// Components in a fixed order; "Display & other" is whatever the Mac draws
    /// beyond the measured chip parts (backlight, SSD, Wi-Fi, fabric, …).
    private func parts(_ r: EnergyReport) -> [PowerPart] {
        let measured = r.cpu + r.gpu + r.ane + r.dram
        let rest = max(0, (systemLoad ?? r.chipTotal) - measured)
        return [
            PowerPart(name: "Processor", watts: r.cpu, color: .blue),
            PowerPart(name: "Graphics", watts: r.gpu, color: .purple),
            PowerPart(name: "Neural Engine", watts: r.ane, color: .pink),
            PowerPart(name: "Memory", watts: r.dram, color: .indigo),
            PowerPart(name: "Display & other", watts: rest, color: .gray),
        ].filter { $0.watts >= 0.01 }
    }

    private func legend(_ parts: [PowerPart]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14, alignment: .leading),
                            GridItem(.flexible(), spacing: 14, alignment: .leading)],
                  alignment: .leading, spacing: 5) {
            ForEach(parts) { part in
                HStack(spacing: 5) {
                    Circle().fill(part.color).frame(width: 6, height: 6)
                    Text(part.name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Text(Format.smallWatts(part.watts))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .font(.system(size: 10.5))
            }
        }
    }

    @ViewBuilder private func apps(_ r: EnergyReport) -> some View {
        let top = r.apps.prefix(Self.maxApps).filter { $0.watts >= 0.01 }
        if !top.isEmpty || r.systemProcesses >= 0.01 {
            VStack(alignment: .leading, spacing: 6) {
                Text("Top apps · processor")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
                ForEach(top) { app in
                    AppRow(icon: icon(for: app), name: app.name, watts: app.watts,
                           isSymbol: app.bundlePath == nil)
                }
                if r.systemProcesses >= 0.01 {
                    AppRow(icon: Image(systemName: "gearshape.2"), name: "System processes",
                           watts: r.systemProcesses, isSymbol: true)
                }
            }
        }
    }

    private func icon(for app: EnergyReport.App) -> Image {
        app.bundlePath.flatMap(AppIconCache.image(forBundle:)) ?? Image(systemName: "terminal")
    }
}

private struct PowerPart: Identifiable {
    let name: String
    let watts: Double
    let color: Color
    var id: String { name }
}

/// One horizontal bar split proportionally by component, with hairline gaps.
private struct BreakdownBar: View {
    let parts: [PowerPart]

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.watts }, 0.001)
        GeometryReader { geo in
            let gap: CGFloat = 2
            let usable = geo.size.width - gap * CGFloat(max(parts.count - 1, 0))
            HStack(spacing: gap) {
                ForEach(parts) { part in
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(part.color.gradient)
                        .frame(width: max(3, usable * part.watts / total))
                }
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
    }
}

private struct AppRow: View {
    let icon: Image
    let name: String
    let watts: Double
    var isSymbol = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if isSymbol {
                    icon.font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    icon.resizable().interpolation(.high)
                }
            }
            .frame(width: 16, height: 16)
            Text(name)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(Format.smallWatts(watts))
                .fontWeight(.medium)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .font(.system(size: 12))
    }
}

/// App icons rendered once to a small bitmap and cached. Using the `NSWorkspace`
/// image directly re-resolves its many representations on every render, and it
/// doesn't draw correctly offscreen (it veils the whole `ImageRenderer` output).
@MainActor
enum AppIconCache {
    private static var cache: [String: Image] = [:]

    static func image(forBundle path: String) -> Image? {
        if let hit = cache[path] { return hit }
        let icon = NSWorkspace.shared.icon(forFile: path)
        let pixels = 32
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = rep.cgImage else { return nil }
        let image = Image(decorative: cg, scale: 2)
        cache[path] = image
        return image
    }
}
