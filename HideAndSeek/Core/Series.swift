import Foundation

struct SeriesScore: Codable, Equatable, Sendable {
    var wins = 0
    var rounds = 0
    var finds = 0
    var escapes = 0

    fileprivate func valid(before round: Int) -> Bool {
        // A player can't make a find in a round in which they escaped.
        (0..<round).contains(rounds) && (0...rounds).contains(wins)
            && (0...wins).contains(escapes) && (0...(7 * (rounds - escapes))).contains(finds)
    }
}

struct SeriesStanding: Identifiable, Equatable, Sendable {
    let player: Player
    let score: SeriesScore
    let rank: Int

    var id: String { player.id }
}

extension Outcome {
    var winningTeam: Team? {
        switch self {
        case .caught: .seeker
        case .escaped: .hider
        case .stopped, .incomplete: nil
        }
    }
}

extension Room {
    /// Everyone who played this round. Players who left before the finish
    /// contribute to the recap, but they don't get wins or escapes.
    var roundRoster: [Player] {
        (outcome == nil ? players : standings) + (earlyExits ?? [])
    }

    /// Catches stay in time order, followed by hiders still in play at the finish.
    /// A player who left before being found cannot be listed as an escapee.
    var hiderResults: [Player] {
        guard outcome != nil else { return [] }
        let found = roundRoster.filter { $0.foundAt != nil }.sorted {
            ($0.foundAt ?? .distantFuture) < ($1.foundAt ?? .distantFuture)
        }
        return found + standings.filter { $0.team == .hider && $0.foundAt == nil }
    }

    func searchSeconds(until date: Date?) -> Int {
        guard let start = searchAt, let date else { return 0 }
        return Int(min(7200, max(0, date.timeIntervalSince(start))))
    }

    func finds(by id: String) -> [Player] {
        roundRoster.filter { $0.foundBy == id }
    }

    /// Standings are a pure function of the snapshot. Replaying an end packet,
    /// restoring a save or electing a new host cannot award a second win.
    var series: [SeriesStanding] {
        let finishers = outcome == nil ? players : standings
        let rows = finishers.map { player in
            var score = player.previousScore ?? SeriesScore()
            if let winner = outcome?.winningTeam {
                score.rounds += 1
                if player.team == winner { score.wins += 1 }
                if player.team == .seeker {
                    score.finds += finds(by: player.id).count
                } else if winner == .hider && player.foundAt == nil {
                    score.escapes += 1
                }
            }
            return (player: player, score: score)
        }.sorted { $0.score.wins > $1.score.wins }

        // Tied players share a place. The stable sort preserves their seat order.
        return rows.map { row in
            let ahead = rows.prefix { $0.score.wins > row.score.wins }
            return SeriesStanding(player: row.player, score: row.score, rank: ahead.count + 1)
        }
    }

    /// Validate the extra score and attribution data before using a snapshot
    /// for ranking, time displays or a rematch.
    var validSeries: Bool {
        guard (1...1_000_000).contains(round), (1...8).contains(players.count),
            standings.count <= 8, standings.isEmpty == (outcome == nil), (earlyExits?.count ?? 0) < 8
        else { return false }

        let roster = roundRoster
        guard roster.count <= 8, Set(roster.map(\.id)).count == roster.count,
            Set(roster.map { $0.name.lowercased() }).count == roster.count,
            roster.allSatisfy({ $0.previousScore?.valid(before: round) ?? true }),
            roster.reduce(0, { $0 + ($1.previousScore?.wins ?? 0) }) <= 7 * (round - 1),
            roster.reduce(0, { $0 + ($1.previousScore?.finds ?? 0) + ($1.previousScore?.escapes ?? 0) })
                <= 7 * (round - 1),
            (earlyExits ?? []).allSatisfy({
                !$0.id.isEmpty && $0.id.utf8.count <= 80
                    && !$0.name.isEmpty && $0.name.utf8.count <= 96 && $0.name == Player.clean($0.name)
            })
        else { return false }

        // Once the result is frozen, only presence, readiness and chat
        // permission can change for a remaining player.
        if outcome != nil {
            for player in players {
                guard let final = standings.first(where: { $0.id == player.id }),
                    final.name == player.name, final.team == player.team,
                    final.previousScore == player.previousScore,
                    final.foundBy == player.foundBy, final.foundAt == player.foundAt
                else { return false }
            }
        }
        guard let start = searchAt else {
            return endsAt == nil && outcome == nil && earlyExits == nil
                && roster.allSatisfy { $0.foundAt == nil && $0.foundBy == nil }
        }
        guard let end = endsAt else { return false }
        if earlyExits != nil {
            guard roster.contains(where: { $0.team == .seeker }), roster.contains(where: { $0.team == .hider })
            else { return false }
        } else if roster.contains(where: { $0.previousScore != nil }) {
            return false
        }
        // Legacy snapshots may omit seekers who left after recording a find.
        var missingSeekers: Set<String> = []
        for member in roster {
            guard let found = member.foundAt else {
                if member.foundBy != nil { return false }
                continue
            }
            guard member.team == .hider, let finder = member.foundBy,
                !finder.isEmpty, finder.utf8.count <= 80, found >= start, found <= end,
                found < end || (outcome != nil && outcome != .escaped)
            else { return false }
            if let seeker = roster.first(where: { $0.id == finder }) {
                guard seeker.team == .seeker else { return false }
            } else {
                missingSeekers.insert(finder)
            }
        }
        guard missingSeekers.isEmpty || (earlyExits == nil && missingSeekers.count + roster.count <= 8)
        else { return false }

        guard let outcome else { return true }
        let hasSeeker = standings.contains { $0.team == .seeker }
        let stillHiding = standings.contains { $0.team == .hider && $0.foundAt == nil }
        switch outcome {
        case .caught:
            return hasSeeker && !stillHiding && standings.contains { $0.foundAt == end }
        case .escaped:
            return hasSeeker && stillHiding && end > start
        case .stopped:
            return hasSeeker && stillHiding
        case .incomplete:
            return !hasSeeker || !stillHiding
        }
    }
}
