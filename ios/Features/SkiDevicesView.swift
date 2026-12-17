import SwiftUI

struct SkiDevicesView: View {
    @EnvironmentObject private var store: SkiStore

    var body: some View {
        SkiPage {
            SkiCard {
                SkiHeading(title: "Sensor connections",
                           description: store.recording ? "Device configuration is locked during recording." :
                            "Connect your boot sensors and assign one to each side.")
                RunSourceTag(demo: store.demo)
                ViewThatFits(in: .horizontal) {
                    HStack { scanButton; disconnectButton }
                    VStack { scanButton; disconnectButton }
                }
                .disabled(store.recording)
                if !store.message.isEmpty {
                    Text(store.message).font(.footnote).foregroundStyle(SkiTheme.muted)
                }
            }

            if store.devices.isEmpty {
                SkiEmpty(title: "No sensors found",
                         detail: store.demo ? "Scan for demo instruments." :
                            "Turn on both sensors and keep them close while scanning.",
                         icon: "sensor.tag.radiowaves.forward")
            }

            ForEach(store.devices) { device in
                SkiDeviceCard(device: device)
            }
        }
        .navigationTitle("Devices")
    }

    private var scanButton: some View {
        Button(action: store.scan) { Label("Scan", systemImage: "antenna.radiowaves.left.and.right") }
            .buttonStyle(SkiActionStyle())
    }

    private var disconnectButton: some View {
        Button(action: store.disconnect) { Label("Disconnect", systemImage: "xmark.circle") }
            .buttonStyle(SkiActionStyle(kind: .secondary))
            .disabled(!store.devices.contains { $0.connected })
    }
}

private struct SkiDeviceCard: View {
    @EnvironmentObject private var store: SkiStore
    let device: Instrument
    @State private var confirmReset = false

    var body: some View {
        SkiCard {
            SkiHeading(title: device.side.displayName + " sensor",
                       description: "ID " + String(device.id, radix: 16, uppercase: true))
            SkiTag(label: device.connected ? "Connected" : "Offline",
                   icon: device.connected ? "checkmark.circle" : "circle.dashed",
                   tint: device.connected ? device.side.displayColor : SkiTheme.muted)

            SkiMetricGrid {
                SkiMetric(title: "Battery", value: device.battery.map { "\($0.formatted()) mV" } ?? "—")
                SkiMetric(title: "Sample rate", value: device.connected && device.hz > 0 ?
                          SkiTheme.quantity(device.hz, unit: " Hz", digits: 0) : "—")
                SkiMetric(title: "Missing samples", value: device.loss.formatted())
            }

            LabeledContent("Firmware", value: device.firmware)
            LabeledContent("Link quality", value: device.quality)
            LabeledContent("Calibration", value: device.calibration)
            LabeledContent("Mount setup", value: device.mounted ? "Captured" : "Required")
            if !device.live.isEmpty {
                LabeledContent("Stream", value: device.live)
            }

            if device.connected {
                VStack(spacing: 10) {
                    Menu {
                        ForEach([SkiSide.unassigned, .left, .right], id: \.self) { side in
                            Button {
                                store.assign(device.id, side)
                            } label: {
                                Label(side.displayName, systemImage: side == device.side ? "checkmark.circle" : "circle")
                            }
                            .disabled(side == device.side)
                        }
                    } label: {
                        Label("Assign side", systemImage: "arrow.left.arrow.right")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(SkiTheme.inset, in: RoundedRectangle(cornerRadius: 14))
                    }

                    NavigationLink {
                        SkiCalibrationView(deviceID: device.id)
                    } label: {
                        Label("Guided calibration", systemImage: "gyroscope")
                    }
                    .buttonStyle(SkiActionStyle())

                    if device.side != .unassigned {
                        NavigationLink {
                            SkiCalibrationView(deviceID: device.id, mountOnly: true)
                        } label: {
                            Label("Mount alignment", systemImage: "level")
                        }
                        .buttonStyle(SkiActionStyle(kind: .secondary))
                    }

                    if device.mounted && !store.demo {
                        Button(role: .destructive) { confirmReset = true } label: {
                            Label("Clear mount setup", systemImage: "arrow.counterclockwise")
                                .frame(minHeight: 44)
                        }
                        .tint(SkiTheme.stop)
                    }
                }
                .disabled(store.recording)
            }
        }
        .font(.subheadline)
        .confirmationDialog("Clear this sensor’s mount setup?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Clear mount setup", role: .destructive) {
                guard !store.recording else { return }
                store.clearMount(device.id)
            }
        }
    }
}

