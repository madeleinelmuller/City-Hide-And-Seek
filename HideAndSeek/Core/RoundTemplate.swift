/// Presets expand to ordinary room rules. No extra state is sent to other players.
enum RoundTemplate: String, CaseIterable, Sendable {
    case sprint, classic, expedition

    var rules: Rules {
        switch self {
        case .sprint: return Rules(minutes: 1, headStart: 10, ping: 5)
        case .classic: return Rules()
        case .expedition: return Rules(minutes: 30, headStart: 180, ping: 45)
        }
    }
}

extension Rules {
    var template: RoundTemplate? { RoundTemplate.allCases.first { $0.rules == self } }

    /// Scheduled duration from the host starting the round, before any extensions.
    var totalSeconds: Int { headStart + minutes * 60 }
}
