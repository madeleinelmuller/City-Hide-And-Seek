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
                    isMe: true, stale: false, color: .volt, accuracy: practicing ? nil : gps.accuracy))
        }
        for ally in room.players where ally.team == player.team && ally.foundAt == nil && ally.id != me {
            guard let fix = radar.allies[ally.id], now.timeIntervalSince(fix.time) < 60 else { continue }
            result.append(
                FieldPin(
                    id: ally.id, name: ally.name, point: fix.point, isMe: false,
                    stale: offline || !ally.online || !fix.usable(at: now), color: ally.hue))
        }
        return result
    }

    fileprivate var canSteer: Bool {
        practicing && player?.foundAt == nil && (phase == .seek || (phase == .hide && player?.team == .hider))
    }

    fileprivate var fieldTap: ((Point) -> Void)? {
        guard canSteer else { return nil }
        return { position in self.move(to: position) }
    }

    fileprivate var secondsLeft: Int {
        let deadline = phase == .hide ? room?.searchAt : room?.endsAt
        return max(0, Int(ceil(deadline?.timeIntervalSince(now) ?? 0)))
    }
}

struct MapSheet: View {
    let game: Session
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
                if let zone = game.room?.zone {
                    FieldMap(zone: zone, pins: game.mapPins, onFieldTap: game.fieldTap)
                } else {
                    Text("No zone selected")
                }
            }
            .navigationTitle(game.room?.active == true ? clockLabel(game.secondsLeft) : "Play zone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if game.outside {
                    ZoneAlert()
                } else if game.canSteer {
                    PracticePad(game: game).padding(12).background(Color.paper)
                }
            }
        }
    }
}

private func clockLabel(_ seconds: Int) -> String {
    String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

private struct ZoneAlert: View {
    var body: some View {
        Label("Outside the zone · Return when safe", systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline.bold())
            .foregroundStyle(Color.ink)
            .padding(12).framed(14, fill: .tangerine)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

struct Chase: View {
    let game: Session
    let room: Room
    let player: Player
    let expand: () -> Void
    @State private var target: Player?
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var hiding: Bool { room.phase(at: game.now) == .hide }
    private var seeking: Bool { player.team == .seeker }
    private var found: Bool { player.foundAt != nil }
    private var remaining: Int { game.secondsLeft }
    private var nextPing: Int? {
        guard let date = game.radar.pingAt, !game.offline else { return nil }
        let elapsed = game.now.timeIntervalSince(date)
        guard (-5...Double(room.rules.ping + 5)).contains(elapsed) else { return nil }
        return max(0, Int(ceil(Double(room.rules.ping) - elapsed)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                clock
                if found {
                    Label("You were found. Location sharing is off.", systemImage: "checkmark.circle.fill").note()
                } else if !game.practicing {
                    locationStatus
                }
                if let zone = room.zone {
                    FieldMap(zone: zone, pins: game.mapPins, onFieldTap: game.fieldTap)
                        .containerRelativeFrame(.vertical) { height, _ in
                            min(350, max(210, height * (hiding ? 0.46 : 0.36)))
                        }
                        .framed()
                        .overlay(alignment: .bottomTrailing) {
                            RoundTool(label: "Full map", icon: "arrow.up.left.and.arrow.down.right", action: expand)
                                .padding(.trailing, 12).padding(.bottom, 36)
                        }
                }
                if game.canSteer { PracticePad(game: game) }
                if hiding { headStart } else if found { spectator } else { clues }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
            .padding(.top, 6)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: remaining) { _, new in
            game.haptics && (1...3).contains(new)
        }
        .sensoryFeedback(.warning, trigger: game.outside) { _, new in game.haptics && new }
        .confirmationDialog(
            "Found \(target?.name ?? "this player")?",
            isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
            titleVisibility: .visible, presenting: target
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
                    Label(found ? "FOUND" : player.team.title.uppercased(), systemImage: player.symbol)
                        .font(.system(.caption, design: .rounded, weight: .black))
                        .tracking(1.4)
                        .foregroundStyle(seeking ? Color.volt : Color.mintSky)
                    Text(hiding ? (seeking ? "Wait here" : "Go hide!") : "\(room.hidden.count) still hiding")
                        .font(.system(.title3, design: .rounded, weight: .black))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Text(clockLabel(remaining))
                    .font(.system(size: 48, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.52)
                    .foregroundStyle(remaining <= 5 ? Color.volt : Color.white)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: remaining)
                    .accessibilityLabel("\(remaining / 60) minutes and \(remaining % 60) seconds left")
            }
            let duration =
                hiding
                ? Double(room.rules.headStart)
                : (room.endsAt?.timeIntervalSince(room.searchAt ?? game.now) ?? 1)
            GeometryReader { geometry in
                Capsule().fill(.white.opacity(0.2))
                    .overlay(alignment: .leading) {
                        Capsule().fill(remaining <= 5 ? Color.tangerine : (seeking ? Color.volt : Color.mintSky))
                            .frame(width: geometry.size.width * min(1, Double(remaining) / max(1, duration)))
                    }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16).padding(.vertical, 13)
        .framed(20, fill: .ink)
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
            Text("The host and teammates will receive your precise location again.").note()
        } else if game.outside {
            ZoneAlert()
        } else if game.point == nil {
            Text(game.gps.problem ?? "Finding your position…").note()
            if game.gps.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }
            }
        } else if let accuracy = game.gps.accuracy {
            Label("In the zone · GPS ±\(Int(accuracy.rounded(.up))) m", systemImage: "location.fill")
                .font(.footnote.bold()).foregroundStyle(Color.signal)
        }
    }

    private var headStart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Head start", systemImage: "hourglass").font(.title2.weight(.black))
            Text(
                seeking
                    ? "Stay put until the timer hits zero. You’ll get a distance clue every \(room.rules.ping) seconds."
                    : "Pick a safe spot inside the zone. Seekers start looking when the timer hits zero.")
        }
        .foregroundStyle(Color.ink).padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .framed(fill: .mintSky)
    }

    private var spectator: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Round progress").font(.title2.bold())
            ForEach(room.players.filter { $0.team == .hider }) { member in
                HStack {
                    BadgeFace(player: member)
                    Text(member.name).font(.headline)
                    Spacer()
                    Text(member.foundAt == nil ? "Hidden" : "Found").note()
                }
            }
        }
    }

    private var clues: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(seeking ? "Hiders" : "Seekers").font(.title2.weight(.black))
                Spacer()
                if let nextPing {
                    Label("Next clue · \(nextPing)s", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.monospacedDigit().bold())
                        .foregroundStyle(Color.signal)
                        .accessibilityLabel("Next clue in \(nextPing) seconds")
                } else if game.sharing || game.practicing {
                    Text("Waiting for clues").note()
                }
            }
            if let radius = game.catchRadius {
                Text("Follow the clues. Tap a hider within \(radius) m to catch them.").note()
            } else if seeking {
                Text(
                    game.practicing
                        ? "Tap a hider to rehearse a catch, or move to play."
                        : "Tap a hider after finding them in person."
                ).note()
            }
            ForEach(room.players.filter { $0.team != player.team }) { member in
                let distance = nextPing == nil ? nil : game.clues.latest[member.id]
                let inReach = game.catchRadius.map { (distance ?? .max) <= $0 } ?? true
                let canCatch = seeking && member.foundAt == nil && remaining > 0 && inReach
                let clue = RangeRow(
                    member: member, distance: distance, change: game.clues.change(for: member.id),
                    canCatch: canCatch, inRange: inReach && game.catchRadius != nil)
                if canCatch {
                    Button {
                        target = member
                    } label: {
                        clue
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chase.player.\(member.id)")
                    .accessibilityHint("Confirm this catch")
                } else {
                    clue
                }
            }
        }
    }
}

