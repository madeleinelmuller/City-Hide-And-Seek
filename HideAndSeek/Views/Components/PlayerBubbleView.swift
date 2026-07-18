import SwiftUI

struct PlayerBubbleView: View {
  let player: Player
  let isTarget: Bool
  let proximityTint: Color?
  let proximityIntensity: Double
  let size: CGFloat
  let showName: Bool

  init(
    player: Player,
    isTarget: Bool = false,
    proximityTint: Color? = nil,
    proximityIntensity: Double = 0,
    size: CGFloat = 90,
    showName: Bool = true
  ) {
    self.player = player
    self.isTarget = isTarget
    self.proximityTint = proximityTint
    self.proximityIntensity = proximityIntensity
    self.size = size
    self.showName = showName
  }

  var body: some View {
    VStack(spacing: 4) {
      ZStack {
        // Proximity tint halo — a soft static ring whose color
        // encodes distance (cool = far, hot = close). Calmer and
        // prettier than a strobing pulse.
        if isTarget, let tint = proximityTint {
          Circle()
            .fill(tint.opacity(proximityIntensity * 0.35))
            .frame(width: size * 1.4, height: size * 1.4)
            .blur(radius: 10)
          Circle()
            .stroke(tint.opacity(proximityIntensity), lineWidth: 3)
            .frame(width: size * 1.1, height: size * 1.1)
            .animation(.easeInOut(duration: 0.6), value: proximityIntensity)
            .animation(.easeInOut(duration: 0.6), value: tint)
        }

        // Liquid glass outer circle
        Circle()
          .fill(.clear)
          .frame(width: size, height: size)
          .glassEffect(.regular, in: .circle)

        // Avatar circle
        Circle()
          .fill(avatarGradient)
          .frame(width: size * 0.7, height: size * 0.7)
          .overlay(
            Text(String(player.name.prefix(1)))
              .font(.system(size: size * 0.3, weight: .semibold, design: .rounded))
              .foregroundStyle(.white)
          )
          .shadow(color: avatarColor.opacity(0.3), radius: 4, y: 2)

        // Role indicator
        if player.role == .seeker {
          Image(systemName: "eye.fill")
            .font(.system(size: size * 0.13))
            .foregroundStyle(.white)
            .padding(4)
            .background(
              Circle()
                .fill(.blue)
                .shadow(color: .blue.opacity(0.4), radius: 3)
            )
            .offset(x: size * 0.32, y: -size * 0.32)
        }

        // Found overlay
        if player.isFound {
          Circle()
            .fill(.black.opacity(0.4))
            .frame(width: size, height: size)
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: size * 0.35))
            .foregroundStyle(.green)
        }
      }
      .frame(width: size * 1.4, height: size * 1.4)

      if showName {
        Text(player.name)
          .font(.system(size: 11, weight: .medium, design: .rounded))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
  }

  private var avatarColor: Color {
    let colors: [Color] = [
      .blue, .purple, .pink, .orange, .teal,
      .indigo, .mint, .cyan, .brown, .green,
    ]
    var uuid = player.id.uuid
    let stableHash = withUnsafeBytes(of: &uuid) { bytes in
      bytes.reduce(UInt64(14_695_981_039_346_656_037)) { hash, byte in
        (hash ^ UInt64(byte)) &* 1_099_511_628_211
      }
    }
    let index = Int(stableHash % UInt64(colors.count))
    return colors[index]
  }

  private var avatarGradient: LinearGradient {
    LinearGradient(
      colors: [avatarColor, avatarColor.opacity(0.7)],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
  }
}

#Preview {
  HStack(spacing: 20) {
    PlayerBubbleView(
      player: Player(name: "Emma", role: .hider),
      isTarget: true,
      proximityTint: .red,
      proximityIntensity: 0.85
    )
    PlayerBubbleView(
      player: Player(name: "Liam", role: .seeker),
      isTarget: false
    )
    PlayerBubbleView(
      player: Player(name: "Sophia", role: .hider, isFound: true),
      isTarget: true,
      proximityTint: .blue,
      proximityIntensity: 0.4
    )
  }
  .padding()
  .background(Color(.systemGroupedBackground))
}
