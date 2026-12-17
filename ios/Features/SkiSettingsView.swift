import SwiftUI

struct SkiSettingsView: View {
    @EnvironmentObject private var store: SkiStore

    var body: some View {
        SkiPage {
            SkiCard {
                SkiHeading(title: "Recording setup")
                Toggle("Simulation mode", isOn: $store.demo)
                    .accessibilityHint("Uses synthetic samples through the demo transport")
                Picker("Orientation filter", selection: $store.filter) {
                    Text("Adaptive").tag("Adaptive")
                    Text("Gyro").tag("Gyro")
                }
                .pickerStyle(.menu)
                Text(store.filter == "Adaptive" ?
                     "Adaptive uses acceleration to help stabilize orientation estimates." :
                     "Gyro integrates angular velocity. Orientation estimates can drift over time.")
                    .font(.footnote).foregroundStyle(SkiTheme.muted)
                LabeledContent("Nominal sensor sampling rate", value: "208 Hz")
                Text("The rate shown in Devices is observed from incoming samples.")
                    .font(.footnote).foregroundStyle(SkiTheme.muted)
                if store.recording {
                    Text("These settings are locked during recording.").font(.footnote)
                }
            }
            .disabled(store.recording)

            SkiCard {
                SkiHeading(title: "Privacy")
                Label("Session files contain boot sensor data and session metadata.", systemImage: "lock")
                Toggle("Hide device identifiers in CSV", isOn: $store.redactCSV)
                Text("When enabled, export prepares a CSV with device identifiers hidden. Other export formats can still identify devices.")
                    .font(.footnote).foregroundStyle(SkiTheme.muted)
                Label("Choose a destination in the system share sheet.", systemImage: "square.and.arrow.up")
            }
            .font(.subheadline)

            SkiCard {
                SkiHeading(title: "Export session")
                if let run = store.selected, !store.recording {
                    RunRow(run: run)
                    SkiExportControls()
                } else {
                    Text(store.recording ? "Finish recording to export a session." : "Open a session in History to export it.")
                        .font(.subheadline).foregroundStyle(SkiTheme.muted)
                }
                if !store.message.isEmpty {
                    Text(store.message).font(.footnote).foregroundStyle(SkiTheme.muted)
                }
            }
        }
        .navigationTitle("Settings")
    }
}

struct SkiExportControls: View {
    @EnvironmentObject private var store: SkiStore

    var body: some View {
        Button(action: store.export) {
            Label("Prepare export files", systemImage: "doc.badge.plus")
        }
        .buttonStyle(SkiActionStyle(kind: .secondary))
        .disabled(store.recording || store.selected == nil)

        if !store.exports.isEmpty && !store.recording {
            ShareLink(items: store.exports) {
                Label("Share export files", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(SkiActionStyle())
            ForEach(store.exports, id: \.self) { url in
                Text(url.lastPathComponent).font(.footnote.monospaced()).foregroundStyle(SkiTheme.muted)
            }
        }
    }
}
