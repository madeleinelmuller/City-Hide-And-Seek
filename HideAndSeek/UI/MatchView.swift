import SwiftUI
import UIKit

struct MatchView: View {
    let game: Session
    let room: Room
    let player: Player
    private enum Sheet: String, Identifiable {
        case chat, controls, invite, zone, rules, map
        var id: String { rawValue }
    }
    @State private var sheet: Sheet?
    @State private var seen: UUID?
    @State private var confirmLeave = false

    private var latest: UUID? {
        room.posts.last { $0.sender != player.id && !game.blocked.contains($0.sender) }?.id
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(.horizontal, 18).padding(.vertical, 8)
            if game.offline {
                Label("Reconnecting · Last known state", systemImage: "wifi.slash")
                    .font(.footnote.bold()).foregroundStyle(Color.warningInk).padding(6)
            }
            if !game.offline && room.active && room.players.contains(where: { !$0.online }) {
                Label("Some players are offline", systemImage: "person.crop.circle.badge.clock")
                    .font(.footnote.bold()).foregroundStyle(Color.warningInk).padding(6)
            }
            switch room.phase(at: game.now) {
            case .lobby:
                Lobby(
                    game: game, room: room, player: player, invite: { sheet = .invite },
                    zone: { sheet = game.isHost && !game.practicing ? .zone : .map },
                    rules: { sheet = .rules })
            case .hide, .seek:
                Chase(game: game, room: room, player: player) { sheet = .map }
            case .finished:
                Scoreboard(game: game, room: room) { confirmLeave = true }
            }
        }
        .sensoryFeedback(.success, trigger: room.outcome)
        .sensoryFeedback(.impact(weight: .medium), trigger: room.hidden.count)
        .sheet(item: $sheet, onDismiss: { game.editorClosed() }) { selected in
            switch selected {
            case .chat:
                RoomChat(game: game)
                    .onAppear { seen = latest }
                    .onChange(of: latest) { seen = latest }
            case .controls: Controls(game: game)
            case .invite: InviteSheet(code: room.code)
            case .zone:
                ZoneEditor(gps: game.gps, existing: room.zone) { game.perform(.zone($0)) }
            case .rules: RuleBook(game: game, draft: room.rules)
            case .map: MapSheet(game: game)
            }
        }
        .onChange(of: room.active) {
            if sheet != .chat { sheet = nil }
        }
        .confirmationDialog("Leave this room?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave room", role: .destructive) { game.leave() }
        } message: {
            Text(
                game.awaitingResult > 0
                    ? "Some players haven’t received the result yet. Leaving now could prevent them from catching up."
                    : "This clears the room on this iPhone.")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if game.practicing {
                Stamp(title: "Practice", color: .mintSky)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("ROUND \(room.round)").font(.caption2.weight(.black)).tracking(1)
                    Text(verbatim: room.code).font(.system(.headline, design: .monospaced, weight: .bold))
                }
                .accessibilityElement(children: .combine)
            }
            Spacer()
            RoundTool(label: "Room chat", icon: "bubble.left.fill") { sheet = .chat }
                .overlay(alignment: .topTrailing) {
                    if seen != latest && latest != nil { dot }
                }
                .accessibilityValue(seen != latest && latest != nil ? "Unread" : "")
            RoundTool(label: "Game controls", icon: "slider.horizontal.3") { sheet = .controls }
                .overlay(alignment: .topTrailing) {
                    if !room.reports.isEmpty { dot }
                }
        }
    }

    private var dot: some View {
        Circle().fill(Color.tangerine).frame(width: 14, height: 14)
            .overlay { Circle().stroke(Color.ink, lineWidth: 1.5) }
    }
}

