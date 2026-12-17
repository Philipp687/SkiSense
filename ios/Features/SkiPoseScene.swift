import SceneKit
import SwiftUI
import simd

enum SkiPoseColor: String, CaseIterable, Identifiable {
    case inclination = "Inclination"
    case acceleration = "Acceleration"

    var id: Self { self }

    var caption: String {
        switch self {
        case .inclination: return "Estimated tilt from world up · 0° to 90°+"
        case .acceleration: return "Acceleration magnitude · 0 to 25+ m/s²"
        }
    }

    func display(_ pose: Pose?) -> String {
        guard let pose else { return "—" }
        switch self {
        case .inclination: return SkiTheme.quantity(SkiOrientation.inclination(pose) ?? .nan, unit: "°")
        case .acceleration: return SkiTheme.quantity(pose.acceleration, unit: " m/s²")
        }
    }

    func fraction(_ pose: Pose) -> Double? {
        let value: Double
        switch self {
        case .inclination: value = (SkiOrientation.inclination(pose) ?? .nan) / 90
        case .acceleration: value = pose.acceleration / 25
        }
        guard value.isFinite else { return nil }
        return max(0, min(1, value))
    }
}

private enum SkiOrientation {
    /// Basis map (X forward, Y left, Z up) → (X, −Z, Y) in SceneKit.
    static func quaternion(_ pose: Pose) -> simd_quatf? {
        let components = SIMD4<Float>(Float(pose.x), Float(pose.z), -Float(pose.y), Float(pose.w))
        let length = simd_length(components)
        guard length.isFinite, length > 0 else { return nil }
        return simd_quatf(vector: components / length)
    }

    static func inclination(_ pose: Pose) -> Double? {
        guard let orientation = quaternion(pose) else { return nil }
        let bootUp = orientation.act(SIMD3<Float>(0, 1, 0))
        return acos(Double(max(-1, min(1, bootUp.y)))) * 180 / .pi
    }
}

struct SkiPoseScene: View {
    let frame: Frame?
    var title = "Estimated boot orientation"
    @State private var colorMode: SkiPoseColor = .inclination
    @State private var zoom = 1.0
    @State private var separation = 1.0
    @State private var resetCount = 0

