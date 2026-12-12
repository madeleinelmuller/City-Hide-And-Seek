import AVFAudio
import Foundation

/// Short, synthesized notes. The ambient category respects the silent switch
/// and allows other audio to keep playing.
@MainActor
final class Chime {
    enum Cue {
        case start, finish, ping, message
        var notes: [Double] {
            switch self {
            case .start: [392, 523, 784]
            case .finish: [659, 784, 1047, 784]
            case .ping: [988]
            case .message: [523, 659]
            }
        }
    }

    private var player: AVAudioPlayer?

    func play(_ cue: Cue) {
        let audio = AVAudioSession.sharedInstance()
        if audio.category != .ambient { try? audio.setCategory(.ambient) }
        player = try? AVAudioPlayer(data: Self.wave(cue.notes))
        player?.play()
    }

    private static func wave(_ notes: [Double]) -> Data {
        let rate = 24000
        let count = rate / 8
        let bytes = count * notes.count * 2
        var buffer = Data()
        func word<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { buffer.append(contentsOf: $0) }
        }
        buffer.append(contentsOf: "RIFF".utf8)
        word(UInt32(bytes + 36))
        buffer.append(contentsOf: "WAVEfmt ".utf8)
        word(UInt32(16))
        word(UInt16(1))
        word(UInt16(1))
        word(UInt32(rate))
        word(UInt32(rate * 2))
        word(UInt16(2))
        word(UInt16(16))
        buffer.append(contentsOf: "data".utf8)
        word(UInt32(bytes))
        for note in notes {
            for i in 0..<count {
                let phase = Double(i) / Double(count)
                let envelope = min(phase * 22, 1) * pow(1 - phase, 2)
                word(Int16(5000 * envelope * sin(2 * Double.pi * note * Double(i) / Double(rate))))
            }
        }
        return buffer
    }
}
