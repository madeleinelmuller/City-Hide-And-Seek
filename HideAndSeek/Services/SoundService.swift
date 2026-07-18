import AVFoundation
import UIKit

class SoundService {
    static let shared = SoundService()

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let sampleRate: Double = 44100
    private lazy var format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
    private let soundsEnabledKey = "com.hideandseek.soundsEnabled"
    var soundsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(soundsEnabled, forKey: soundsEnabledKey)
        }
    }

    init() {
        self.soundsEnabled = UserDefaults.standard.object(forKey: soundsEnabledKey) as? Bool ?? true
        setupAudioSession()
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)
    }

    private func setupAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Audio session error: \(error)")
        }
    }

    private func ensureEngineRunning() {
        guard !engine.isRunning else { return }
        do {
            try engine.start()
        } catch {
            print("Audio engine start error: \(error)")
        }
    }

    func playPingTick() {
        playSineWave(frequency: 800, duration: 0.15, volume: 0.15)
    }

    func playJoinChime() {
        let frequencies: [Double] = [523.25, 659.25, 783.99]
        for (index, freq) in frequencies.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.12) {
                self.playSineWave(frequency: freq, duration: 0.2, volume: 0.12)
            }
        }
    }

    func playGameStart() {
        playSineWave(frequency: 440, duration: 0.4, volume: 0.15)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.playSineWave(frequency: 660, duration: 0.3, volume: 0.18)
        }
    }

    func playGameEnd() {
        playSineWave(frequency: 1046.5, duration: 0.5, volume: 0.2)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.playSineWave(frequency: 1318.5, duration: 0.6, volume: 0.15)
        }
    }

    func playMessagePing() {
        playSineWave(frequency: 1200, duration: 0.1, volume: 0.08)
    }

    private func playSineWave(frequency: Double, duration: Double, volume: Float) {
        guard soundsEnabled else { return }

        guard let format else { return }
        let frameCount = Int(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else { return }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        guard let data = buffer.floatChannelData?.pointee else { return }
        let attackSamples = Int(sampleRate * 0.01)
        let releaseSamples = Int(sampleRate * 0.05)
        for i in 0..<frameCount {
            let t = Double(i) / sampleRate
            let envelope: Float
            if i < attackSamples {
                envelope = Float(i) / Float(attackSamples)
            } else if i > frameCount - releaseSamples {
                envelope = Float(frameCount - i) / Float(releaseSamples)
            } else {
                envelope = 1.0
            }
            data[i] = Float(sin(2.0 * .pi * frequency * t)) * volume * envelope
        }

        ensureEngineRunning()
        playerNode.scheduleBuffer(buffer, completionHandler: nil)
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }
}
