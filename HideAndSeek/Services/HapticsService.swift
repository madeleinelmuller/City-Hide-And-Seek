import UIKit
import CoreHaptics

class HapticsService {
    static let shared = HapticsService()

    private var engine: CHHapticEngine?
    private let supportsHaptics: Bool

    // Cached generators for reuse
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private let notificationGenerator = UINotificationFeedbackGenerator()

    init() {
        supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        setupEngine()
        // Pre-warm all generators
        lightImpact.prepare()
        mediumImpact.prepare()
        notificationGenerator.prepare()
    }

    private func setupEngine() {
        guard supportsHaptics else { return }
        do {
            engine = try CHHapticEngine()
            engine?.resetHandler = { [weak self] in
                try? self?.engine?.start()
            }
            try engine?.start()
        } catch {
            print("Haptics engine error: \(error)")
        }
    }

    func pingTap() {
        lightImpact.impactOccurred()
        lightImpact.prepare()
    }

    func closerPulse() {
        mediumImpact.impactOccurred()
        mediumImpact.prepare()
    }

    func veryClosePulse() {
        heavyImpact.impactOccurred()
        heavyImpact.prepare()
    }

    func gameEnd() {
        notificationGenerator.notificationOccurred(.success)
        notificationGenerator.prepare()
    }

    func playerJoined() {
        notificationGenerator.notificationOccurred(.warning)
        notificationGenerator.prepare()
    }

    func messageReceived() {
        softImpact.impactOccurred()
        softImpact.prepare()
    }

    /// Proximity-scaled haptic. Intensity: 0 = far, 1 = very close.
    func proximityFeedback(intensity: Float) {
        guard supportsHaptics, let engine = engine else {
            if intensity > 0.7 {
                veryClosePulse()
            } else if intensity > 0.3 {
                closerPulse()
            } else {
                pingTap()
            }
            return
        }

        do {
            let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
            let intensityParam = CHHapticEventParameter(
                parameterID: .hapticIntensity,
                value: max(0.1, intensity)
            )
            let event = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [intensityParam, sharpness],
                relativeTime: 0
            )
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: 0)
        } catch {
            print("Haptic playback error: \(error)")
        }
    }
}
