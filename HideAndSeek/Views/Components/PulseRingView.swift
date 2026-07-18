import SwiftUI

struct PulseRingView: View {
    let bpm: Double
    let opacity: Double
    let isActive: Bool

    @State private var scale: CGFloat = 1.0
    @State private var ringOpacity: Double = 0.0

    private var beatDuration: Double {
        guard bpm > 0 else { return 4.0 }
        return 60.0 / bpm
    }

    var body: some View {
        ZStack {
            // Outer glow ring
            Circle()
                .fill(
                    RadialGradient(
                        gradient: Gradient(colors: [
                            Color.red.opacity(ringOpacity * 0.6),
                            Color.red.opacity(ringOpacity * 0.3),
                            Color.red.opacity(0)
                        ]),
                        center: .center,
                        startRadius: 20,
                        endRadius: 60
                    )
                )
                .scaleEffect(scale * 1.2)

            // Inner pulse ring
            Circle()
                .fill(
                    RadialGradient(
                        gradient: Gradient(colors: [
                            Color.red.opacity(ringOpacity * 0.8),
                            Color.red.opacity(ringOpacity * 0.4),
                            Color.clear
                        ]),
                        center: .center,
                        startRadius: 10,
                        endRadius: 45
                    )
                )
                .scaleEffect(scale)

            // Core glow
            Circle()
                .fill(Color.red.opacity(ringOpacity * 0.3))
                .scaleEffect(scale * 0.8)
                .blur(radius: 8)
        }
        .onChange(of: isActive) { _, newValue in
            if newValue {
                startPulsing()
            } else {
                stopPulsing()
            }
        }
        .onChange(of: bpm) { _, _ in
            if isActive {
                startPulsing()
            }
        }
        .onChange(of: opacity) { _, _ in
            if isActive {
                startPulsing()
            }
        }
        .onAppear {
            if isActive {
                startPulsing()
            }
        }
    }

    private func startPulsing() {
        // Reset
        scale = 1.0
        ringOpacity = opacity * 0.3

        withAnimation(
            .easeInOut(duration: beatDuration / 2)
            .repeatForever(autoreverses: true)
        ) {
            scale = 1.15
            ringOpacity = opacity
        }
    }

    private func stopPulsing() {
        withAnimation(.easeOut(duration: 0.5)) {
            scale = 1.0
            ringOpacity = 0.0
        }
    }
}

#Preview {
    VStack(spacing: 40) {
        PulseRingView(bpm: 30, opacity: 0.3, isActive: true)
            .frame(width: 100, height: 100)

        PulseRingView(bpm: 120, opacity: 0.7, isActive: true)
            .frame(width: 100, height: 100)

        PulseRingView(bpm: 200, opacity: 1.0, isActive: true)
            .frame(width: 100, height: 100)
    }
    .padding()
}
