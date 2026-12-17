import SwiftUI

struct SkiRecordingView: View {
    @EnvironmentObject private var store: SkiStore
    let openDevices: () -> Void
    @State private var showSummary = false
    @State private var awaitingStop = false
    @State private var lastSelectionID: String?
    @State private var savedRun: RunSummary?
    @State private var liveCursor: Double?
    @State private var lastPairObserved: TimeInterval?

    var body: some View {
        SkiPage {
            recorder
            if store.recording {
                SkiCard {
                    SkiHeading(title: "Live boot roll", description: "Estimated orientation from synchronized sensor samples")
                    SkiMetricGrid {
                        SkiMetric(title: "Left", value: latest.map { SkiTrace.roll.display($0.left) } ?? "—",
                                  tint: SkiTheme.accent)
                        SkiMetric(title: "Right", value: latest.map { SkiTrace.roll.display($0.right) } ?? "—",
                                  tint: SkiTheme.right)
                    }
                    if latest == nil {
                        Text(store.paused ? "No paired sample available for this pause." : "Waiting for a fresh paired sample.")
                            .font(.footnote).foregroundStyle(SkiTheme.warning)
                    }
                }
                let end = max(0.001, store.frames.last?.time ?? 0)
                let timeline = SkiReplayTimeline(store.frames, range: max(0, end - 15)...end)
                let inspectedTime = liveCursor.flatMap { timeline.range.contains($0) ? $0 : nil }
                SkiPoseScene(frame: inspectedTime == nil ? latest : inspectedTime.flatMap { timeline.frame(at: $0) },
                             title: inspectedTime == nil ? "Live boot orientation" : "Boot orientation at cursor")
                if inspectedTime != nil {
                    Button {
                        liveCursor = nil
                    } label: {
                        Label("Follow live data", systemImage: "waveform")
                    }
                    .buttonStyle(SkiActionStyle(kind: .secondary))
                }
                if !store.frames.isEmpty {
                    SkiMotionCharts(timeline: timeline, data: SkiChartData(timeline), cursor: Binding(
                        get: { inspectedTime ?? latest?.time },
                        set: { if let time = $0 { liveCursor = time } }
                    ))
                }
            }

            SkiCard {
                SkiHeading(title: "Boot sensors")
                ForEach([SkiSide.left, .right], id: \.self) { side in
                    let instrument = store.devices.first { $0.side == side && $0.connected }
                    VStack(alignment: .leading, spacing: 4) {
                        Label(side.displayName, systemImage: instrument == nil ? "circle.dashed" : "sensor.tag")
                            .font(.headline).foregroundStyle(side.displayColor)
                        if let instrument {
                            Text([instrument.live, instrument.quality, instrument.mounted ? "Mounted" : "Mount required"]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(SkiTheme.muted)
                        } else {
                            Text("Offline").font(.footnote).foregroundStyle(SkiTheme.muted)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if !store.recording {
                    Button(action: openDevices) { Label("Set up sensors", systemImage: "slider.horizontal.3") }
                        .buttonStyle(SkiActionStyle(kind: .secondary))
                }
            }
        }
        .navigationTitle("Record")
        .navigationDestination(isPresented: $showSummary) {
            if let run = savedRun {
                SkiRunDetailView(run: run)
            } else if let run = store.selected, run.id != lastSelectionID {
                SkiRunDetailView(run: run)
            } else {
                SkiPage {
                    SkiEmpty(title: "Recording ended",
                             detail: store.message.isEmpty ? "The session is not available for review yet." : store.message,
                             icon: "waveform")
                }
                .navigationTitle("Summary")
            }
        }
        .onChange(of: store.recording) { _, recording in
            if recording {
                liveCursor = nil
            } else if awaitingStop {
                awaitingStop = false
                showSummary = true
            }
        }
        .onChange(of: store.frames.last?.time, initial: true) { _, time in
            lastPairObserved = time.map { _ in ProcessInfo.processInfo.systemUptime }
        }
    }

    private var latest: Frame? {
        guard let frame = store.frames.last, let lastPairObserved,
              store.paused || ProcessInfo.processInfo.systemUptime - lastPairObserved <= 0.6,
              store.devices.contains(where: { $0.side == .left && $0.connected }),
              store.devices.contains(where: { $0.side == .right && $0.connected }) else { return nil }
        return frame
    }

    private var recorder: some View {
        SkiCard {
            RunSourceTag(demo: store.demo)
            SkiHeading(title: store.recording ? (store.paused ? "Paused" : "Recording") : "New session")
            Text(SkiTheme.duration(store.recording ? store.elapsed : 0))
                .font(.system(.largeTitle, design: .monospaced, weight: .heavy))
                .contentTransition(.numericText())
                .accessibilityLabel("Elapsed time")
                .accessibilityValue(SkiTheme.duration(store.recording ? store.elapsed : 0))
            if !store.message.isEmpty {
                Text(store.message).font(.subheadline).foregroundStyle(SkiTheme.muted)
            }
            if store.recording {
                ViewThatFits(in: .horizontal) {
                    HStack { pauseButton; stopButton }
                    VStack { pauseButton; stopButton }
                }
            } else {
                Button(action: store.start) {
                    Label(store.demo ? "Start simulation" : "Start recording", systemImage: "record.circle")
                }
                .buttonStyle(SkiActionStyle())
            }
        }
    }

    private var pauseButton: some View {
        Button(action: store.pause) {
            Label(store.paused ? "Resume" : "Pause", systemImage: store.paused ? "play.fill" : "pause.fill")
        }
        .buttonStyle(SkiActionStyle(kind: .secondary))
    }

    private var stopButton: some View {
        Button {
            lastSelectionID = store.selected?.id
            let previousRuns = Set(store.history.map(\.id))
            awaitingStop = true
            store.stop()
            savedRun = store.history.filter { !previousRuns.contains($0.id) }.max { $0.date < $1.date }
        } label: {
            Label("Stop & review", systemImage: "stop.fill")
        }
        .buttonStyle(SkiActionStyle(kind: .stop))
        .disabled(awaitingStop)
    }
}