private enum GuideStep: Int, CaseIterable {
    case xUp, xDown, yUp, yDown, zUp, zDown, diagonal, bias, level, tilted

    var name: String {
        switch self {
        case .xUp: return "+X up"
        case .xDown: return "−X up"
        case .yUp: return "+Y up"
        case .yDown: return "−Y up"
        case .zUp: return "+Z up"
        case .zDown: return "−Z up"
        case .diagonal: return "Diagonal check"
        case .bias: return "Gyroscope bias"
        case .level: return "Level mount"
        case .tilted: return "Toe-up mount"
        }
    }

    var instruction: String {
        switch self {
        case .xUp, .xDown, .yUp, .yDown, .zUp, .zDown:
            return "Point the sensor’s \(name.dropLast(3)) axis straight up. Brace the sensor and keep it still during capture."
        case .diagonal:
            return "Hold the sensor at a diagonal, with +X, +Y and +Z equally upward. Brace it and keep it still."
        case .bias:
            return "Rest the sensor on a stable surface and leave it completely still."
        case .level:
            return "Attach the sensor securely. Place both boots level and parallel, with the toes pointing straight ahead."
        case .tilted:
            return "Keep both boots parallel. Raise the toes more than 20° and hold steady without tilting sideways."
        }
    }

    var face: SkiCalibrationFace? {
        switch self {
        case .xUp: return .positiveX
        case .xDown: return .negativeX
        case .yUp: return .positiveY
        case .yDown: return .negativeY
        case .zUp: return .positiveZ
        case .zDown: return .negativeZ
        case .diagonal: return .diagonal
        case .bias: return .gyro
        case .level, .tilted: return nil
        }
    }

    var diagramAngle: Double {
        switch self {
        case .xUp: return -90
        case .xDown: return 90
        case .yUp: return 0
        case .yDown: return 180
        case .zUp: return 0
        case .zDown: return 180
        case .diagonal: return -40
        case .bias, .level: return 0
        case .tilted: return -26
        }
    }
}

struct SkiCalibrationView: View {
    @EnvironmentObject private var store: SkiStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    let deviceID: UInt64
    let mountOnly: Bool

    @State private var step: GuideStep
    @State private var requested: Set<GuideStep> = []

    init(deviceID: UInt64, mountOnly: Bool = false) {
        self.deviceID = deviceID
        self.mountOnly = mountOnly
        _step = State(initialValue: mountOnly ? .level : .xUp)
    }

    private var device: Instrument? { store.devices.first { $0.id == deviceID } }
    private var firstStep: GuideStep { mountOnly ? .level : .xUp }
    private var currentStep: Int { step.rawValue - firstStep.rawValue + 1 }
    private var stepCount: Int { GuideStep.allCases.count - firstStep.rawValue }

    private var canCapture: Bool {
        guard !store.recording, let device, device.connected else { return false }
        return step.face != nil || device.side != .unassigned
    }