private struct Lobby: View {
    let game: Session
    let room: Room
    let player: Player
    let invite: () -> Void
    let zone: () -> Void
    let rules: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if game.practicing {
                    Headline("Practice lobby")
                    Text(
                        "You’re playing with three simulated friends in Central Park. No GPS needed. Pick a team or ready up to try a round."
                    ).note()
                } else {
                    Button(action: invite) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Invite friends").font(.headline)
                                Text(verbatim: room.code)
                                    .font(.system(.largeTitle, design: .monospaced, weight: .black))
                                    .tracking(2)
                            }
                            Spacer()
                            Image(systemName: "qrcode")
                                .font(.system(size: 48, weight: .bold))
                        }
                        .padding(18)
                        .foregroundStyle(Color.ink)
                        .framed(fill: .volt)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Show a scannable invite and sharing options")
                    if game.isHost && room.players.count == 1 { Text(game.connection).note() }
                }
                configuration
                roster
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { startBar }
    }

    private var configuration: some View {
        VStack(spacing: 0) {
            Button(action: zone) {
                HStack {
                    Image(systemName: "map.fill").frame(width: 26)
                    Text(room.zone == nil ? (game.isHost ? "Choose a play zone" : "Waiting for a zone") : "Play zone")
                    Spacer()
                    if let zone = room.zone { Text("~\(Int(zone.radius.rounded())) m").foregroundStyle(Color.signal) }
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.padding(15).contentShape(Rectangle())
            }
            .disabled(room.zone == nil && !game.isHost)
            Divider()
            Button(action: rules) {
                HStack {
                    Image(systemName: "timer").frame(width: 26)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(room.rules.minutes) min search")
                        Text("\(room.rules.headStart)s to hide · Clues every \(room.rules.ping)s").note()
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.padding(15).contentShape(Rectangle())
            }
        }
        .font(.headline)
        .buttonStyle(.plain)
        .framed()
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Players · \(room.players.count)/8").font(.title2.weight(.black))
                Spacer()
                if game.isHost && room.players.count >= 2 {
                    Menu {
                        ForEach(1..<room.players.count, id: \.self) { count in
                            Button(count == 1 ? "1 seeker" : "\(count) seekers") { game.perform(.shuffle(count)) }
                        }
                    } label: {
                        Label("Shuffle", systemImage: "shuffle").font(.subheadline.bold()).frame(minHeight: 44)
                    }
                }
            }
            ForEach(room.players) { member in
                HStack(spacing: 10) {
                    BadgeFace(player: member)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 3) {
                            Text(member.id == player.id ? "\(member.name) (you)" : member.name)
                                .font(.headline).lineLimit(2)
                            if member.id == room.host {
                                Image(systemName: "crown.fill").font(.caption).accessibilityLabel("Host")
                            }
                        }
                        Text(!member.online ? "Offline" : member.ready ? "Ready" : "Not ready")
                            .font(.caption.bold())
                            .foregroundStyle(
                                member.ready && member.online ? Color.signal : Color.typeInk.opacity(0.72))
                    }
                    Spacer(minLength: 0)
                    if game.isHost {
                        Button {
                            game.perform(.team(member.id, member.team.other))
                        } label: {
                            role(member)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Switch \(member.name) to \(member.team.other.title)")
                    } else {
                        role(member)
                    }
                }
            }
            if game.isHost { Text("Tap a role to switch teams. Changes reset everyone’s ready status.").note() }
        }
    }

    private func role(_ member: Player) -> some View {
        HStack(spacing: 5) {
            Image(systemName: member.symbol)
            Text(member.team.title)
            if game.isHost { Image(systemName: "arrow.left.arrow.right").font(.caption2) }
        }
        .font(.subheadline.bold())
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(member.team == .seeker ? Color.volt : Color.mintSky, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.ink, lineWidth: 1.5) }
    }

    private var startBar: some View {
        VStack(spacing: 8) {
            if game.checkingIn {
                if game.gps.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open location settings") { openURL(url) }.font(.headline)
                }
                Text(
                    game.outside
                        ? "Move inside the zone to ready up." : (game.gps.problem ?? "Checking your location…")
                ).note()
            } else if let problem = room.startProblem, player.ready || room.zone == nil {
                Text(problem).note()
            } else if !game.practicing && !player.ready {
                Text("Ready up inside the zone. During play, the host and teammates get your precise location.")
                    .note()
            }
            if game.isHost && room.startProblem == nil {
                Button {
                    game.perform(.start)
                } label: {
                    Label("Start round", systemImage: "play.fill")
                }
                .buttonStyle(PlayButtonStyle())
                .accessibilityIdentifier("lobby.start")
                Button("Not ready") { game.checkIn() }.font(.subheadline.bold()).frame(minHeight: 36)
            } else if game.isHost && room.zone == nil {
                Button(action: zone) { Label("Choose play zone", systemImage: "map.fill") }
                    .buttonStyle(PlayButtonStyle())
            } else {
                Button(action: game.checkIn) {
                    Label(
                        game.checkingIn ? "Cancel check" : (player.ready ? "I’m not ready" : "Ready up"),
                        systemImage: player.ready || game.checkingIn ? "xmark" : "checkmark")
                }
                .buttonStyle(PlayButtonStyle(kind: player.ready || game.checkingIn ? .white : .lime))
                .accessibilityIdentifier("lobby.ready")
                .disabled(room.zone == nil || (!game.checkingIn && (game.offline || game.pending > 0)))
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(Color.paper)
    }
}
