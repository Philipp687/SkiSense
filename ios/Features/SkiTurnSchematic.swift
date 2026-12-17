import SwiftUI

struct SkiTurnSchematic: View {
    let direction: String
    let range: ClosedRange<Double>
    let apex: Double
    let cursor: Double

    private var apexPhase: Double { phase(apex) }
    private var cursorPhase: Double { phase(cursor) }
    private var tint: Color { direction.localizedCaseInsensitiveCompare("left") == .orderedSame ? SkiTheme.accent : SkiTheme.right }

    var body: some View {
        SkiCard {
            SkiHeading(title: "Turn schematic",
                       description: "Illustrative bend plotted against normalized turn time.")
            Canvas { context, size in
                let baseline = size.height / 2
                let leftInset: CGFloat = 12
                let width = max(0, size.width - 2 * leftInset)
                let sign: CGFloat = direction.localizedCaseInsensitiveCompare("left") == .orderedSame ? -1 : 1

                func point(_ phase: Double) -> CGPoint {
                    let rise = phase <= apexPhase
                        ? phase / max(apexPhase, .leastNonzeroMagnitude)
                        : (1 - phase) / max(1 - apexPhase, .leastNonzeroMagnitude)
                    return CGPoint(x: leftInset + CGFloat(phase) * width,
                                   y: baseline + sign * (baseline - 16) * CGFloat(sin(rise * .pi / 2)))
                }

                var axis = Path()
                axis.move(to: CGPoint(x: leftInset, y: baseline))
                axis.addLine(to: CGPoint(x: leftInset + width, y: baseline))
                context.stroke(axis, with: .color(SkiTheme.muted.opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                var curve = Path()
                curve.move(to: point(0))
                let phases = ((1...48).map { Double($0) / 48 } + [apexPhase]).sorted()
                for fraction in phases {
                    curve.addLine(to: point(fraction))
                }
                context.stroke(curve, with: .color(tint), style: StrokeStyle(lineWidth: 3, lineCap: .round))

                for fraction in [0.0, apexPhase, 1.0] {
                    let dot = point(fraction)
                    context.fill(Path(ellipseIn: CGRect(x: dot.x - 3, y: dot.y - 3, width: 6, height: 6)),
                                 with: .color(tint))
                }

                let selected = point(cursorPhase)
                var cursorLine = Path()
                cursorLine.move(to: CGPoint(x: selected.x, y: 7))
                cursorLine.addLine(to: CGPoint(x: selected.x, y: size.height - 7))
                context.stroke(cursorLine, with: .color(SkiTheme.muted), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                let marker = Path(ellipseIn: CGRect(x: selected.x - 6, y: selected.y - 6, width: 12, height: 12))
                context.fill(marker, with: .color(SkiTheme.surface))
                context.stroke(marker, with: .color(tint), lineWidth: 2)
            }
            .frame(height: 106)
            .background(SkiTheme.inset, in: RoundedRectangle(cornerRadius: 13))
            .accessibilityHidden(true)

            SkiMetricGrid {
                SkiMetric(title: "Start", value: 0.0.formatted(.percent))
                SkiMetric(title: "Estimated apex", value: apexPhase.formatted(.percent.precision(.fractionLength(0))))
                SkiMetric(title: "End", value: 1.0.formatted(.percent))
            }

            Text("Playback at \(cursorPhase.formatted(.percent.precision(.fractionLength(0)))) of turn")
                .font(.footnote.monospacedDigit()).foregroundStyle(SkiTheme.muted)
        }
    }

    private func phase(_ time: Double) -> Double {
        min(max((time - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }
}
