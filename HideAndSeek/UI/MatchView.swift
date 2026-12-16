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
        gameScreen
            .sheet(item: $sheet, onDismiss: { game.editorClosed() }) { selection in
                sheetContent(selection)
            }
            .onChange(of: room.active) { _, _ in
                if self.sheet != Sheet.chat { self.sheet = nil }
            }
            .confirmationDialog(
                game.practicing ? "Exit practice?" : "Leave this room?", isPresented: $confirmLeave,
                titleVisibility: .visible
            ) {
                Button(game.practicing ? "End practice" : "Leave room", role: .destructive) { game.leave() }
            } message: {
                Text(
                    game.practicing
                        ? "This ends practice. Any saved multiplayer room stays on this phone."
                        : game.awaitingResult > 0
                            ? "Some players haven’t received the result yet. Leaving now could prevent them from catching up."
                            : "This clears the room on this iPhone.")
            }
    }

    // Choose a single cue if a capture, a clue and a result arrive together.
    private struct RoundCue: Equatable {
        let finished: Bool
        let searching: Bool
        let hidden: Int
        let ping: Date?

        func feedback(after previous: Self) -> SensoryFeedback? {
            if finished && !previous.finished { return .success }
            guard searching else { return nil }
            if !previous.searching { return .impact(weight: .heavy) }
            if hidden < previous.hidden { return .impact(weight: .medium) }
            if ping != nil && ping != previous.ping { return .selection }
            return nil
        }
    }

    private var gameScreen: some View {
        let cue = RoundCue(
            finished: room.outcome != nil, searching: game.phase == .seek, hidden: room.hidden.count,
            ping: game.radar.ranges.isEmpty ? nil : game.radar.pingAt)
        return content.sensoryFeedback(trigger: cue) { previous, current in
            game.haptics ? current.feedback(after: previous) : nil
        }
    }

    private var content: some View {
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
    }

    @ViewBuilder private func sheetContent(_ selected: Sheet) -> some View {
        switch selected {
        case .chat:
            RoomChat(game: game)
                .onAppear { seen = latest }
                .onChange(of: latest) { seen = latest }
        case .controls: Controls(game: game)
        case .invite: InviteSheet(code: room.code)
        case .zone:
            ZoneEditor(gps: game.gps, existing: room.zone, releaseLocation: game.editorClosed) {
                game.perform(.zone($0))
            }
        case .rules: RuleBook(game: game, draft: room.rules)
        case .map: MapSheet(game: game)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if !room.active || game.practicing {
                RoundTool(label: game.practicing ? "Exit practice" : "Leave room", icon: "chevron.left") {
                    confirmLeave = true
                }
                .accessibilityIdentifier("room.exit")
            }
            if game.practicing {
                Stamp(title: room.round == 1 ? "Practice" : "Practice · \(room.round)", color: .mintSky)
            } else if !room.active {
                Text(game.phase == .lobby ? "Lobby" : "Results").font(.title2.weight(.black))
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("ROUND \(room.round)").font(.caption2.weight(.black)).tracking(1)
                    Text(verbatim: room.code).font(.system(.headline, design: .monospaced, weight: .bold))
                }
                .accessibilityElement(children: .combine)
            }
            Spacer()
            RoundTool(label: "Room chat", icon: "bubble.left.fill") { sheet = .chat }
                .accessibilityIdentifier("room.chat")
                .overlay(alignment: .topTrailing) {
                    if seen != latest && latest != nil { dot }
                }
                .accessibilityValue(seen != latest && latest != nil ? "Unread" : "")
            RoundTool(label: "Game controls", icon: "slider.horizontal.3") { sheet = .controls }
                .accessibilityIdentifier("room.controls")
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
    @Environment(\.dynamicTypeSize) private var typeSize
    private var readyCount: Int { room.players.filter { $0.online && $0.ready }.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if game.practicing { practice } else { invitation }
                configuration
                roster
                if typeSize.isAccessibilitySize { startBar }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !typeSize.isAccessibilitySize {
                startBar.padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Color.paper).overlay(alignment: .top) { Divider() }
            }
        }
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Play as").font(.title2.weight(.black)).accessibilityAddTraits(.isHeader)
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach([Team.seeker, Team.hider], id: \.self) { role in
                    let selected = role == player.team
                    Button {
                        guard !selected else { return }
                        // Swap with a bot so both teams remain playable even after a rematch.
                        if let other = room.players.first(where: { $0.team == role }) {
                            game.perform(.team(other.id, player.team))
                        }
                        game.perform(.team(player.id, role))
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: role == .seeker ? "eye.fill" : "eye.slash.fill")
                            Text(role.title)
                            if selected { Image(systemName: "checkmark.circle.fill") }
                        }
                        .font(.headline)
                        .foregroundStyle(selected ? Color.ink : Color.typeInk)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .framed(16, fill: selected ? (role == .seeker ? .volt : .mintSky) : .panel)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("practice.role.\(role.rawValue)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(
                player.team == .seeker
                    ? "Track two hiders in Central Park. Tap the map to move or try a practice catch. No GPS needed."
                    : "Dodge the seekers in Central Park. Tap the map to move and stay hidden until time runs out. No GPS needed."
            ).note()
        }
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: invite) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Invite friends", systemImage: "square.and.arrow.up").font(.headline)
                        Text(verbatim: room.code)
                            .font(.system(.largeTitle, design: .monospaced, weight: .black))
                            .tracking(2).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    Spacer()
                    Image(systemName: "qrcode").font(.system(size: 46, weight: .bold))
                }
                .padding(18).foregroundStyle(Color.ink).framed(fill: .volt)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Show a scannable invite and sharing options")
            if game.isHost && room.players.count == 1 { Text(game.connection).note() }
        }
    }

    private var configuration: some View {
        VStack(spacing: 0) {
            Button(action: zone) {
                HStack(spacing: 12) {
                    Image(systemName: "map.fill").frame(width: 24)
                    Text(zoneTitle).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if let zone = room.zone {
                        Text("≈ \(Int(zone.radius.rounded())) m").foregroundStyle(Color.signal)
                    }
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.padding(14).contentShape(Rectangle())
            }
            .disabled(room.zone == nil && !game.isHost)
            .accessibilityIdentifier("lobby.zone")
            Divider()
            Button(action: rules) {
                HStack(spacing: 12) {
                    Image(systemName: "timer").frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            "\(room.rules.template?.rawValue.capitalized ?? "Custom") · \(room.rules.minutes) min search"
                        )
                        Text("\(room.rules.headStart)s head start · Clues every \(room.rules.ping)s").note()
                    }.multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.padding(14).contentShape(Rectangle())
            }.accessibilityIdentifier("lobby.rules")
        }
        .font(.headline).buttonStyle(.plain).framed()
    }

    private var zoneTitle: String {
        if game.practicing { return "Central Park" }
        if room.zone == nil { return game.isHost ? "Choose a play zone" : "Waiting for a zone" }
        return game.isHost ? "Edit play zone" : "View play zone"
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(readyCount) of \(room.players.count) ready").font(.title2.weight(.black))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if game.isHost && !game.practicing && room.players.count >= 2 {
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
                let layout =
                    typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    HStack(spacing: 10) {
                        BadgeFace(player: member)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(
                                    member.id == player.id && member.name != "You"
                                        ? "\(member.name) (you)" : member.name
                                )
                                .font(.headline).lineLimit(2)
                                if member.id == room.host {
                                    Image(systemName: "crown.fill").font(.caption).accessibilityLabel("Host")
                                }
                            }
                            HStack(spacing: 4) {
                                if member.online && member.ready { Image(systemName: "checkmark.circle.fill") }
                                Text(!member.online ? "Offline" : member.ready ? "Ready" : "Not ready")
                                if let score = member.previousScore, score.wins > 0 {
                                    Text("· \(score.wins)").accessibilityLabel("\(score.wins) wins")
                                    Image(systemName: "trophy.fill").accessibilityHidden(true)
                                }
                            }
                            .font(.caption.bold())
                            .foregroundStyle(
                                member.ready && member.online ? Color.signal : Color.typeInk.opacity(0.72))
                        }
                        Spacer(minLength: 0)
                    }
                    if game.isHost && !game.practicing {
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
            if game.isHost && !game.practicing {
                Text("Tap a role to switch teams. Changes reset everyone’s ready status.").note()
            }
        }
    }

    private func role(_ member: Player) -> some View {
        HStack(spacing: 5) {
            Image(systemName: member.symbol)
            Text(member.team.title)
            if game.isHost && !game.practicing { Image(systemName: "arrow.left.arrow.right").font(.caption2) }
        }
        .font(.subheadline.bold()).foregroundStyle(Color.ink)
        .padding(.horizontal, 12).frame(minHeight: game.isHost && !game.practicing ? 44 : 32)
        .background(member.team == .seeker ? Color.volt : Color.mintSky, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.ink, lineWidth: 1.5) }
    }

    private var canCancel: Bool { player.ready || game.sharing || game.checkingIn }
    private var checkInTitle: String {
        if game.withdrawingReadiness { return "Canceling check-in…" }
        if game.checkingIn || (game.sharing && !player.ready) { return "Cancel check" }
        return player.ready ? "I’m not ready" : "Ready up"
    }

    private var startBar: some View {
        VStack(spacing: 8) {
            if game.withdrawingReadiness {
                Text("Location is off. Waiting for the host to confirm.").note()
            } else if game.checkingIn {
                if game.gps.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open location settings") { openURL(url) }.font(.headline)
                }
                Text(
                    game.outside
                        ? "Move inside the zone to ready up." : (game.gps.problem ?? "Checking your location…")
                ).note()
            } else if game.sharing && !player.ready {
                Text("Waiting for the host to confirm your check-in.").note()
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
                    Label(checkInTitle, systemImage: canCancel ? "xmark" : "checkmark")
                }
                .buttonStyle(PlayButtonStyle(kind: canCancel ? .white : .lime))
                .accessibilityIdentifier("lobby.ready")
                .disabled(
                    room.zone == nil || game.withdrawingReadiness
                        || (!canCancel && (game.offline || game.pending > 0)))
            }
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, 4)
    }
}
