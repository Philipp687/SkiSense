import SwiftUI
import UIKit

enum SkiTheme {
    static let navy = Color(red: 0.035, green: 0.079, blue: 0.151)
    static let ice = Color(red: 0.37, green: 0.98, blue: 0.87)
    static let canvas = adaptive(0xEEF4F9, 0x091220)
    static let surface = adaptive(0xFFFFFF, 0x121F32)
    static let inset = adaptive(0xEAF1F8, 0x1C2C42)
    static let border = adaptive(0xD5DFEA, 0x30435B)
    static let ink = adaptive(0x10233B, 0xEFF7FF)
    static let muted = adaptive(0x435A72, 0xADC0D5)
    static let accent = adaptive(0x00675E, 0x60F4D9)
    static let right = adaptive(0x234DB0, 0xA9BEFF)
    static let warning = adaptive(0x8B3E08, 0xFFBF89)
    static let stop = adaptive(0xA92740, 0xFF8F9D)

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }

    static func number(_ value: Double, digits: Int = 1) -> String {
        guard value.isFinite else { return "—" }
        return value.formatted(.number.precision(.fractionLength(digits)))
    }

    static func quantity(_ value: Double, unit: String, digits: Int = 1) -> String {
        guard value.isFinite else { return "—" }
        return "\(number(value, digits: digits))\(unit)"
    }

    static func duration(_ time: Double) -> String {
        guard time.isFinite, time >= 0, let seconds = Int(exactly: time.rounded(.down)) else { return "—" }
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct SkiPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .background(SkiTheme.canvas.ignoresSafeArea())
        .foregroundStyle(SkiTheme.ink)
    }
}

struct SkiCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SkiTheme.surface, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(SkiTheme.border)
                .allowsHitTesting(false)
        }
    }
}

struct SkiHeading: View {
    let title: String
    var description: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if let description {
                Text(description).font(.subheadline).foregroundStyle(SkiTheme.muted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SkiTag: View {
    let label: String
    let icon: String
    var tint = SkiTheme.accent

    var body: some View {
        Label(label, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(0.10), in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct RunSourceTag: View {
    let demo: Bool

    var body: some View {
        SkiTag(label: demo ? "Simulated" : "Measured input",
               icon: demo ? "waveform.path" : "sensor.tag",
               tint: demo ? SkiTheme.warning : SkiTheme.accent)
    }
}

struct SkiMetric: View {
    let title: String
    let value: String
    var detail: String? = nil
    var tint = SkiTheme.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(SkiTheme.muted)
            Text(value)
                .font(.title2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(SkiTheme.muted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct SkiMetricGrid<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(typeSize.isAccessibilitySize ? .flexible(minimum: 0) : .adaptive(minimum: 127),
                                    spacing: 12)],
                  alignment: .leading, spacing: 16) {
            content
        }
    }
}

struct SkiEmpty: View {
    let title: String
    let detail: String
    let icon: String

    var body: some View {
        SkiCard {
            Image(systemName: icon)
                .font(.title2.weight(.semibold))
                .foregroundStyle(SkiTheme.accent)
                .accessibilityHidden(true)
            SkiHeading(title: title, description: detail)
        }
    }
}

struct SkiActionStyle: ButtonStyle {
    enum Kind { case primary, secondary, stop }
    var kind: Kind = .primary
    @Environment(\.isEnabled) private var enabled

    private var background: Color {
        switch kind {
        case .primary: return SkiTheme.accent
        case .secondary: return SkiTheme.inset
        case .stop: return SkiTheme.stop
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(kind == .secondary ? SkiTheme.ink : contrast)
            .background(background, in: RoundedRectangle(cornerRadius: 14))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }

    @Environment(\.colorScheme) private var colorScheme
    private var contrast: Color { colorScheme == .dark ? SkiTheme.navy : .white }
}

extension SkiSide {
    var displayName: String {
        switch self {
        case .unassigned: return "Unassigned"
        case .left: return "Left"
        case .right: return "Right"
        }
    }

    var displayColor: Color {
        switch self {
        case .unassigned: return SkiTheme.muted
        case .left: return SkiTheme.accent
        case .right: return SkiTheme.right
        }
    }
}
