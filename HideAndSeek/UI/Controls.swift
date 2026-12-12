import SwiftUI
import UIKit

struct RuleBook: View {
    let game: Session
    @State var draft: Rules
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("Search · \(draft.minutes) min", value: $draft.minutes, in: 1...120)
                    Stepper("Head start · \(draft.headStart)s", value: $draft.headStart, in: 0...300, step: 10)
                    Stepper("Clue interval · \(draft.ping)s", value: $draft.ping, in: 5...60, step: 5)
                } footer: {
                    Text(
                        "Seekers wait for the head start, then get the full search time. Both sides receive periodic distance clues."
                    )
                }
                .disabled(!game.isHost)
                if game.isHost {
                    Section {
                        Button("Save rules") {
                            game.perform(.rules(draft))
                            dismiss()
                        }
                        .buttonStyle(PlayButtonStyle())
                    } footer: {
                        Text("Changing the rules resets everyone’s ready status.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Round rules")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

struct Controls: View {
    @Bindable var game: Session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var guide = false
    @State private var leaving = false
    @State private var ending = false
    @State private var remove: Player?

    var body: some View {
        NavigationStack {
            List {
                if let room = game.room {
                    if game.isHost && room.active { roundControls(room) }
                    Section {
                        Toggle("Game sounds", isOn: $game.sounds)
                        if !game.practicing && game.sharing && room.active {
                            Toggle(
                                "Share while locked",
                                isOn: Binding(
                                    get: { game.background }, set: { game.setBackground($0) }
                                ))
                            if game.background && !game.gps.alwaysAllowed,
                                let url = URL(string: UIApplication.openSettingsURLString)
                            {
                                Button("Allow Always in Settings") { openURL(url) }
                            }
                        }
                        Button("How to play & privacy") { guide = true }
                    } footer: {
                        if !game.practicing && game.sharing && room.active {
                            Text(
                                "Sharing in the background requires Always location access. iOS or poor signal can still interrupt game updates."
                            )
                        }
                    }
                    if !game.practicing {
                        roster(room)
                        if game.isHost && !room.reports.isEmpty { reports(room) }
                    }
                    Section {
                        Button(game.practicing ? "Exit practice" : "Leave room", role: .destructive) {
                            leaving = true
                        }
                    } footer: {
                        if !game.practicing {
                            Text(game.connection)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Game controls")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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
        .confirmationDialog("End this round for everyone?", isPresented: $ending, titleVisibility: .visible) {
            Button("End round", role: .destructive) {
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
            Button("Remove from room", role: .destructive) { game.perform(.remove(player.id)) }
        } message: { _ in
            Text(
                "This device won’t be able to rejoin with the same account. Removing the last active member of a team ends the round."
            )
        }
    }

    private func roundControls(_ room: Room) -> some View {
        Section("Host controls") {
            Stepper(
                "Clues every \(room.rules.ping)s",
                value: Binding(
                    get: { room.rules.ping },
                    set: { seconds in
                        var rules = room.rules
                        rules.ping = seconds
                        game.perform(.rules(rules))
                    }
                ), in: 5...60, step: 5)
            if let end = room.endsAt, let start = room.searchAt, end.timeIntervalSince(start) <= 115 * 60 {
                Button("Add 5 minutes") { game.perform(.extend) }
            }
            Button("End round", role: .destructive) { ending = true }
        }
    }

    private func roster(_ room: Room) -> some View {
        Section("Players") {
            ForEach(room.players) { member in
                HStack {
                    BadgeFace(player: member, size: 34)
                    VStack(alignment: .leading) {
                        Text(member.name).fontWeight(.bold)
                        Text(member.online ? member.team.title : "Offline").note()
                    }
                    Spacer()
                    if member.id == room.host { Image(systemName: "crown.fill").accessibilityLabel("Host") }
                    if member.id != game.me {
                        Menu {
                            Button(game.blocked.contains(member.id) ? "Unblock messages" : "Block messages") {
                                game.block(member.id)
                            }
                            if game.isHost {
                                Button("Remove player", role: .destructive) { remove = member }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
                        }.accessibilityLabel("Manage \(member.name)")
                    }
                }
            }
        }
    }

    private func reports(_ room: Room) -> some View {
        Section("Player reports") {
            ForEach(room.reports) { report in
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(room.player(report.reporter)?.name ?? "A player") reported \(report.name)").font(
                        .headline)
                    Text(verbatim: report.excerpt)
                    HStack {
                        Button("Dismiss") { game.perform(.dismiss(report.id)) }
                        Spacer()
                        if let subject = room.player(report.subject), subject.id != game.me {
                            Button("Remove", role: .destructive) { remove = subject }
                        }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 8)
            }
        }
    }
}
