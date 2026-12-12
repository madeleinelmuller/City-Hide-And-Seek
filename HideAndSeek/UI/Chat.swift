import SwiftUI

struct RoomChat: View {
    let game: Session

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var teamOnly = false
    @State private var roomDraft = ""
    @State private var teamDraft = ""
    @State private var selected: Post?

    var body: some View {
        NavigationStack {
            Group {
                if let room = game.room, let player = game.player {
                    if player.canChat {
                        conversation(room, player)
                    } else {
                        ContentUnavailableView(
                            "Chat restricted", systemImage: "lock.fill",
                            description: Text(
                                "Game Center settings prevent this account from sending or reading messages. You can still play."
                            ))
                    }
                } else {
                    ContentUnavailableView(
                        "Room closed", systemImage: "bubble.left.and.exclamationmark.bubble.right",
                        description: Text("Join a room to chat with other players."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .navigationTitle("Room chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                if let room = game.room, game.player?.canChat == true, !game.blocked.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("Blocked players", systemImage: "person.crop.circle.badge.minus") {
                            ForEach(game.blocked.sorted(), id: \.self) { id in
                                let name = room.player(id)?.name ?? room.posts.last(where: { $0.sender == id })?.name
                                Button("Unblock \(name ?? "former player")") {
                                    if game.blocked.contains(id) { game.block(id) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .fontDesign(.rounded)
        .foregroundStyle(Color.typeInk)
        .tint(Color.signal)
    }

    private func conversation(_ room: Room, _ player: Player) -> some View {
        let team: Team? = room.active && teamOnly ? player.team : nil
        let posts = room.posts.filter { $0.team == team && !game.blocked.contains($0.sender) }
        return VStack(spacing: 0) {
            if room.active {
                Picker("Send to", selection: $teamOnly) {
                    Text("Everyone").tag(false)
                    Text("My team").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        if posts.isEmpty {
                            ContentUnavailableView(
                                "No messages yet", systemImage: "bubble.left.and.bubble.right.fill",
                                description: Text(
                                    team == nil ? "Say hello to the room." : "Start a plan with your teammates."))
                        }
                        ForEach(posts) { post in
                            bubble(post, room: room)
                        }
                        if team != nil && !game.practicing {
                            Text("Teammates see these messages. The host’s device relays them.")
                                .note()
                                .multilineTextAlignment(.center)
                        }
                        Color.clear.frame(height: 1).id("latest")
                    }
                    .padding(.horizontal)
                    .padding(.top, 12)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(posts.isEmpty ? .center : .top, for: .alignment)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: posts.last?.id) {
                    proxy.scrollTo("latest", anchor: .bottom)
                }
            }
            composer(team: team)
        }
        .onChange(of: room.active) {
            teamOnly = false
            teamDraft = ""
            selected = nil
        }
        .onChange(of: room.host) { selected = nil }
        .onChange(of: teamOnly) { selected = nil }
        .confirmationDialog(
            selected?.name ?? "Message options",
            isPresented: Binding(
                get: { selected != nil }, set: { if !$0 { selected = nil } }
            ), titleVisibility: .visible, presenting: selected
        ) { post in
            Button("Block messages", role: .destructive) {
                guard post.sender != game.me, !game.blocked.contains(post.sender) else { return }
                game.block(post.sender)
            }
            if canReport(post) {
                Button("Report to host and block", role: .destructive) {
                    guard canReport(post) else { return }
                    game.block(post.sender, report: post.id, notifyHost: true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { post in
            Text(disclosure(post))
        }
    }

    private func canReport(_ post: Post) -> Bool {
        guard let room = game.room else { return false }
        return !game.isHost && !game.offline && post.sender != game.me && post.sender != room.host
            && !game.blocked.contains(post.sender) && room.player(post.sender) != nil
            && game.player?.canChat == true
    }

    private func disclosure(_ post: Post) -> String {
        let block =
            "Blocking hides this player’s chat on this device for this room. They can still see your messages."
        if canReport(post) {
            return block
                + " A report shares your identity and this message, if available, with the room host. Reports can pass to a new host."
        }
        if post.sender == game.room?.host {
            return block + " You can’t report the host to themselves."
        }
        if game.offline { return block + " Reconnect to report a player." }
        return block
    }

    private func bubble(_ post: Post, room: Room) -> some View {
        let mine = post.sender == game.me
        return HStack(alignment: .top, spacing: 8) {
            if mine {
                Spacer(minLength: typeSize.isAccessibilitySize ? 0 : 42)
            } else if !typeSize.isAccessibilitySize, let player = room.player(post.sender) {
                BadgeFace(player: player, size: 34)
                    .padding(.top, 5)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                HStack(spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack { byline(post, mine: mine) }
                        VStack(alignment: .leading) { byline(post, mine: mine) }
                    }
                    if !mine {
                        Button {
                            selected = post
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.headline)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Message options for \(post.name)")
                    }
                }
                Text(verbatim: post.text)
                    .font(.body)
                    .foregroundStyle(mine ? Color.ink : Color.typeInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                    .framed(18, fill: mine ? .volt : .panel)
            }
            if !mine { Spacer(minLength: typeSize.isAccessibilitySize ? 0 : 22) }
        }
    }

    @ViewBuilder private func byline(_ post: Post, mine: Bool) -> some View {
        Text(verbatim: mine ? "You" : post.name)
            .font(.subheadline.bold())
        Text(post.sentAt, style: .time)
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.typeInk.opacity(0.75))
    }

    private func composer(team: Team?) -> some View {
        let draft = team == nil ? $roomDraft : $teamDraft
        let text = draft.wrappedValue.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = text.count > 280 || text.utf8.count > 560
        let disabled = tooLong || Player.clean(text, limit: 280).isEmpty || game.error != nil
        return VStack(spacing: 8) {
            Divider()
            if let error = game.error {
                HStack {
                    Text(error).font(.footnote.bold()).foregroundStyle(Color.warningInk)
                    Button("Dismiss") { game.error = nil }
                }
            }
            if game.offline || game.pending > 0 {
                Label(queueStatus, systemImage: game.offline ? "wifi.slash" : "clock")
                    .font(.footnote.bold())
                    .foregroundStyle(Color.signal)
            }
            if tooLong {
                Text(
                    text.count > 280 ? "Over the 280-character limit." : "Use fewer symbols or shorten your message."
                )
                .font(.footnote.bold())
                .foregroundStyle(Color.warningInk)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField(team == nil ? "Message everyone" : "Message my team", text: draft, axis: .vertical)
                    .id(team)
                    .lineLimit(1...(typeSize.isAccessibilitySize ? 2 : 4))
                    .padding(12)
                    .framed(20)
                Button {
                    guard !disabled, game.player?.canChat == true,
                        team == nil || (game.room?.active == true && game.player?.team == team)
                    else { return }
                    game.perform(.post(text, teamOnly: team != nil))
                    if game.error == nil { draft.wrappedValue = "" }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 20, weight: .black))
                        .foregroundStyle(Color.ink)
                        .frame(width: 46, height: 46)
                        .background(Color.volt, in: Circle())
                        .overlay { Circle().strokeBorder(Color.ink, lineWidth: 2) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(team == nil ? "Send to everyone" : "Send to my team")
                .disabled(disabled)
                .opacity(disabled ? 0.45 : 1)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 10)
    }

    private var queueStatus: String {
        if game.pending == 0 { return "Offline · New messages will queue" }
        let pending = game.pending == 1 ? "1 update pending" : "\(game.pending) updates pending"
        return game.offline ? "Offline · \(pending)" : pending
    }
}
