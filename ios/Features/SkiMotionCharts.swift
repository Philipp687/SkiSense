import Charts
import SwiftUI

extension SkiTrace {
    func display(_ pose: Pose) -> String {
        SkiTheme.quantity(value(in: pose), unit: unit == "°" ? unit : " " + unit)
    }
}

struct SkiMotionCharts: View {
    let timeline: SkiReplayTimeline
    let data: SkiChartData
    @Binding var cursor: Double?
    @State private var trace: SkiTrace = .roll

    var body: some View {
        SkiCard {
            SkiHeading(title: "Motion traces", description: "Both charts share the same time cursor.")
            Picker("Upper trace", selection: $trace) {
                ForEach(SkiTrace.allCases.filter { $0 != .acceleration }) { signal in
                    Text(signal.rawValue).tag(signal)
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            .accessibilityLabel("Upper chart signal")

            HStack(spacing: 16) {
                legend(.left)
                legend(.right)
            }
            .accessibilityElement(children: .combine)

            if timeline.visibleFrames.isEmpty {
                Text("No synchronized samples in this interval.")
                    .foregroundStyle(SkiTheme.muted)
            } else {
                SkiTraceChart(trace: trace, timeline: timeline, data: data, cursor: $cursor)
                SkiTraceChart(trace: .acceleration, timeline: timeline, data: data, cursor: $cursor)
                if !data.gaps.isEmpty {
                    Label("Shaded bands mark gaps in paired samples.", systemImage: "rectangle.dashed")
                        .font(.footnote).foregroundStyle(SkiTheme.muted)
                }
            }
        }
    }

    private func legend(_ side: SkiSide) -> some View {
        HStack(spacing: 5) {
            Image(systemName: side == .left ? "minus" : "ellipsis")
                .accessibilityHidden(true)
            Text(side == .left ? "Left · solid" : "Right · dashed")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(side.displayColor)
    }
}

private struct SkiTraceChart: View {
    let trace: SkiTrace
    let timeline: SkiReplayTimeline
    let data: SkiChartData
    @Binding var cursor: Double?
    @ScaledMetric(relativeTo: .body) private var chartHeight = 155.0

    var body: some View {
        let runs = data.runs[trace] ?? []
        let gaps = data.gaps
        VStack(alignment: .leading, spacing: 8) {
            Text("\(trace.rawValue) (\(trace.unit))").font(.subheadline.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(trace.sourceLabel).font(.caption).foregroundStyle(SkiTheme.muted)

            if runs.isEmpty {
                Text("Signal unavailable in this interval.").font(.footnote).foregroundStyle(SkiTheme.muted)
            } else {
                Chart {
                    ForEach(0..<gaps.count, id: \.self) { index in
                        RectangleMark(xStart: .value("Gap start", gaps[index].lowerBound),
                                      xEnd: .value("Gap end", gaps[index].upperBound))
                            .foregroundStyle(SkiTheme.warning.opacity(0.13))
                            .accessibilityHidden(true)
                    }
                    ForEach(runs) { run in
                        ForEach(run.points) { point in
                            if run.points.count == 1 {
                                PointMark(x: .value("Time (seconds)", point.time),
                                          y: .value(trace.rawValue, point.value))
                                    .foregroundStyle(run.side.displayColor)
                                    .accessibilityLabel(Text(run.side.displayName))
                            } else {
                                LineMark(x: .value("Time (seconds)", point.time),
                                         y: .value(trace.rawValue, point.value),
                                         series: .value("Continuous segment", run.id))
                                    .foregroundStyle(run.side.displayColor)
                                    .lineStyle(StrokeStyle(lineWidth: 2, dash: run.side == .right ? [5, 4] : []))
                                    .accessibilityLabel(Text(run.side.displayName))
                            }
                        }
                    }
                    if let cursor, timeline.range.contains(cursor) {
                        RuleMark(x: .value("Selected time", cursor))
                            .foregroundStyle(SkiTheme.muted)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                    }
                }
                .chartXScale(domain: timeline.range)
                .chartXSelection(value: $cursor)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel()
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4))
                }
                .chartXAxisLabel("Session time (s)")
                .frame(height: min(chartHeight, 245))
                .accessibilityLabel("\(trace.rawValue) over session time, in \(trace.unit)")

                if let cursor, timeline.range.contains(cursor) {
                    if let frame = timeline.frame(at: cursor) {
                        Text("Left \(trace.display(frame.left)) · Right \(trace.display(frame.right))")
                            .font(.footnote.monospacedDigit()).foregroundStyle(SkiTheme.muted)
                    } else {
                        Text("No paired sample at \(SkiTheme.quantity(cursor, unit: " s", digits: 2)).")
                            .font(.footnote).foregroundStyle(SkiTheme.warning)
                    }
                }
            }
        }
    }
}
