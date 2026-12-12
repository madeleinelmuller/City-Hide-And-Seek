import SwiftUI
import UIKit

extension RoundTemplate {
    fileprivate var title: String { rawValue.capitalized }
    fileprivate var symbol: String {
        switch self {
        case .sprint: return "bolt.fill"
        case .classic: return "flag.checkered"
        case .expedition: return "mountain.2.fill"
        }
    }
}

private func duration(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
}

struct RuleBook: View {
    let game: Session
    @State var draft: Rules
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private var editing: Bool { game.isHost && game.phase == .lobby }
    private var rules: Rules { editing ? draft : game.room?.rules ?? draft }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    summary
                    if editing {
                        Text("Presets").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        VStack(spacing: 8) {
                            ForEach(RoundTemplate.allCases, id: \.self) { preset in
                                choice(preset)
                            }
                        }
                        adjustments
                        if typeSize.isAccessibilitySize { saveBar }
                    } else {
                        Label("Only the host can change the rules.", systemImage: "lock.fill").note()
                    }
                }
                .padding(18)
            }
            .safeAreaInset(edge: .bottom) {
                if editing && !typeSize.isAccessibilitySize {
                    saveBar.padding(.horizontal, 18).padding(.vertical, 10).background(Color.paper)
                }
            }
            .background(Color.paper)
            .navigationTitle("Round rules")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
            .onChange(of: game.room?.host) {
                if let room = game.room { draft = room.rules }
            }
        }
        .fontDesign(.rounded)
        .foregroundStyle(Color.typeInk)
        .tint(Color.signal)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(rules.template?.title ?? "Custom") · Total time")
                .font(.headline)
                .foregroundStyle(Color.mintSky)
            Text(duration(rules.totalSeconds))
                .font(.system(.largeTitle, design: .rounded, weight: .black))
                .monospacedDigit()
                .accessibilityIdentifier("rules.total")
            GeometryReader { geometry in
                Color.volt.overlay(alignment: .leading) {
                    Color.mintSky
                        .frame(width: geometry.size.width * CGFloat(rules.headStart) / CGFloat(rules.totalSeconds))
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            Label(
                rules.headStart == 0 ? "No head start" : "\(duration(rules.headStart)) to hide while seekers wait",
                systemImage: "eye.slash.fill"
            )
            .foregroundStyle(Color.mintSky)
            Label("\(duration(rules.minutes * 60)) to search", systemImage: "eye.fill")
                .foregroundStyle(Color.volt)
            Label(
                "Distance clues every \(duration(rules.ping)) during search",
                systemImage: "dot.radiowaves.left.and.right")
        }
        .font(.subheadline.bold())
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .framed(fill: .ink)
    }

    private func choice(_ preset: RoundTemplate) -> some View {
        let selected = draft.template == preset
        let timing = preset.rules
        return Button {
            draft = timing
        } label: {
            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: preset.symbol)
                        .font(.title2.bold())
                        .frame(width: 32)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(preset.title).font(.headline)
                    Text("\(timing.headStart)s to hide · \(timing.minutes) min search · clues every \(timing.ping)s")
                        .font(.footnote.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(selected ? Color.ink : Color.typeInk)
            .padding(13)
            .framed(18, fill: selected ? .volt : .panel)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.title)
        .accessibilityValue(
            "\(duration(timing.minutes * 60)) search, \(duration(timing.headStart)) head start, clues every \(duration(timing.ping))"
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("rules.preset.\(preset.rawValue)")
    }

    private var adjustments: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fine-tune").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            VStack(spacing: 8) {
                TimingControl(
                    "Search", value: $draft.minutes, range: 1...120,
                    jumps: [1, 3, 5, 10, 15, 20, 30, 45, 60, 90, 120], minutes: true)
                Divider()
                TimingControl(
                    "Head start", value: $draft.headStart, range: 0...300,
                    jumps: [0, 10, 20, 30, 45, 60, 90, 120, 180, 240, 300])
                Divider()
                TimingControl("Clue interval", value: $draft.ping, range: 5...60, jumps: TimingControl.clueIntervals)
            }
            .padding(14)
            .framed()
            Text("Tap a time to jump to a common value. Use − or + for smaller changes.").note()
        }
    }

    private var saveBar: some View {
        VStack(spacing: 8) {
            if game.room?.rules != draft {
                Text("Total time · \(duration(draft.totalSeconds))").font(.headline).monospacedDigit()
                if game.room?.players.contains(where: { $0.ready }) == true {
                    Text(game.practicing ? "Ready up again after saving." : "Saving resets everyone’s ready status.")
                        .note()
                }
            }
            Button("Save rules") {
                guard editing, draft.valid, game.room?.rules != draft else { return }
                game.perform(.rules(draft))
                dismiss()
            }
            .buttonStyle(PlayButtonStyle())
            .accessibilityIdentifier("rules.save")
            .disabled(!draft.valid || draft == game.room?.rules)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TimingControl: View {
    static let clueIntervals = [5, 10, 15, 20, 30, 45, 60]
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let jumps: [Int]
    let minutes: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, jumps: [Int], minutes: Bool = false) {
        self.title = title
        _value = value
        self.range = range
        self.jumps = jumps
        self.minutes = minutes
    }

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Menu {
                ForEach(jumps, id: \.self) { number in
                    Button {
                        value = number
                    } label: {
                        if value == number {
                            Label(display(number), systemImage: "checkmark")
                        } else {
                            Text(display(number))
                        }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.typeInk)
                    HStack(spacing: 5) {
                        Text(display(value)).font(.headline).monospacedDigit()
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    .foregroundStyle(Color.signal)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Choose \(title.lowercased())")
            .accessibilityValue(display(value))
            Stepper(title, value: $value, in: range)
                .labelsHidden()
                .frame(minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityValue(display(value))
        }
    }

    private func display(_ number: Int) -> String {
        minutes ? "\(number) min" : "\(number) sec"
    }
}

struct Controls: View {
    @Bindable var game: Session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var guide = false
    @State private var leaving = false
    @State private var ending = false
    @State private var remove: Player?

    var body: some View {
        NavigationStack {
            List {
                if let room = game.room {
                    sessionStatus(room)
                    if !game.practicing, room.active, game.player?.foundAt == nil,
                        let end = room.endsAt, end > game.now
                    {
                        sharing
                    }
                    if game.isHost && room.active { roundControls(room) }
                    preferences
                    if !game.practicing {
                        if game.isHost && !room.reports.isEmpty { reports(room) }
                        roster(room)
                    }
                    Section {
                        Button(game.practicing ? "Exit practice" : "Leave room", role: .destructive) {
                            leaving = true
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Game controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .fontDesign(.rounded)
        .tint(Color.signal)
        .onChange(of: game.isHost) {
            ending = false
            remove = nil
        }
        .sheet(isPresented: $guide) { Guide() }
        .confirmationDialog(
            game.practicing ? "Exit practice?" : "Leave this room?", isPresented: $leaving, titleVisibility: .visible
        ) {
            Button("Leave", role: .destructive) { game.leave() }
        } message: {
            if game.awaitingResult > 0 {
                Text("Some players haven’t received the result yet.")
            } else if game.practicing {
                Text("Your practice round will end.")
            } else {
                Text(
                    "Sharing stops and your saved room is erased. If you host, another connected player can take over."
                )
            }
        }
        .confirmationDialog(
            game.practicing ? "End this practice round?" : "End this round for everyone?", isPresented: $ending,
            titleVisibility: .visible
        ) {
            Button("End round", role: .destructive) {
                guard game.isHost, game.room?.active == true else { return }
                game.perform(.finish)
                dismiss()
            }
        }
        .confirmationDialog(
            "Remove \(remove?.name ?? "this player")?",
            isPresented: Binding(
                get: { remove != nil }, set: { if !$0 { remove = nil } }
            ), titleVisibility: .visible, presenting: remove
        ) { player in
            Button("Remove from room", role: .destructive) {
                guard game.isHost, game.room?.player(player.id) != nil else { return }
                game.perform(.remove(player.id))
            }
        } message: { _ in
            Text(
                "This device won’t be able to rejoin with the same account. Removing the last active member of a team ends the round."
            )
        }
    }

    private func sessionStatus(_ room: Room) -> some View {
        Section("Round \(room.round)") {
            if game.practicing {
                Label("Practice · Simulated locations", systemImage: "figure.walk")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        game.offline ? "Reconnecting…" : game.connection,
                        systemImage: game.offline ? "wifi.slash" : "network"
                    )
                    .foregroundStyle(game.offline ? Color.warningInk : Color.signal)
                    if game.pending > 0 {
                        Text(game.pending == 1 ? "1 pending update" : "\(game.pending) pending updates").note()
                    }
                }
                LabeledContent("Host", value: game.isHost ? "You" : room.player(room.host)?.name ?? "Unavailable")
            }
            if let player = game.player {
                LabeledContent("Your role") {
                    Label(player.team.title, systemImage: player.symbol)
                }
            }
            if room.active, let start = room.searchAt, let end = room.endsAt {
                LabeledContent(
                    "Total time", value: duration(room.rules.headStart + Int(end.timeIntervalSince(start))))
                if !game.isHost {
                    LabeledContent("Clue interval", value: duration(room.rules.ping))
                }
            }
        }
    }

    private var sharing: some View {
        Section {
            if game.sharing {
                Button("Pause location sharing", systemImage: "location.slash.fill") { game.pauseSharing() }
                    .accessibilityIdentifier("controls.pauseSharing")
                if let problem = game.gps.problem {
                    Text(problem).font(.subheadline).foregroundStyle(Color.warningInk)
                }
                Toggle(
                    "Share while locked",
                    isOn: Binding(get: { game.background }, set: { game.setBackground($0) })
                )
                if game.gps.denied || (game.background && !game.gps.alwaysAllowed),
                    let url = URL(string: UIApplication.openSettingsURLString)
                {
                    Button("Open location settings") { openURL(url) }
                }
            } else {
                Button("Resume location sharing", systemImage: "location.fill") { game.resumeSharing() }
                    .accessibilityIdentifier("controls.resumeSharing")
            }
        } header: {
            Text(game.sharing ? "Location sharing" : "Location sharing paused")
        } footer: {
            if game.sharing {
                Text(
                    "The host and teammates get your precise location. Sharing while locked is optional each round and requires Always location access. GPS and game updates can still be interrupted."
                )
            } else {
                Text(
                    "The clock keeps running. Your last position may still appear briefly. Resuming sends your precise location to the host and teammates."
                )
            }
        }
    }

    private var preferences: some View {
        Section {
            Toggle(isOn: $game.sounds) { Label("Game sounds", systemImage: "speaker.wave.2.fill") }
                .accessibilityIdentifier("controls.sounds")
            Toggle(isOn: $game.haptics) { Label("Game haptics", systemImage: "iphone.radiowaves.left.and.right") }
                .accessibilityIdentifier("controls.haptics")
            Toggle(isOn: $game.keepAwake) {
                Label("Keep screen awake while playing", systemImage: "sun.max.fill")
            }
            .accessibilityIdentifier("controls.keepAwake")
            Button("How to play & privacy", systemImage: "hand.raised.fill") { guide = true }
        } header: {
            Text("This iPhone")
        } footer: {
            if game.keepAwake {
                Text("Keeping the screen on uses more battery. You can still lock it manually.")
            }
        }
    }

    private func roundControls(_ room: Room) -> some View {
        Section("Host controls") {
            TimingControl(
                "Clue interval",
                value: Binding(
                    get: { game.room?.rules.ping ?? room.rules.ping },
                    set: { seconds in
                        guard game.isHost, let current = game.room, current.active else { return }
                        var rules = current.rules
                        rules.ping = seconds
                        game.perform(.rules(rules))
                    }
                ), range: 5...60, jumps: TimingControl.clueIntervals)
            if let end = room.endsAt, let start = room.searchAt, end.timeIntervalSince(start) <= 115 * 60 {
                Button("Add 5 minutes", systemImage: "plus.circle") { game.perform(.extend) }
            }
            Button("End round", role: .destructive) { ending = true }
        }
    }

    private func roster(_ room: Room) -> some View {
        let canChat = game.player?.canChat == true
        return Section {
            ForEach(room.players) { member in
                HStack {
                    BadgeFace(player: member, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(member.id == game.me ? "\(member.name) (you)" : member.name).fontWeight(.bold)
                        Text("\(member.team.title) · \(member.online ? "Online" : "Offline")").note()
                        if member.id == room.host {
                            Label("Host", systemImage: "crown.fill").font(.caption.bold())
                        }
                        if canChat && game.blocked.contains(member.id) {
                            Text("Messages blocked").note()
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    if member.id != game.me && (canChat || game.isHost) {
                        Menu {
                            if canChat {
                                Button(game.blocked.contains(member.id) ? "Unblock messages" : "Block messages") {
                                    guard game.player?.canChat == true else { return }
                                    game.block(member.id)
                                }
                            }
                            if game.isHost {
                                Button("Remove player", role: .destructive) { remove = member }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Manage \(member.name)")
                    }
                }
            }
        } header: {
            Text("Players · \(room.players.filter(\.online).count) of \(room.players.count) online")
        } footer: {
            if canChat {
                Text(
                    "Blocking hides messages on this iPhone for this room. Blocked players can still see your messages."
                )
            } else {
                Text("Game Center restricts chat for this account.")
            }
        }
    }

    private var reportLayout: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    }

    private func reports(_ room: Room) -> some View {
        Section("Player reports") {
            ForEach(room.reports) { report in
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(room.player(report.reporter)?.name ?? "A player") reported \(report.name)").font(
                        .headline)
                    if game.player?.canChat == true && !game.blocked.contains(report.subject) {
                        Text(verbatim: report.excerpt)
                    }
                    reportLayout {
                        Button("Dismiss") { game.perform(.dismiss(report.id)) }
                            .accessibilityLabel("Dismiss report about \(report.name)")
                        if let subject = room.player(report.subject), subject.id != game.me {
                            Button("Remove", role: .destructive) { remove = subject }
                                .accessibilityLabel("Remove \(subject.name)")
                        }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 8)
            }
        }
    }
}