    var body: some View {
        SkiPage {
            SkiCard {
                if let device {
                    SkiTag(label: "\(device.side.displayName) · \(device.connected ? "Connected" : "Offline")",
                           icon: "sensor.tag", tint: device.side.displayColor)
                }
                RunSourceTag(demo: store.demo)
                ProgressView(value: Double(currentStep), total: Double(stepCount))
                    .accessibilityLabel("Guide step \(currentStep) of \(stepCount)")
                SkiHeading(title: step.name, description: step.instruction)
                CalibrationSchematic(step: step)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: step)
                if store.recording {
                    Text("Calibration is locked during recording.").font(.footnote)
                } else if device?.connected != true {
                    Text("Reconnect this sensor before capturing.").font(.footnote)
                } else if step.face == nil && device?.side == .unassigned {
                    Text("Assign this sensor to a boot before capturing its mount.").font(.footnote)
                }
                Button(action: capture) {
                    Label(requested.contains(step) ? "Retry capture" : "Capture",
                          systemImage: requested.contains(step) ? "arrow.clockwise" : "scope")
                }
                .buttonStyle(SkiActionStyle())
                .disabled(!canCapture)
                if requested.contains(step) {
                    Text(step == .tilted ?
                         "Use Done once mount setup shows Captured. You can retry this pose." :
                         "Check the sensor status before continuing. Retry this pose if capture fails.")
                        .font(.footnote).foregroundStyle(SkiTheme.muted)
                }

                ViewThatFits(in: .horizontal) {
                    HStack { backButton; nextButton }
                    VStack { backButton; nextButton }
                }
            }
            if let device {
                SkiCard {
                    SkiHeading(title: "Sensor status")
                    if !device.progress.isEmpty {
                        Text(device.progress).font(.headline)
                    }
                    LabeledContent("Calibration", value: device.calibration)
                    LabeledContent("Mount setup", value: device.mounted ? "Captured" : "Required")
                    if !store.message.isEmpty {
                        Text(store.message).font(.footnote).foregroundStyle(SkiTheme.muted)
                    }
                }
            }
        }
        .navigationTitle(mountOnly ? "Mount alignment" : "Calibration")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var backButton: some View {
        Button {
            if let previous = GuideStep(rawValue: step.rawValue - 1) { step = previous }
        } label: {
            Label("Back", systemImage: "chevron.left")
        }
        .buttonStyle(SkiActionStyle(kind: .secondary))
        .disabled(step == firstStep)
    }

    private var nextButton: some View {
        Button {
            if let next = GuideStep(rawValue: step.rawValue + 1) {
                step = next
            } else {
                dismiss()
            }
        } label: {
            Label(step == .tilted ? "Done" : "Next pose", systemImage: step == .tilted ? "checkmark" : "chevron.right")
        }
        .buttonStyle(SkiActionStyle(kind: .secondary))
        .disabled(!canAdvance)
    }

    private var canAdvance: Bool {
        guard requested.contains(step), let device else { return false }
        if let face = step.face { return device.completedFace == face }
        return device.mountStep == (step == .tilted ? 2 : 1)
    }

    private func capture() {
        guard canCapture else { return }
        requested.insert(step)
        if let face = step.face {
            store.capture(deviceID, face)
        } else {
            store.mount(deviceID, step == .tilted)
        }
    }
}

private struct CalibrationSchematic: View {
    let step: GuideStep

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if step.face == nil {
                    VStack {
                        Spacer()
                        Rectangle().fill(SkiTheme.border).frame(height: 2)
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 35)
                    boot.rotateForGuide(step.diagramAngle)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.headline.weight(.bold)).foregroundStyle(SkiTheme.accent)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 12)
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(SkiTheme.navy)
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(SkiTheme.accent, lineWidth: 2)
                            }
                            .frame(width: 62, height: 40)
                            .rotateForGuide(step.diagramAngle)
                        Text(step.rawValue < 6 ? String(step.name.dropLast(3)) : "IMU")
                            .font(.caption.weight(.bold)).foregroundStyle(SkiTheme.ice)
                    }
                    .padding(.top, 20)
                }
            }
            .frame(height: 125)
            Text(step.face == nil ? "Schematic · side view" : "Schematic · arrow points up")
                .font(.caption.weight(.medium))
                .foregroundStyle(SkiTheme.muted)
        }
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(SkiTheme.inset, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)
    }

    private var boot: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 7).fill(SkiTheme.navy)
                .frame(width: 57, height: 24).offset(x: 17, y: -4)
            RoundedRectangle(cornerRadius: 7).fill(SkiTheme.navy)
                .frame(width: 31, height: 44).offset(x: 10, y: -5)
            RoundedRectangle(cornerRadius: 4).fill(SkiTheme.accent).frame(width: 90, height: 6)
        }
    }
}

private extension View {
    func rotateForGuide(_ degrees: Double) -> some View {
        rotationEffect(.degrees(degrees))
    }
}
