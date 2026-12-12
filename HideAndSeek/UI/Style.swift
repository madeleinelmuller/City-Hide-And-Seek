import SwiftUI
import UIKit

extension Color {
    static let ink = Color(red: 0.052, green: 0.121, blue: 0.21)
    static let volt = Color(red: 0.87, green: 1, blue: 0.04)
    static let tangerine = Color(red: 1, green: 0.37, blue: 0.1)
    static let mintSky = Color(red: 0.55, green: 0.92, blue: 0.81)
    static let paper = adaptive(0xFFF9E9, 0x0B1724)
    static let panel = adaptive(0xFFFFFF, 0x192B3C)
    static let typeInk = adaptive(0x0D1F36, 0xFFF9E9)
    static let signal = adaptive(0x006653, 0x8CEBCF)
    static let warningInk = adaptive(0xAD340D, 0xFFAB79)

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(
            uiColor: UIColor { traits in
                let rgb = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat(rgb >> 16) / 255,
                    green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
            })
    }
}

extension Player {
    var hue: Color {
        let palette: [Color] = [
            .volt, .mintSky, .tangerine, Color(red: 1, green: 0.72, blue: 0.84),
            Color(red: 0.68, green: 0.77, blue: 1), .yellow,
        ]
        return palette[id.utf8.reduce(0) { ($0 + Int($1)) % palette.count }]
    }

    var symbol: String { team == .seeker ? "eye.fill" : "eye.slash.fill" }
}

struct BadgeFace: View {
    let player: Player
    var size: CGFloat = 40
    var body: some View {
        Text(String(player.name.prefix(1)).uppercased())
            .font(.system(size: size * 0.5, weight: .black, design: .rounded))
            .foregroundStyle(Color.ink)
            .frame(width: size, height: size)
            .background(player.hue, in: Circle())
            .overlay { Circle().strokeBorder(Color.ink, lineWidth: 2) }
            .accessibilityHidden(true)
    }
}

struct PlayButtonStyle: ButtonStyle {
    enum Kind { case lime, navy, white }
    var kind = Kind.lime
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let pressed = configuration.isPressed && !reduceMotion
        configuration.label
            .font(.system(.title3, design: .rounded, weight: .black))
            .foregroundStyle(kind == .navy ? Color.white : Color.ink)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(kind == .lime ? Color.volt : (kind == .navy ? Color.ink : .white), in: shape)
            .overlay { shape.strokeBorder(kind == .navy ? Color.typeInk : .ink, lineWidth: 2.5) }
            .background { shape.fill(Color.typeInk).offset(y: pressed ? 0 : 4) }
            .contentShape(shape)
            .offset(y: pressed ? 4 : 0)
            .opacity(enabled ? 1 : 0.48)
            .animation(.easeOut(duration: 0.09), value: pressed)
    }
}

struct Headline: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(.largeTitle, design: .rounded, weight: .black))
            .tracking(-0.9)
            .foregroundStyle(Color.typeInk)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Stamp: View {
    let title: String
    var color = Color.volt

    var body: some View {
        Text(title.uppercased())
            .font(.system(.caption, design: .rounded, weight: .black))
            .tracking(0.8)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .foregroundStyle(Color.ink)
            .background(color, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.ink, lineWidth: 1.8) }
    }
}

struct RoundTool: View {
    let label: String
    let icon: String
    var fill = Color.panel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color.typeInk)
                .frame(width: 44, height: 44)
                .background(fill, in: Circle())
                .overlay { Circle().strokeBorder(Color.typeInk, lineWidth: 2) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension View {
    func framed(_ radius: CGFloat = 22, fill: Color = .panel) -> some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(fill, in: outline)
            .clipShape(outline)
            .overlay { outline.strokeBorder(Color.typeInk, lineWidth: 2) }
    }

    func note() -> some View {
        font(.system(.footnote, design: .rounded, weight: .medium))
            .foregroundStyle(Color.typeInk.opacity(0.78))
            .fixedSize(horizontal: false, vertical: true)
    }
}
