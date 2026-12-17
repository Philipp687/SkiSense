import SwiftUI

struct SkiRunDetailView: View {
    @EnvironmentObject private var store: SkiStore
    let run: RunSummary

    private var ready: Bool { store.selected?.id == run.id && !store.recording }
    private var summary: RunSummary { ready ? store.selected ?? run : run }
    private var reading: Bool { store.message == "Reading recording…" }

    var body: some View {
        SkiPage {
            SkiCard {
                RunSourceTag(demo: summary.demo)
                SkiHeading(title: summary.date.formatted(date: .abbreviated, time: .shortened),
                           description: "Session summary")
                SkiMetricGrid {
                    SkiMetric(title: "Recorded duration", value: SkiTheme.duration(summary.duration))
                    SkiMetric(title: "Estimated turns", value: summary.count.formatted())
                    SkiMetric(title: "Estimated peak boot roll",
                              value: summary.peak == 0 && (!ready || store.frames.isEmpty) ? "—" :
                                SkiTheme.quantity(summary.peak, unit: "°"))
                    SkiMetric(title: "Recorded gap events", value: summary.gaps.formatted())
                }
            }

            if reading && !store.recording {
                SkiCard {
                    ProgressView("Reading recording…")
                }
            } else if ready {
                if store.frames.isEmpty {
                    SkiEmpty(title: "No paired motion to replay",
                             detail: "Replay requires synchronized samples from both sensors.",
                             icon: "waveform.path")
                } else {
                    SkiBootSampleStats(frames: store.frames[...])
                    SkiReplayView(timeline: SkiReplayTimeline(store.frames,
                                    range: SkiReplayTimeline.runRange(duration: summary.duration, frames: store.frames)),
                                  turns: store.turns)
                }
                SkiCard {
                    SkiHeading(title: "Turn analysis",
                               description: "Turn detection and classifications are experimental.")
                    if store.turns.isEmpty {
                        Text("No complete turn was detected in the synchronized data.")
                            .foregroundStyle(SkiTheme.muted).font(.subheadline)
                    } else {
                        SkiSessionTurnStats(turns: store.turns)
                        ForEach(store.turns) { turn in
                            NavigationLink {
                                SkiTurnDetailView(runID: run.id, demo: summary.demo, turnID: turn.id)
                            } label: {
                                turnRow(turn)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                SkiCard {
                    SkiHeading(title: "Session tools")
                    Button(action: store.reprocess) { Label("Reprocess with \(store.filter)", systemImage: "arrow.clockwise") }
                        .buttonStyle(SkiActionStyle(kind: .secondary))
                    SkiExportControls()
                    if !store.message.isEmpty {
                        Text(store.message).font(.footnote).foregroundStyle(SkiTheme.muted)
                    }
                }
            } else {
                SkiCard {
                    SkiHeading(title: "Replay unavailable",
                               description: store.recording ? "Finish recording to open a saved session." :
                                (store.message.isEmpty ? "Open this session to load its motion traces." : store.message))
                    Button { store.load(run) } label: { Label("Load session", systemImage: "arrow.clockwise") }
                        .buttonStyle(SkiActionStyle(kind: .secondary))
                        .disabled(store.recording)
                }
            }
        }
        .navigationTitle("Session")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func turnRow(_ turn: Turn) -> some View {
        HStack {
            Image(systemName: turn.direction.localizedCaseInsensitiveCompare("left") == .orderedSame ?
                  "arrow.turn.up.left" : "arrow.turn.up.right")
                .font(.headline).foregroundStyle(SkiTheme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(turn.direction) turn").font(.headline)
                Text("\(SkiTheme.quantity(turn.start, unit: " s")) · \(SkiTheme.quantity(turn.peak, unit: "°")) peak")
                    .font(.footnote).foregroundStyle(SkiTheme.muted)
                Text(turn.style).font(.footnote).foregroundStyle(SkiTheme.muted)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(SkiTheme.muted)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 47)
        .padding(.horizontal, 12)
        .background(SkiTheme.inset, in: RoundedRectangle(cornerRadius: 13))
        .accessibilityElement(children: .combine)
    }
}

private struct SkiTurnDetailView: View {
    @EnvironmentObject private var store: SkiStore
    let runID: String
    let demo: Bool
    let turnID: Int

    private var turn: Turn? {
        guard !store.recording, store.selected?.id == runID else { return nil }
        return store.turns.first { $0.id == turnID }
    }

    var body: some View {
        SkiPage {
            if let turn {
                SkiCard {
                    RunSourceTag(demo: demo)
                    SkiHeading(title: "\(turn.direction) turn", description: "Estimated from paired boot motion")
                    SkiMetricGrid {
                        SkiMetric(title: "Duration", value: SkiTheme.quantity(turn.end - turn.start, unit: " s", digits: 2))
                        SkiMetric(title: "Start time", value: SkiTheme.quantity(turn.start, unit: " s", digits: 2))
                        SkiMetric(title: "End time", value: SkiTheme.quantity(turn.end, unit: " s", digits: 2))
                        SkiMetric(title: "Peak paired roll", value: SkiTheme.quantity(turn.peak, unit: "°"),
                                  detail: "Magnitude of mean boot roll")
                        SkiMetric(title: "Apex time", value: SkiTheme.quantity(turn.apex, unit: " s", digits: 2),
                                  detail: "Relative to session start")
                        SkiMetric(title: "Right − left lag", value: signedLag(turn.lag),
                                  detail: lagDescription(turn.lag))
                        SkiMetric(title: "Roll symmetry", value: SkiTheme.quantity(turn.symmetry, unit: "°"),
                                  detail: "Mean absolute left–right difference")
                        SkiMetric(title: "Roll smoothness", value: SkiTheme.quantity(turn.smoothness, unit: " °/s²"),
                                  detail: "RMS roll angular acceleration")
                        SkiMetric(title: "Relative boot angle", value: SkiTheme.quantity(turn.relativeAngle, unit: "°"),
                                  detail: "Mean 3D orientation difference")
                        SkiMetric(title: "Yaw-rate difference", value: SkiTheme.quantity(turn.steering, unit: " °/s"),
                                  detail: "Mean absolute left–right difference")
                        SkiMetric(title: "Entry roll rate", value: SkiTheme.quantity(turn.transitionSpeed, unit: " °/s"),
                                  detail: "Magnitude of mean boot roll rate at turn start")
                        SkiMetric(title: "Peak acceleration", value: SkiTheme.quantity(turn.peakAcceleration, unit: " m/s²"),
                                  detail: "Highest sensor magnitude across either boot")
                    }
                    LabeledContent("Experimental style", value: turn.style)
                    LabeledContent("Detector confidence", value: turn.confidence)
                }

                if turn.start.isFinite, turn.end.isFinite, turn.start < turn.end {
                    let timeline = SkiReplayTimeline(store.frames, range: turn.start...turn.end)
                    SkiBootSampleStats(frames: timeline.visibleFrames)
                    SkiReplayView(timeline: timeline, turns: [turn], apex: turn.apex, direction: turn.direction)
                        .id(turn.id)
                }
            } else {
                SkiEmpty(title: "Turn unavailable",
                         detail: "Return to the session to open a turn from the current analysis.",
                         icon: "arrow.turn.up.right")
            }
        }
        .navigationTitle("Turn detail")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func signedLag(_ lag: Double) -> String {
        guard lag.isFinite else { return "—" }
        return (lag > 0 ? "+" : "") + SkiTheme.quantity(lag, unit: " s", digits: 3)
    }

    private func lagDescription(_ lag: Double) -> String {
        guard lag.isFinite else { return "Timing unavailable" }
        if lag > 0 { return "Right reached the roll threshold later" }
        if lag < 0 { return "Left reached the roll threshold later" }
        return "Both reached the roll threshold together"
    }
}

private struct SkiReplayView: View {
    @Environment(\.scenePhase) private var scenePhase
    let timeline: SkiReplayTimeline
    let apex: Double?
    let direction: String?
    let chartData: SkiChartData
    let turns: [Turn]

    @State private var selectedTime: Double?
    @State private var isPlaying = false
    @State private var speed = 1.0

    init(timeline: SkiReplayTimeline, turns: [Turn], apex: Double? = nil, direction: String? = nil) {
        self.timeline = timeline
        self.apex = apex
        self.direction = direction
        self.chartData = SkiChartData(timeline)
        self.turns = turns.filter { timeline.range.contains($0.apex) && $0.start.isFinite && $0.end.isFinite }
    }

    private var time: Double {
        min(max(selectedTime ?? timeline.range.lowerBound, timeline.range.lowerBound), timeline.range.upperBound)
    }

    private var scrubber: Binding<Double> {
        Binding(get: { time }, set: {
            isPlaying = false
            selectedTime = $0
        })
    }

    private var chartCursor: Binding<Double?> {
        Binding(get: { time }, set: { value in
            guard let value else { return }
            isPlaying = false
            selectedTime = value
        })
    }

    var body: some View {
        SkiCard {
            SkiHeading(title: apex == nil ? "Session playback" : "Turn playback")
            Text(SkiTheme.quantity(time, unit: " s", digits: 2))
                .font(.title2.weight(.bold).monospacedDigit())
                .accessibilityLabel("Selected session time")
                .accessibilityValue(SkiTheme.quantity(time, unit: " s", digits: 2))

            Slider(value: scrubber, in: timeline.range)
                .accessibilityLabel("Playback position")
                .accessibilityValue(SkiTheme.quantity(time, unit: " seconds", digits: 2))

            if !turns.isEmpty {
                SkiReplayTurnMarkers(turns: turns, range: timeline.range, time: time) { turn in
                    isPlaying = false
                    selectedTime = turn.apex
                }
            }

            if timeline.frame(at: time) == nil {
                Label("No paired sample at this time", systemImage: "rectangle.dashed")
                    .font(.footnote).foregroundStyle(SkiTheme.warning)
            }

            ViewThatFits(in: .horizontal) {
                HStack { playButton; speedPicker }
                VStack { playButton; speedPicker }
            }
        }
        if let apex, let direction, timeline.range.contains(apex) {
            SkiTurnSchematic(direction: direction, range: timeline.range, apex: apex, cursor: time)
        }
        SkiPoseScene(frame: timeline.frame(at: time))
        SkiMotionCharts(timeline: timeline, data: chartData, cursor: chartCursor)
            .task(id: isPlaying) { await play() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { isPlaying = false }
            }
            .onDisappear { isPlaying = false }
    }

    private var playButton: some View {
        Button {
            if !isPlaying && time >= timeline.range.upperBound {
                selectedTime = timeline.range.lowerBound
            }
            isPlaying.toggle()
        } label: {
            Label(isPlaying ? "Pause playback" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
        }
        .buttonStyle(SkiActionStyle())
        .disabled(timeline.visibleFrames.isEmpty)
    }

    private var speedPicker: some View {
        Picker("Playback speed", selection: $speed) {
            ForEach([0.25, 0.5, 1.0, 1.5, 2.0], id: \.self) { value in
                Text(value.formatted() + "×").tag(value)
            }
        }
        .pickerStyle(.menu)
        .frame(minHeight: 44)
    }

    @MainActor private func play() async {
        guard isPlaying else { return }
        var previous = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled && isPlaying {
            do {
                try await Task.sleep(nanoseconds: 50_000_000)
            } catch {
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let next = min(timeline.range.upperBound, time + (now - previous) * speed)
            selectedTime = next
            previous = now
            if next >= timeline.range.upperBound {
                isPlaying = false
            }
        }
    }
}

private struct SkiBootSampleStats: View {
    let frames: ArraySlice<Frame>

    var body: some View {
        SkiCard {
            SkiHeading(title: "Left and right boot stats",
                       description: "From available paired replay samples. Roll is estimated.")
            SkiMetricGrid {
                bootMetrics("Left", color: SkiTheme.accent, pose: \.left)
                bootMetrics("Right", color: SkiTheme.right, pose: \.right)
            }
        }
    }

    private func bootMetrics(_ side: String, color: Color, pose: KeyPath<Frame, Pose>) -> some View {
        let rolls = frames.lazy.map { abs($0[keyPath: pose].roll) }.filter { $0.isFinite }
        let acceleration = frames.lazy.map { $0[keyPath: pose].acceleration }.filter { $0.isFinite }
        return Group {
            SkiMetric(title: "\(side) peak roll magnitude", value: SkiTheme.quantity(rolls.max() ?? .nan, unit: "°"),
                      tint: color)
            SkiMetric(title: "\(side) mean roll magnitude", value: SkiTheme.quantity(skiFiniteMean(rolls), unit: "°"),
                      tint: color)
            SkiMetric(title: "\(side) peak acceleration", value: SkiTheme.quantity(acceleration.max() ?? .nan, unit: " m/s²"),
                      detail: "Sensor magnitude", tint: color)
        }
    }
}

private struct SkiSessionTurnStats: View {
    let turns: [Turn]

    var body: some View {
        let left = turns.lazy.filter { $0.direction.caseInsensitiveCompare("left") == .orderedSame }.count
        let right = turns.lazy.filter { $0.direction.caseInsensitiveCompare("right") == .orderedSame }.count
        let styles = Dictionary(grouping: turns, by: \.style).mapValues(\.count)
        SkiMetricGrid {
            SkiMetric(title: "Left turns", value: left.formatted(), tint: SkiTheme.accent)
            SkiMetric(title: "Right turns", value: right.formatted(), tint: SkiTheme.right)
            SkiMetric(title: "Mean turn duration", value: SkiTheme.quantity(skiFiniteMean(turns.lazy.map { $0.end - $0.start }), unit: " s", digits: 2))
            SkiMetric(title: "Mean lag magnitude", value: SkiTheme.quantity(skiFiniteMean(turns.lazy.map { abs($0.lag) }), unit: " s", digits: 3))
            SkiMetric(title: "Mean turn roll difference", value: SkiTheme.quantity(mean(\.symmetry), unit: "°"),
                      detail: "Absolute left–right difference")
            SkiMetric(title: "Mean turn smoothness", value: SkiTheme.quantity(mean(\.smoothness), unit: " °/s²"),
                      detail: "Average of per-turn RMS values")
            SkiMetric(title: "Mean relative boot angle", value: SkiTheme.quantity(mean(\.relativeAngle), unit: "°"),
                      detail: "Average of per-turn 3D orientation differences")
        }
        Text("Experimental style counts")
            .font(.subheadline.weight(.semibold))
        ForEach(styles.keys.sorted(), id: \.self) { style in
            LabeledContent(style, value: (styles[style] ?? 0).formatted())
                .font(.subheadline)
        }
    }

    private func mean(_ field: KeyPath<Turn, Double>) -> Double {
        skiFiniteMean(turns.lazy.map { $0[keyPath: field] })
    }
}

private func skiFiniteMean(_ values: some Sequence<Double>) -> Double {
    var count = 0
    var sum = 0.0
    for value in values where value.isFinite {
        count += 1
        sum += value
    }
    return count == 0 ? .nan : sum / Double(count)
}

private struct SkiReplayTurnMarkers: View {
    let turns: [Turn]
    let range: ClosedRange<Double>
    let time: Double
    let select: (Turn) -> Void

    private let inset: CGFloat = 10
    private var activeTurn: Turn? { turns.first { time >= $0.start && time <= $0.end } }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 2 * inset)
            Canvas { context, size in
                let center = size.height / 2
                var rail = Path()
                rail.move(to: CGPoint(x: inset, y: center))
                rail.addLine(to: CGPoint(x: inset + width, y: center))
                context.stroke(rail, with: .color(SkiTheme.border), lineWidth: 2)
                for turn in turns {
                    let x = position(turn.apex, width: width)
                    let selected = activeTurn?.id == turn.id
                    let radius: CGFloat = selected ? 6 : 3
                    let color = turn.direction.caseInsensitiveCompare("left") == .orderedSame ? SkiTheme.accent : SkiTheme.right
                    let marker = Path(ellipseIn: CGRect(x: x - radius, y: center - radius,
                                                        width: 2 * radius, height: 2 * radius))
                    context.fill(marker, with: .color(color))
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                let closest = turns.min {
                    abs(position($0.apex, width: width) - tap.location.x) <
                        abs(position($1.apex, width: width) - tap.location.x)
                }
                if let closest { select(closest) }
            })
            .accessibilityHidden(true)
        }
        .frame(height: 44)

        Menu {
            ForEach(turns) { turn in
                Button {
                    select(turn)
                } label: {
                    Label("Turn \(turn.id), \(turn.direction), \(SkiTheme.quantity(turn.apex, unit: " s", digits: 2))",
                          systemImage: activeTurn?.id == turn.id ? "checkmark.circle" : "scope")
                }
            }
        } label: {
            Label(activeTurn.map { "Turn \($0.id) · \($0.direction)" } ?? "Jump to turn apex", systemImage: "scope")
                .frame(minHeight: 44)
        }
        .accessibilityLabel("Jump to turn apex")
        .accessibilityValue(activeTurn.map { "Turn \($0.id), \($0.direction)" } ?? "No turn at playback position")
    }

    private func position(_ time: Double, width: CGFloat) -> CGFloat {
        inset + width * CGFloat((time - range.lowerBound) / (range.upperBound - range.lowerBound))
    }
}
