import SwiftUI
import UIKit

extension Session {
    fileprivate var mapPins: [FieldPin] {
        guard let room, let player else { return [] }
        var result: [FieldPin] = []
        if let point {
            result.append(
                FieldPin(
                    id: me, name: player.name, point: point,
                    isMe: true, stale: false, color: player.hue))
        }
        for (id, fix) in radar.allies {
            guard let ally = room.player(id), ally.team == player.team,
                ally.foundAt == nil, now.timeIntervalSince(fix.time) < 60
            else { continue }
            result.append(
                FieldPin(
                    id: id, name: ally.name, point: fix.point, isMe: false,
                    stale: offline || !ally.online || !fix.usable(at: now), color: ally.hue))
        }
        return result
    }
}

struct MapSheet: View {
    let game: Session
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
                if let zone = game.room?.zone {
                    FieldMap(zone: zone, pins: game.mapPins)
                } else {
                    Text("No zone selected")
                }
            }
            .navigationTitle("Play zone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if game.outside { ZoneAlert() }
            }
        }
    }
}

private struct ZoneAlert: View {
    var body: some View {
        Label("Outside the zone · Return when safe", systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline.bold())
            .foregroundStyle(Color.ink)
            .padding(12).framed(14, fill: .tangerine)
            .padding(.horizontal)
    }
}

struct Chase: View {
    let game: Session
    let room: Room
    let player: Player
    let expand: () -> Void
    @State private var target: Player?
    @Environment(\.openURL) private var openURL
    private var hiding: Bool { room.phase(at: game.now) == .hide }
    private var seeking: Bool { player.team == .seeker }
    private var found: Bool { player.foundAt != nil }
    private var remaining: Int {
        let deadline = hiding ? room.searchAt : room.endsAt
        return max(0, Int(ceil(deadline?.timeIntervalSince(game.now) ?? 0)))
    }
    private var nextPing: Int? {
        guard let date = game.radar.pingAt, !game.offline else { return nil }
        let elapsed = game.now.timeIntervalSince(date)
        guard (-5...Double(room.rules.ping + 4)).contains(elapsed) else { return nil }
        return max(0, Int(ceil(Double(room.rules.ping) - elapsed)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                clock
                if found {
                    Text("You were found. Location sharing is off. Follow the rest of the round here.").note()
                } else if !game.practicing {
                    locationStatus
                }
                if let zone = room.zone {
                    FieldMap(zone: zone, pins: game.mapPins)
                        .containerRelativeFrame(.vertical) { height, _ in
                            min(350, max(200, height * 0.43))
                        }
                        .framed()
                        .overlay(alignment: .bottomTrailing) {
                            RoundTool(label: "Full map", icon: "arrow.up.left.and.arrow.down.right", action: expand)
                                .padding(.trailing, 12).padding(.bottom, 36)
                        }
                }
                if hiding {
                    headStart
                } else if found {
                    Text("\(room.hidden.count) still hiding").font(.title2.bold())
                } else {
                    clues
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 28)
            .padding(.top, 8)
        }
        .confirmationDialog(
            "Found \(target?.name ?? "this player")?",
            isPresented: Binding(
                get: { target != nil }, set: { if !$0 { target = nil } }
            ), titleVisibility: .visible, presenting: target
        ) { member in
            Button("Mark \(member.name) found") { game.perform(.catchPlayer(member.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                game.practicing
                    ? "In a real round, confirm only after finding them in person."
                    : "Only confirm after you’ve found them in person. This can’t be undone.")
        }
    }

    private var clock: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Stamp(title: found ? "Found" : player.team.title, color: seeking ? .volt : .mintSky)
                    Text(hiding ? (seeking ? "Wait here" : "Go hide!") : "\(room.hidden.count) still hiding")
                        .font(.headline)
                }
                Spacer()
                Text(String(format: "%02d:%02d", remaining / 60, remaining % 60))
                    .font(.system(size: 49, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .accessibilityLabel("\(remaining / 60) minutes and \(remaining % 60) seconds left")
            }
            let duration =
                hiding
                ? Double(room.rules.headStart)
                : (room.endsAt?.timeIntervalSince(room.searchAt ?? game.now) ?? 1)
            ProgressView(value: min(1, Double(remaining) / max(1, duration)))
                .tint(remaining <= 15 ? Color.warningInk : Color.signal)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var locationStatus: some View {
        if remaining == 0 {
            Text("Waiting for the final result…").note()
        } else if !game.sharing {
            Button {
                game.resumeSharing()
            } label: {
                Label("Resume location sharing", systemImage: "location.fill")
            }.buttonStyle(PlayButtonStyle())
            Text("Your host and teammates will receive your precise location while playing.").note()
        } else if game.outside {
            ZoneAlert()
        } else if game.point == nil {
            Text(game.gps.problem ?? "Finding your position…").note()
            if game.gps.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }
            }
        }
    }

    private var headStart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Head start", systemImage: "hourglass").font(.title2.weight(.black))
            Text(
                seeking
                    ? "Give the hiders time to get away. Start looking when the timer hits zero."
                    : "Pick a safe spot inside the zone. Seekers start looking when the timer hits zero.")
        }
        .foregroundStyle(Color.ink)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .framed(fill: .mintSky)
    }

    private var clues: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(seeking ? "Hiders" : "Seekers").font(.title2.weight(.black))
                Spacer()
                if let nextPing {
                    Label("\(nextPing)s", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.monospacedDigit().bold())
                        .foregroundStyle(Color.signal)
                        .accessibilityLabel("Next clue in \(nextPing) seconds")
                } else {
                    Text("Waiting for clues").note()
                }
            }
            if seeking {
                Text(
                    game.practicing ? "Tap a hider to practice a catch." : "Tap a hider after finding them in person."
                ).note()
            }
            ForEach(room.players.filter { $0.team != player.team }) { member in
                let canCatch = seeking && member.foundAt == nil && remaining > 0
                Button {
                    target = member
                } label: {
                    HStack(spacing: 10) {
                        BadgeFace(player: member)
                        Text(member.name).font(.headline).lineLimit(2)
                        Spacer()
                        Text(clue(member)).font(.headline.monospacedDigit())
                            .foregroundStyle(Color.signal)
                        if canCatch { Image(systemName: "chevron.right").font(.caption.bold()) }
                    }
                    .padding(12)
                    .framed(16)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chase.player.\(member.id)")
                .disabled(!canCatch)
            }
        }
    }

    private func clue(_ member: Player) -> String {
        if member.foundAt != nil { return "Found" }
        if !member.online { return "Offline" }
        guard nextPing != nil, let value = game.radar.ranges[member.id] else { return "—" }
        return "≈ \(value) m"
    }
}