private struct RangeRow: View {
    let member: Player
    let distance: Int?
    let change: Int?
    let canCatch: Bool
    let inRange: Bool

    private var reading: String {
        if member.foundAt != nil { return "Found" }
        if !member.online { return "Offline" }
        guard let distance else { return "No clue" }
        return "≈ \(distance) m"
    }

    private var trend: String? {
        guard member.foundAt == nil, member.online, distance != nil else { return nil }
        if inRange { return "In reach" }
        guard let change else { return nil }
        if change == 0 { return "Same range" }
        return change < 0 ? "\(abs(change)) m closer" : "\(change) m farther"
    }

    var body: some View {
        HStack(spacing: 10) {
            BadgeFace(player: member)
            VStack(alignment: .leading, spacing: 3) {
                Text(member.name).font(.headline).lineLimit(2)
                if let trend {
                    Label(trend, systemImage: inRange ? "checkmark.circle.fill" : arrow)
                        .font(.caption.bold())
                        .foregroundStyle(inRange ? Color.ink : Color.signal)
                }
            }
            Spacer(minLength: 2)
            Text(reading).font(.headline.monospacedDigit())
            if canCatch { Image(systemName: "chevron.right").font(.caption.bold()) }
        }
        .padding(12)
        .foregroundStyle(inRange ? Color.ink : Color.typeInk)
        .framed(16, fill: inRange ? .volt : .panel)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var arrow: String {
        guard let change, change != 0 else { return "equal" }
        return change < 0 ? "arrow.down" : "arrow.up"
    }
}

private struct PracticePad: View {
    let game: Session
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(game.steering ? "Steering" : "Take control").font(.headline)
                Text(game.steering ? "Tap the map or step 10 m" : "Tap the map or arrows").note()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                step("west", "left", 0, -10)
                step("north", "up", 10, 0)
                step("south", "down", -10, 0)
                step("east", "right", 0, 10)
            }
        }
    }

    private func step(_ direction: String, _ arrow: String, _ north: Double, _ east: Double) -> some View {
        RoundTool(label: "Move 10 meters \(direction)", icon: "arrow.\(arrow)") {
            game.step(north: north, east: east)
        }
        .accessibilityIdentifier("practice.\(direction)")
    }
}
