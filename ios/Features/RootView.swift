import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: SkiStore
    @State private var tab: SkiTab = .home

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                SkiHomeView(openRecord: { tab = .record }, openDevices: { tab = .devices },
                            openHistory: { tab = .history })
            }
            .tabItem { Label("Home", systemImage: "house") }.tag(SkiTab.home)

            NavigationStack {
                SkiRecordingView(openDevices: { tab = .devices })
            }
            .tabItem { Label("Record", systemImage: store.recording ? "record.circle.fill" : "record.circle") }
            .tag(SkiTab.record)

            NavigationStack { SkiHistoryView() }
                .tabItem { Label("History", systemImage: "calendar") }.tag(SkiTab.history)

            NavigationStack { SkiDevicesView() }
                .tabItem { Label("Devices", systemImage: "sensor.tag.radiowaves.forward") }.tag(SkiTab.devices)

            NavigationStack { SkiSettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(SkiTab.settings)
        }
        .tint(SkiTheme.accent)
    }
}

private enum SkiTab: Hashable { case home, record, history, devices, settings }

struct SkiHomeView: View {
    @EnvironmentObject private var store: SkiStore
    let openRecord: () -> Void
    let openDevices: () -> Void
    let openHistory: () -> Void

    private var personalRuns: [RunSummary] { store.history.filter { !$0.demo } }
    private var latest: RunSummary? { store.history.max { $0.date < $1.date } }

    var body: some View {
        SkiPage {
            hero
            SkiCard {
                SkiHeading(title: "Your stats", description: "From saved sensor sessions")
                if personalRuns.isEmpty {
                    Text("Record a sensor session to see your personal totals.")
                        .font(.subheadline).foregroundStyle(SkiTheme.muted)
                } else {
                    SkiMetricGrid {
                        SkiMetric(title: "Sessions", value: personalRuns.count.formatted())
                        SkiMetric(title: "Recorded time", value: SkiTheme.duration(personalRuns.reduce(0) { $0 + $1.duration }))
                        SkiMetric(title: "Estimated turns", value: personalRuns.reduce(0) { $0 + $1.count }.formatted())
                    }
                }
            }

            SkiCard {
                SkiHeading(title: "Sensor setup")
                ForEach([SkiSide.left, .right], id: \.self) { side in
                    let instrument = store.devices.first { $0.side == side && $0.connected }
                    Label("\(side.displayName) · \(readiness(instrument))",
                          systemImage: instrument == nil ? "circle.dashed" : "checkmark.circle")
                        .foregroundStyle(side.displayColor)
                        .font(.subheadline.weight(.semibold))
                }
                Button(action: openDevices) { Label("Manage devices", systemImage: "sensor.tag") }
                    .buttonStyle(SkiActionStyle(kind: .secondary))
            }

            if let latest {
                SkiCard {
                    SkiHeading(title: "Latest session")
                    RunRow(run: latest)
                    Button(action: openHistory) { Label("Browse history", systemImage: "calendar") }
                        .buttonStyle(SkiActionStyle(kind: .secondary))
                }
            }
        }
        .navigationTitle("SkiSense")
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(store.demo ? "Simulation mode" : "Sensor mode",
                  systemImage: store.demo ? "waveform.path" : "sensor.tag")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SkiTheme.ice)

            Text(store.recording ? "Session in progress" : "Track your turns")
                .font(.largeTitle.weight(.black))
                .accessibilityAddTraits(.isHeader)
            Text(store.demo ? "Record synthetic motion through the demo transport." :
                    "Record both boot sensors and review their motion side by side.")
                .font(.subheadline)
                .foregroundStyle(Color(red: 0.80, green: 0.89, blue: 0.98))

            Button(action: openRecord) {
                Label(store.recording ? "Return to recording" : "Open recorder",
                      systemImage: store.recording ? "waveform" : "record.circle")
                    .font(.headline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 46)
                    .foregroundStyle(SkiTheme.navy)
                    .background(SkiTheme.ice, in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 26)
                .fill(LinearGradient(colors: [SkiTheme.navy, Color(red: 0.07, green: 0.19, blue: 0.31)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    HeroContours()
                        .clipShape(RoundedRectangle(cornerRadius: 26))
                }
        }
    }

    private func readiness(_ device: Instrument?) -> String {
        guard let device else { return "Offline" }
        return device.mounted ? "Mounted" : "Mount setup needed"
    }
}

private struct HeroContours: View {
    var body: some View {
        Canvas { context, size in
            for index in 0..<12 {
                let offset = CGFloat(index) * 13
                var line = Path()
                line.move(to: CGPoint(x: size.width * 0.48 + offset, y: size.height))
                line.addQuadCurve(to: CGPoint(x: size.width + offset - 30, y: -12),
                                  control: CGPoint(x: size.width * 0.97 + offset, y: size.height * 0.76))
                context.stroke(line, with: .color(SkiTheme.ice.opacity(0.12)), lineWidth: index == 4 ? 2 : 1)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct RunRow: View {
    let run: RunSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(run.date.formatted(date: .abbreviated, time: .shortened))
                .font(.headline).foregroundStyle(SkiTheme.ink)
            RunSourceTag(demo: run.demo)
            Text("\(SkiTheme.duration(run.duration)) · \(run.count.formatted()) estimated turns")
                .font(.subheadline).foregroundStyle(SkiTheme.muted)
        }
        .accessibilityElement(children: .combine)
    }
}
