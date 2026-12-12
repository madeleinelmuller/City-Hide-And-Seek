import SwiftUI

@MainActor
struct RoomChat: View {
    let game: Session

    private struct Draft {
        var text = ""
        var isQuickReply = false
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var teamOnly = false
    @State private var roomDraft = Draft()
    @State private var teamDraft = Draft()
    @State private var selected: Post?
    @State private var unreadElsewhere = false
    @FocusState private var typing: Bool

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
                        .accessibilityIdentifier("chat.close")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                        .accessibilityLabel("Hide keyboard")
                }
                if let room = game.room, game.player?.canChat == true, !game.blocked.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("Blocked players", systemImage: "person.crop.circle.badge.minus") {
                            ForEach(game.blocked.sorted(), id: \.self) { id in
                                let name = room.player(id)?.name ?? room.posts.last(where: { $0.sender == id })?.name
                                Button("Unblock \(name ?? "former player")") {
                                    if game.player?.canChat == true, game.blocked.contains(id) { game.block(id) }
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
        .onChange(of: game.player?.canChat) {
            typing = false
            selected = nil
            teamOnly = false
            roomDraft = Draft()
            teamDraft = Draft()
            unreadElsewhere = false
        }
    }

    private func conversation(_ room: Room, _ player: Player) -> some View {
        let team: Team? = room.active && teamOnly ? player.team : nil
        let posts = room.posts.filter { $0.team == team && !game.blocked.contains($0.sender) }
        return VStack(spacing: 0) {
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
                .onChange(of: typing) {
                    if typing { proxy.scrollTo("latest", anchor: .bottom) }
                }
            }
            Divider()
            if room.active {
                HStack(spacing: 8) {
                    channelButton(nil)
                    channelButton(player.team)
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
            composer(team: team, player: player, phase: room.phase(at: game.now))
        }
        .onChange(of: room.active ? player.team : nil) {
            typing = false
            teamOnly = false
            teamDraft = Draft()
            unreadElsewhere = false
            selected = nil
        }
        .onChange(of: room.posts.last?.id) {
            guard room.active, let post = room.posts.last,
                post.sender != player.id, !game.blocked.contains(post.sender),
                post.team == nil || post.team == player.team, post.team != team
            else { return }
            unreadElsewhere = true
        }
        .onChange(of: room.host) { selected = nil }
        .onChange(of: teamOnly) {
            typing = false
            unreadElsewhere = false
            selected = nil
        }
        .confirmationDialog(
            selected?.name ?? "Message options",
            isPresented: Binding(
                get: { selected != nil }, set: { if !$0 { selected = nil } }
            ), titleVisibility: .visible, presenting: selected
        ) { post in
            Button("Block messages", role: .destructive) {
                guard game.player?.canChat == true, post.sender != game.me, !game.blocked.contains(post.sender)
                else { return }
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

    private func channelButton(_ team: Team?) -> some View {
        let isTeam = team != nil
        let active = isTeam == teamOnly
        let title = team.map { "\($0.title)s" } ?? "Everyone"
        return Button {
            teamOnly = isTeam
        } label: {
            HStack(spacing: 5) {
                if active {
                    Image(systemName: "checkmark")
                } else if unreadElsewhere {
                    Image(systemName: "bubble.left.fill").foregroundStyle(Color.warningInk)
                }
                Text(title)
            }
            .font(.subheadline.weight(.black))
            .foregroundStyle(active ? Color.ink : Color.typeInk)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .framed(16, fill: active ? .mintSky : .panel)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isTeam ? "My team, \(title)" : title)
        .accessibilityValue(!active && unreadElsewhere ? "New messages" : "")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(isTeam ? "chat.channel.team" : "chat.channel.room")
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
                    .accessibilityElement(children: .combine)
                    if !mine {
                        Button {
                            typing = false
                            selected = post
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.headline)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Message options for \(post.name)")
                        .accessibilityHint(canReport(post) ? "Block or report this player" : "Block this player")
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

    private func replies(team: Team?, player: Player, phase: Phase) -> [String] {
        switch phase {
        case .lobby:
            return ["On my way!", "I’m here!", "One minute", "Where do we meet?"]
        case .finished:
            return ["Good game!", "Rematch?", "Let’s regroup", "Thanks!"]
        case .hide, .seek:
            switch team {
            case nil:
                return ["All good?", "Need a break", "Got it!", "Let’s regroup"]
            case .seeker:
                return ["I’ll go left", "I’ll go right", "Split up?", "On my way!"]
            case .hider:
                if player.foundAt != nil { return ["I got caught!", "Good luck!", "Nice spot!"] }
                return ["I’m hidden", "Moving now", "Stay low!", "All clear"]
            }
        }
    }

    private func quickReplies(_ options: [String], draft: Binding<Draft>) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.element) { index, reply in
                    let picked = draft.wrappedValue.text == reply
                    Button {
                        guard game.player?.canChat == true,
                            draft.wrappedValue.text.isEmpty || draft.wrappedValue.isQuickReply
                        else { return }
                        draft.wrappedValue = picked ? Draft() : Draft(text: reply, isQuickReply: true)
                    } label: {
                        Text(reply)
                            .font(.subheadline.bold())
                            .foregroundStyle(picked ? Color.ink : Color.typeInk)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(picked ? Color.mintSky : Color.mintSky.opacity(0.18), in: Capsule())
                            .overlay { Capsule().strokeBorder(Color.signal, lineWidth: 1.5) }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked ? .isSelected : [])
                    .accessibilityHint(picked ? "Clear this reply" : "Fills the message field. Tap Send to share.")
                    .accessibilityIdentifier("chat.reply.\(index)")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func composer(team: Team?, player: Player, phase: Phase) -> some View {
        let draft = team == nil ? $roomDraft : $teamDraft
        let text = draft.wrappedValue.text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tooLong = text.count > 280 || text.utf8.count > 560
        let disabled = tooLong || Player.clean(text, limit: 280).isEmpty || game.error != nil
        return VStack(spacing: 8) {
            if let error = game.error {
                HStack {
                    Text(error).font(.footnote.bold()).foregroundStyle(Color.warningInk)
                    Button("Dismiss") { game.error = nil }.frame(minHeight: 44)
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
            } else if text.count >= 240 {
                Text("\(280 - text.count) characters left")
                    .font(.footnote.bold().monospacedDigit())
            }
            if !typing, draft.wrappedValue.text.isEmpty || draft.wrappedValue.isQuickReply, game.error == nil {
                quickReplies(replies(team: team, player: player, phase: phase), draft: draft)
                    .id(team)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField(team == nil ? "Message everyone" : "Message my team", text: draft.text, axis: .vertical)
                    .id(team)
                    .focused($typing)
                    .onChange(of: typing) {
                        if typing { draft.isQuickReply.wrappedValue = false }
                    }
                    .lineLimit(1...(typeSize.isAccessibilitySize ? 2 : 4))
                    .padding(12)
                    .frame(minHeight: 48)
                    .framed(20)
                    .accessibilityIdentifier("chat.input")
                Button {
                    guard !disabled, game.error == nil, game.player?.canChat == true, teamOnly == (team != nil),
                        team == nil || (game.room?.active == true && game.player?.team == team)
                    else { return }
                    game.perform(.post(text, teamOnly: team != nil))
                    if game.error == nil {
                        draft.wrappedValue = Draft()
                        typing = false
                    }
                } label: {
                    HStack(spacing: 5) {
                        if !typeSize.isAccessibilitySize { Text("Send") }
                        Image(systemName: "arrow.up")
                    }
                    .font(.headline.weight(.black))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 14)
                    .frame(minWidth: 48, minHeight: 48)
                    .background(Color.volt, in: Capsule())
                    .overlay { Capsule().strokeBorder(Color.ink, lineWidth: 2) }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(team == nil ? "Send to everyone" : "Send to my team")
                .accessibilityIdentifier("chat.send")
                .disabled(disabled)
                .opacity(disabled ? 0.55 : 1)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var queueStatus: String {
        if game.pending == 0 { return "Offline · New messages will queue" }
        let pending = game.pending == 1 ? "1 update pending" : "\(game.pending) updates pending"
        return game.offline ? "Offline · \(pending)" : pending
    }
}