    var body: some View {
        SkiCard {
            SkiHeading(title: title,
                       description: "Drag to orbit, pinch to zoom. The grid represents the world reference plane.")
            ZStack(alignment: .top) {
                SkiSceneViewport(frame: frame, mode: colorMode, zoom: zoom, separation: separation,
                                 resetCount: resetCount)
                    .frame(height: 285)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
                if orientationsUnavailable {
                    Text("No valid paired orientation")
                        .font(.footnote.weight(.semibold))
                        .padding(9)
                        .background(SkiTheme.surface, in: Capsule())
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }

            Picker("Color represents", selection: $colorMode) {
                ForEach(SkiPoseColor.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            .accessibilityLabel("3D color represents")

            VStack(alignment: .leading, spacing: 5) {
                LinearGradient(colors: [Color(uiColor: SkiSceneViewport.lowColor), Color(uiColor: SkiSceneViewport.highColor)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(height: 7)
                    .clipShape(Capsule())
                    .accessibilityHidden(true)
                Text(colorMode.caption).font(.caption).foregroundStyle(SkiTheme.muted)
            }

            SkiMetricGrid {
                SkiMetric(title: "Left boot", value: colorMode.display(frame?.left),
                          detail: orientationStatus(frame?.left), tint: SkiTheme.accent)
                SkiMetric(title: "Right boot", value: colorMode.display(frame?.right),
                          detail: orientationStatus(frame?.right), tint: SkiTheme.right)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Display separation").font(.subheadline.weight(.semibold))
                Slider(value: $separation, in: 0.6...1.8, step: 0.05)
                    .accessibilityLabel("Display separation")
                    .accessibilityValue(SkiTheme.quantity(separation, unit: " times default", digits: 2))
                Text("Adjusts the spacing of the illustrated skis.")
                    .font(.caption).foregroundStyle(SkiTheme.muted)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Camera zoom").font(.subheadline.weight(.semibold))
                Slider(value: $zoom, in: 0.75...2.2, step: 0.05)
                    .accessibilityLabel("Camera zoom")
                    .accessibilityValue(SkiTheme.quantity(zoom, unit: " times", digits: 2))
                Button {
                    zoom = 1
                    resetCount += 1
                } label: {
                    Label("Reset camera", systemImage: "viewfinder")
                }
                .buttonStyle(SkiActionStyle(kind: .secondary))
            }

            SkiOrientationSchematic()
        }
    }

    private var orientationsUnavailable: Bool {
        guard let frame else { return true }
        return SkiOrientation.quaternion(frame.left) == nil && SkiOrientation.quaternion(frame.right) == nil
    }

    private func orientationStatus(_ pose: Pose?) -> String? {
        guard let pose, SkiOrientation.quaternion(pose) != nil else { return "Orientation unavailable" }
        return nil
    }
}

private struct SkiOrientationSchematic: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Canvas { context, size in
                let origin = CGPoint(x: size.width * 0.45, y: size.height * 0.67)
                let x = CGPoint(x: size.width * 0.85, y: size.height * 0.48)
                let y = CGPoint(x: size.width * 0.19, y: size.height * 0.34)
                let z = CGPoint(x: origin.x, y: size.height * 0.18)
                var plane = Path()
                plane.move(to: CGPoint(x: size.width * 0.11, y: size.height * 0.66))
                plane.addLine(to: CGPoint(x: size.width * 0.58, y: size.height * 0.38))
                plane.addLine(to: CGPoint(x: size.width * 0.93, y: size.height * 0.66))
                plane.addLine(to: CGPoint(x: size.width * 0.46, y: size.height * 0.94))
                plane.closeSubpath()
                context.fill(plane, with: .color(SkiTheme.border.opacity(0.65)))
                context.stroke(plane, with: .color(SkiTheme.muted.opacity(0.55)),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                for (end, color, label) in [(x, SkiTheme.stop, "X"), (y, SkiTheme.accent, "Y"), (z, SkiTheme.right, "Z")] {
                    var arrow = Path()
                    arrow.move(to: origin)
                    arrow.addLine(to: end)
                    let angle = atan2(end.y - origin.y, end.x - origin.x)
                    for turn in [-0.5, 0.5] {
                        arrow.move(to: end)
                        arrow.addLine(to: CGPoint(x: end.x - 8 * cos(angle + turn),
                                                  y: end.y - 8 * sin(angle + turn)))
                    }
                    context.stroke(arrow, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    context.draw(Text(label).font(.caption.weight(.bold)).foregroundColor(color),
                                 at: CGPoint(x: end.x, y: end.y - 11), anchor: .bottom)
                }
            }
            .frame(height: 88)
            .background(SkiTheme.inset, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
            Text("Axis schematic · X forward, Y left, Z up. Turquoise and blue markers identify left and right.")
                .font(.footnote).foregroundStyle(SkiTheme.muted)
        }
    }
}

private struct SkiSceneViewport: UIViewRepresentable {
    let frame: Frame?
    let mode: SkiPoseColor
    let zoom: Double
    let separation: Double
    let resetCount: Int

    static let lowColor = UIColor(red: 0.04, green: 0.65, blue: 0.67, alpha: 1)
    static let highColor = UIColor(red: 1, green: 0.49, blue: 0.17, alpha: 1)

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.allowsCameraControl = true
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = UIColor(red: 0.045, green: 0.08, blue: 0.14, alpha: 1)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        let halfSpacing = Float(separation * 0.5)
        coordinator.left.node.position.z = -halfSpacing
        coordinator.right.node.position.z = halfSpacing
        coordinator.left.update(frame?.left, colorBy: mode)
        coordinator.right.update(frame?.right, colorBy: mode)
        if coordinator.lastReset != resetCount {
            coordinator.resetCamera()
            view.pointOfView = coordinator.camera
            coordinator.lastReset = resetCount
        }
        if coordinator.lastZoom != zoom || coordinator.appliedReset != resetCount {
            (view.pointOfView ?? coordinator.camera).camera?.fieldOfView = CGFloat(42 / zoom)
            coordinator.lastZoom = zoom
            coordinator.appliedReset = resetCount
        }
    }

    final class Coordinator {
        let scene = SCNScene()
        let left = Rig(marker: UIColor(red: 0.30, green: 0.98, blue: 0.80, alpha: 1))
        let right = Rig(marker: UIColor(red: 0.55, green: 0.65, blue: 1, alpha: 1))
        let camera = SCNNode()
        var lastReset = 0
        var appliedReset = -1
        var lastZoom = 1.0

        init() {
            left.node.position = SCNVector3(0, 0.38, -0.5)
            right.node.position = SCNVector3(0, 0.38, 0.5)
            scene.rootNode.addChildNode(left.node)
            scene.rootNode.addChildNode(right.node)
            addGrid()
            addAxes()

            camera.camera = SCNCamera()
            camera.camera?.zFar = 40
            scene.rootNode.addChildNode(camera)
            resetCamera()

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 630
            scene.rootNode.addChildNode(ambient)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 1050
            key.eulerAngles = SCNVector3(-0.9, 0.5, 0)
            scene.rootNode.addChildNode(key)
        }

        func resetCamera() {
            camera.position = SCNVector3(2.5, 2.45, 3.0)
            camera.look(at: SCNVector3(0, 0.23, 0))
        }

        private func addGrid() {
            let plane = SCNBox(width: 3.8, height: 0.025, length: 2.7, chamferRadius: 0.018)
            plane.firstMaterial?.diffuse.contents = UIColor(red: 0.085, green: 0.15, blue: 0.22, alpha: 1)
            let base = SCNNode(geometry: plane)
            base.position.y = -0.47
            scene.rootNode.addChildNode(base)
            let gridColor = UIColor(red: 0.19, green: 0.29, blue: 0.41, alpha: 1)
            for index in -7...7 {
                let line = SCNBox(width: 0.009, height: 0.005, length: 2.62, chamferRadius: 0)
                line.firstMaterial?.diffuse.contents = gridColor
                let node = SCNNode(geometry: line)
                node.position = SCNVector3(Float(index) * 0.25, -0.454, 0)
                scene.rootNode.addChildNode(node)
            }
            for index in -5...5 {
                let line = SCNBox(width: 3.7, height: 0.005, length: 0.009, chamferRadius: 0)
                line.firstMaterial?.diffuse.contents = gridColor
                let node = SCNNode(geometry: line)
                node.position = SCNVector3(0, -0.453, Float(index) * 0.25)
                scene.rootNode.addChildNode(node)
            }
        }

        private func addAxes() {
            let axes = SCNNode()
            axes.position = SCNVector3(-1.28, -0.44, 1.02)
            scene.rootNode.addChildNode(axes)
            let vectors: [(String, SIMD3<Float>, UIColor)] = [
                ("X", SIMD3(1, 0, 0), .systemPink),
                ("Y", SIMD3(0, 0, -1), .systemMint),
                ("Z", SIMD3(0, 1, 0), .systemBlue)
            ]
            for (name, direction, color) in vectors {
                let shaft = SCNNode(geometry: SCNCylinder(radius: 0.012, height: 0.36))
                let arrow = SCNNode(geometry: SCNCone(topRadius: 0, bottomRadius: 0.037, height: 0.09))
                let orientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: direction)
                shaft.simdOrientation = orientation
                arrow.simdOrientation = orientation
                shaft.simdPosition = direction * 0.18
                arrow.simdPosition = direction * 0.40
                shaft.geometry?.firstMaterial?.diffuse.contents = color
                arrow.geometry?.firstMaterial?.diffuse.contents = color
                axes.addChildNode(shaft)
                axes.addChildNode(arrow)

                let text = SCNText(string: name, extrusionDepth: 0.01)
                text.font = UIFont.monospacedSystemFont(ofSize: 1, weight: .bold)
                text.firstMaterial?.diffuse.contents = UIColor.white
                let label = SCNNode(geometry: text)
                label.simdScale = SIMD3(repeating: 0.11)
                label.simdPosition = direction * 0.47
                label.constraints = [SCNBillboardConstraint()]
                axes.addChildNode(label)
            }
        }
    }

    final class Rig {
        let node = SCNNode()
        let deck = SCNMaterial()

        init(marker: UIColor) {
            let outline = UIBezierPath()
            outline.move(to: CGPoint(x: -1.02, y: -0.11))
            outline.addQuadCurve(to: CGPoint(x: -0.91, y: -0.15), controlPoint: CGPoint(x: -1.02, y: -0.15))
            outline.addQuadCurve(to: CGPoint(x: 0.68, y: -0.17), controlPoint: CGPoint(x: -0.20, y: -0.09))
            outline.addQuadCurve(to: CGPoint(x: 1.07, y: 0), controlPoint: CGPoint(x: 0.95, y: -0.21))
            outline.addQuadCurve(to: CGPoint(x: 0.68, y: 0.17), controlPoint: CGPoint(x: 0.95, y: 0.21))
            outline.addQuadCurve(to: CGPoint(x: -0.91, y: 0.15), controlPoint: CGPoint(x: -0.20, y: 0.09))
            outline.addQuadCurve(to: CGPoint(x: -1.02, y: 0.11), controlPoint: CGPoint(x: -1.02, y: 0.15))
            outline.close()
            let shape = SCNShape(path: outline, extrusionDepth: 0.048)
            shape.chamferRadius = 0.014
            shape.materials = [deck]
            let ski = SCNNode(geometry: shape)
            ski.eulerAngles.x = -.pi / 2
            ski.position.y = -0.08
            node.addChildNode(ski)

            let shell = UIColor(red: 0.08, green: 0.12, blue: 0.22, alpha: 1)
            let cuff = UIColor(red: 0.18, green: 0.24, blue: 0.37, alpha: 1)
            let hardware = UIColor(red: 0.77, green: 0.83, blue: 0.93, alpha: 1)
            box(0.42, 0.055, 0.23, at: SCNVector3(0, -0.035, 0), color: hardware, radius: 0.025)
            box(0.52, 0.19, 0.23, at: SCNVector3(0.07, 0.09, 0), color: shell, radius: 0.073)
            box(0.25, 0.35, 0.24, at: SCNVector3(-0.095, 0.218, 0), color: cuff, radius: 0.045)
            box(0.255, 0.05, 0.247, at: SCNVector3(-0.09, 0.34, 0), color: marker, radius: 0.02)
            box(0.044, 0.028, 0.22, at: SCNVector3(0.08, 0.185, 0), color: hardware, radius: 0.009)
            box(0.044, 0.028, 0.20, at: SCNVector3(0.18, 0.173, 0), color: hardware, radius: 0.009)
            box(0.16, 0.016, 0.12, at: SCNVector3(0.78, -0.048, 0), color: marker, radius: 0.008)
        }

        func update(_ pose: Pose?, colorBy mode: SkiPoseColor) {
            guard let pose, let quaternion = SkiOrientation.quaternion(pose) else {
                node.isHidden = true
                return
            }
            node.isHidden = false
            node.simdOrientation = quaternion
            if let fraction = mode.fraction(pose) {
                let amount = CGFloat(fraction)
                deck.diffuse.contents = UIColor(red: 0.04 + amount * 0.96, green: 0.65 - amount * 0.16,
                                                 blue: 0.67 - amount * 0.50, alpha: 1)
            } else {
                deck.diffuse.contents = UIColor.systemGray
            }
        }

        private func box(_ width: CGFloat, _ height: CGFloat, _ length: CGFloat,
                         at position: SCNVector3, color: UIColor, radius: CGFloat) {
            let box = SCNBox(width: width, height: height, length: length, chamferRadius: radius)
            box.firstMaterial?.diffuse.contents = color
            let detail = SCNNode(geometry: box)
            detail.position = position
            node.addChildNode(detail)
        }
    }
}
