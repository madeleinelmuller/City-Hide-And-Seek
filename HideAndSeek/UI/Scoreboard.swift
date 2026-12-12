import SwiftUI

struct Scoreboard: View {
    let game: Session
    let room: Room
    let leave: () -> Void

    @State private var confirmRematch = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 46

    private var pinRematch: Bool {
        game.isHost && !typeSize.isAccessibilitySize && height != .compact
    }

    private var winner: Team? { room.outcome?.winningTeam }

    private var tint: Color {
        switch winner {
        case .seeker: .volt
        case .hider: .mintSky
        case nil: .white
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                banner
                if !room.hiderResults.isEmpty { recap }
                if room.series.contains(where: { $0.score.rounds > 0 }) {
                    leaderboard
                }
                if game.isHost {
                    if !pinRematch { rematch }
                } else {
                    Text("The host can swap teams and start another round.").note()
                }
                Button(game.practicing ? "Exit practice" : "Leave room", action: leave)
                    .buttonStyle(PlayButtonStyle(kind: .white))
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 22)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinRematch {
                rematch
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Color.paper)
            }
        }
        .confirmationDialog(
            "Some players haven’t received the result.", isPresented: $confirmRematch, titleVisibility: .visible
        ) {
            Button("Start rematch anyway") { game.perform(.rematch) }
            Button("Wait", role: .cancel) {}
        }
    }

    private var rematch: some View {
        VStack(spacing: 8) {
            if game.awaitingResult > 0 {
                Text(
                    "Waiting for \(game.awaitingResult) to receive the result. Keep the room open while they reconnect."
                )
                .note()
            }
            Button {
                if game.awaitingResult > 0 { confirmRematch = true } else { game.perform(.rematch) }
            } label: {
                Label("Swap teams & play again", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(PlayButtonStyle())
            .accessibilityIdentifier("results.rematch")
        }
        .multilineTextAlignment(.center)
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                row {
                    Label("ROUND \(room.round)", systemImage: winner == nil ? "flag.fill" : "trophy.fill")
                        .font(.system(.subheadline, design: .rounded, weight: .black))
                        .tracking(0.8)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(tint)
                        .background(Color.ink, in: Capsule())
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    HStack(spacing: 5) {
                        Text("Search")
                        clock(room.endsAt)
                    }
                    .font(.headline)
                    .accessibilityElement(children: .combine)
                }
                Text(room.outcome?.title ?? "Round ended")
                    .font(.system(size: titleSize, weight: .black, design: .rounded))
                    .minimumScaleFactor(0.75)
                    .tracking(-1.2)
                    .accessibilityAddTraits(.isHeader)
                Text(summary)
                    .font(.system(.headline, design: .rounded, weight: .bold))
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            FinishLine().fill(Color.ink).frame(height: 20).accessibilityHidden(true)
        }
        .foregroundStyle(Color.ink)
        .framed(fill: tint)
        .background { RoundedRectangle(cornerRadius: 22).fill(Color.typeInk).offset(y: 4) }
    }

    private var summary: String {
        let found = room.hiderResults.filter { $0.foundAt != nil }.count
        switch room.outcome {
        case .caught: return found == 1 ? "1 hider found" : "\(found) hiders found"
        case .escaped: return "\(room.hiderResults.count - found) escaped · \(found) found"
        case .stopped: return "The host ended this round. No score."
        case .incomplete, nil: return "Too few players to finish. No score."
        }
    }

    private var recap: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Search recap")
            ForEach(room.hiderResults) { hider in
                row {
                    clock(hider.foundAt ?? room.endsAt)
                        .font(.system(.subheadline, design: .rounded, weight: .black))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(Color.ink)
                        .background(hider.foundAt == nil ? Color.mintSky : .volt, in: Capsule())
                    Text(verbatim: result(for: hider)).font(.headline)
                }
                .accessibilityElement(children: .combine)
            }
            if let exits = room.earlyExits, !exits.isEmpty {
                Text("Players who left before the finish don’t score.").note()
            }
        }
    }

    private func result(for hider: Player) -> String {
        if let finder = hider.foundBy {
            guard let seeker = room.roundRoster.first(where: { $0.id == finder }) else {
                return "A seeker found \(hider.name)"
            }
            return "\(seeker.name) found \(hider.name)"
        }
        return winner == .hider ? "\(hider.name) escaped" : "\(hider.name) stayed hidden"
    }

    private var leaderboard: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Room standings")
            VStack(spacing: 0) {
                let scores = room.series
                ForEach(scores) { standing in
                    if standing.id != scores.first?.id { Divider() }
                    scoreLine(standing)
                }
            }
            .framed()
            Text("Everyone on the winning team gets a win. Ties share a place. Finds and escapes are individual.")
                .note()
        }
    }

    private func scoreLine(_ standing: SeriesStanding) -> some View {
        let player = standing.player
        let score = standing.score
        let showYou = player.id == game.me && player.name.lowercased() != "you"
        let rounds = score.rounds == 1 ? "1 round" : "\(score.rounds) rounds"
        let finds = score.finds == 1 ? "1 find" : "\(score.finds) finds"
        let escapes = score.escapes == 1 ? "1 escape" : "\(score.escapes) escapes"
        return row {
            Text("#\(standing.rank)")
                .font(.system(.headline, design: .rounded, weight: .black))
                .padding(8)
                .foregroundStyle(standing.rank == 1 ? Color.ink : .typeInk)
                .background(standing.rank == 1 ? Color.volt : .paper, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Place \(standing.rank)")
            VStack(alignment: .leading, spacing: 4) {
                row {
                    Text(verbatim: showYou ? "\(player.name) (you)" : player.name)
                        .font(.headline)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Text(score.wins == 1 ? "1 win" : "\(score.wins) wins")
                        .font(.system(.headline, design: .rounded, weight: .black))
                        .foregroundStyle(Color.signal)
                        .layoutPriority(1)
                }
                Text("\(rounds) · \(finds) · \(escapes)").note()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .accessibilityElement(children: .combine)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(.title2, design: .rounded, weight: .black))
            .accessibilityAddTraits(.isHeader)
    }

    private func clock(_ date: Date?) -> some View {
        let seconds = room.searchSeconds(until: date)
        return Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60))
            .monospacedDigit()
            .accessibilityLabel("\(seconds / 60) minutes, \(seconds % 60) seconds")
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout { content() }
    }
}

/// A two-row checkered stripe that fills the available width at any text size.
private struct FinishLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let side = rect.height / 2
        guard side > 0 else { return path }
        for x in stride(from: rect.minX, to: rect.maxX, by: 2 * side) {
            path.addRect(CGRect(x: x, y: rect.minY, width: side, height: side))
            path.addRect(CGRect(x: x + side, y: rect.midY, width: side, height: side))
        }
        return path
    }
}