struct Scoreboard: View {
    let game: Session
    let room: Room
    let leave: () -> Void
    @State private var rematch = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 12) {
                    Image(systemName: room.outcome == .escaped ? "eye.slash.fill" : "trophy.fill")
                        .font(.system(size: 60, weight: .heavy))
                    Text(room.outcome?.title ?? "Finished")
                        .font(.system(.largeTitle, design: .rounded, weight: .black))
                        .multilineTextAlignment(.center)
                    Text(
                        "\(room.standings.filter { $0.foundAt != nil }.count) found · \(room.standings.filter { $0.team == .hider && $0.foundAt == nil }.count) hidden"
                    )
                    .font(.headline)
                }
                .foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity)
                .padding(24)
                .framed(fill: room.outcome == .escaped ? .mintSky : .volt)
                ForEach(room.standings) { member in
                    HStack {
                        BadgeFace(player: member)
                        Text(member.name).font(.headline)
                        Spacer()
                        Text(summary(member)).note()
                    }
                }
                if game.isHost {
                    if game.awaitingResult > 0 {
                        Text(
                            "Waiting for \(game.awaitingResult) to receive the result. Keep this room open for them to reconnect."
                        ).note()
                    }
                    Button {
                        if game.awaitingResult > 0 { rematch = true } else { game.perform(.rematch) }
                    } label: {
                        Label("Swap teams & play again", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(PlayButtonStyle())
                    .accessibilityIdentifier("results.rematch")
                } else {
                    Text("The host can start a rematch.").note()
                }
                Button("Leave room", action: leave).buttonStyle(PlayButtonStyle(kind: .white))
            }
            .padding(20)
        }
        .confirmationDialog(
            "Some players haven’t received the result.", isPresented: $rematch, titleVisibility: .visible
        ) {
            Button("Start rematch anyway") { game.perform(.rematch) }
        }
    }

    private func summary(_ player: Player) -> String {
        if player.team == .seeker {
            return "\(room.standings.filter { $0.foundBy == player.id }.count) caught"
        }
        if let id = player.foundBy {
            return "Found by \(room.standings.first(where: { $0.id == id })?.name ?? "a seeker")"
        }
        return "Hidden"
    }
}
