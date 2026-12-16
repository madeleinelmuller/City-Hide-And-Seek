import SwiftUI

struct Home: View {
    let game: Session
    private enum Sheet: String, Identifiable {
        case profile, host, join, guide
        var id: String { rawValue }
    }

    @State private var sheet: Sheet?
    private enum Launch {
        case host(Zone?)
        case join(String)
    }
    @State private var launch: Launch?
    @State private var code = ""
    @State private var discard = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 78

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 20)
                    Text(typeSize.isAccessibilitySize ? "HIDE &\nSEEK" : "HIDE & SEEK")
                        .font(.system(size: min(108, titleSize), weight: .black, design: .rounded))
                        .multilineTextAlignment(.center)
                        .accessibilityLabel("Hide and Seek")
                        .tracking(-1.8)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .minimumScaleFactor(0.32)
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 10)
                    artwork
                    Spacer(minLength: 25)
                    if let save = game.saved { recovery(save) } else { actions }
                    Spacer(minLength: 8)
                    Button {
                        game.rehearse()
                    } label: {
                        Label("Play solo practice", systemImage: "gamecontroller.fill")
                            .font(.system(.headline, design: .rounded, weight: .bold))
                            .padding(.horizontal, 17).frame(minHeight: 48)
                            .background(Color.mintSky, in: Capsule())
                            .overlay { Capsule().strokeBorder(Color.typeInk, lineWidth: 2) }
                    }
                    .foregroundStyle(Color.ink)
                    .accessibilityIdentifier("home.practice")
                }
                .padding(.horizontal, 21)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .frame(maxWidth: 530)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .sheet(item: $sheet, onDismiss: begin) { selection in
            if selection == .guide {
                Guide()
            } else {
                EntryForm(
                    name: game.name, code: $code, game: game, join: selection == .join, editing: selection == .profile
                ) {
                    name, input, zone in
                    game.name = name
                    if selection == .host { launch = .host(zone) }
                    if selection == .join { launch = .join(input) }
                    sheet = nil
                }
            }
        }
        .onOpenURL { url in
            guard case nil = launch else { return }
            guard let invite = Invitation(url.absoluteString) else {
                game.error = "Check the invite with your host. You can also enter their six-character code."
                return
            }
            if let saved = game.saved {
                game.error =
                    saved.room.code == invite.code
                    ? "Use Resume to return to this room."
                    : "You already have a saved room. Resume or forget it before opening another invite."
                return
            }
            code = invite.code
            sheet = .join
        }
        .confirmationDialog("Forget the saved room on this phone?", isPresented: $discard, titleVisibility: .visible)
        {
            Button("Forget room", role: .destructive) { game.discard() }
        } message: {
            Text("This clears your recovery copy, including chat. Other players’ copies won’t change.")
        }
    }

    private var header: some View {
        HStack {
            Button {
                sheet = .profile
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "person.crop.circle.fill").font(.title2)
                    Text(game.name.isEmpty ? "Set your name" : game.name)
                        .lineLimit(1).font(.headline)
                    Image(systemName: "pencil").font(.caption.bold())
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Color.panel, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.typeInk, lineWidth: 2) }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit your player name")
            .accessibilityIdentifier("home.profile")
            Spacer()
            RoundTool(label: "How to play and privacy", icon: "questionmark") { sheet = .guide }
        }
    }

    private var artwork: some View {
        Image("Chase")
            .resizable()
            .scaledToFit()
            .framed(28)
            .background { RoundedRectangle(cornerRadius: 28).fill(Color.typeInk).offset(y: 5) }
            .overlay(alignment: .bottomLeading) {
                Stamp(title: "2–8 players", color: .white)
                    .rotationEffect(.degrees(-5))
                    .padding(15)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Outdoor hide and seek for two to eight players")
    }

    private var actions: some View {
        VStack(spacing: 15) {
            Button {
                sheet = .host
            } label: {
                HStack {
                    Image(systemName: "plus.circle.fill")
                    Text("Host a game")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                }
            }.buttonStyle(PlayButtonStyle())
                .accessibilityIdentifier("home.host")
            Button {
                code = ""
                sheet = .join
            } label: {
                HStack {
                    Image(systemName: "qrcode.viewfinder")
                    Text("Join a game")
                    Spacer()
                    Image(systemName: "arrow.right")
                }
            }.buttonStyle(PlayButtonStyle(kind: .navy))
                .accessibilityIdentifier("home.join")
        }
    }

    private func recovery(_ save: SavePoint) -> some View {
        VStack(spacing: 8) {
            Button {
                game.start(restoring: true)
            } label: {
                Label("Resume \(save.room.code)", systemImage: "arrow.counterclockwise")
            }.buttonStyle(PlayButtonStyle())
            Button("Forget saved room", role: .destructive) { discard = true }
                .font(.subheadline.bold()).frame(minHeight: 44)
        }
    }

    private func begin() {
        defer { launch = nil }
        switch launch {
        case .host(let plan): game.start(plannedZone: plan)
        case .join(let reviewed): game.start(code: reviewed)
        case nil: break
        }
    }
}

private struct EntryForm: View {
    @State var name: String
    @Binding var code: String
    let game: Session
    let join: Bool
    let editing: Bool
    let submit: (String, String, Zone?) -> Void
    @State private var plannedZone: Zone?
    @State private var planning = false
    @State private var scanning = false
    @State private var invalidPaste = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    private enum Field { case name, code }

    private var nickname: String { Player.clean(name) }
    private var valid: Bool {
        !nickname.isEmpty && nickname.utf8.count <= 96 && (!join || RoomCode.parse(code) != nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Headline(editing ? "Your player name" : (join ? "Join a game" : "Host a game"))
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Player name").font(.headline)
                            Spacer()
                            Text("\(name.count)/24").note().monospacedDigit()
                        }
                        TextField("Your name", text: $name)
                            .accessibilityIdentifier("entry.name")
                            .textContentType(.nickname)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .font(.title3.bold())
                            .focused($focus, equals: .name)
                            .onChange(of: name) { _, value in name = String(value.prefix(24)) }
                            .submitLabel(join ? .next : .done)
                            .onSubmit { focus = join ? .code : nil }
                            .padding(16).framed(15)
                        Text(
                            nickname.utf8.count > 96
                                ? "Try a shorter name." : "Friends in this room will see your name."
                        ).note()
                    }
                    if join { codeEntry } else if !editing { plan }
                    if !editing {
                        VStack(alignment: .leading, spacing: 9) {
                            Label(
                                join
                                    ? "Check the code with the host before joining."
                                    : "Share a private code with up to seven friends.",
                                systemImage: "person.2.fill")
                            Label(
                                "Game Center connects your group. When playing, the host and your team receive your precise location.",
                                systemImage: "location.fill")
                        }.note()
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
            }
            .safeAreaInset(edge: .bottom) {
                Button(editing ? "Save name" : (join ? "Join room" : "Create room")) {
                    submit(nickname, RoomCode.parse(code) ?? "", plannedZone)
                }
                .buttonStyle(PlayButtonStyle())
                .disabled(!valid)
                .accessibilityIdentifier("entry.submit")
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(Color.paper)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.paper)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("entry.cancel")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            if editing || (join && name.isEmpty) { focus = .name } else if join && code.isEmpty { focus = .code }
        }
        .sheet(isPresented: $scanning) { ScanSheet { code = $0 } }
        .sheet(isPresented: $planning, onDismiss: game.editorClosed) {
            ZoneEditor(gps: game.gps, existing: plannedZone, releaseLocation: game.editorClosed, planning: true) {
                plannedZone = $0
            }
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                focus = nil
                planning = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: plannedZone == nil ? "map.fill" : "checkmark.circle.fill")
                        .font(.title2.bold()).foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44)
                        .background(Color.mintSky, in: Circle())
                        .overlay { Circle().strokeBorder(Color.ink, lineWidth: 2) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(plannedZone == nil ? "Plan a play zone" : "Edit play zone").font(.headline)
                        if let zone = plannedZone {
                            Text(
                                zone.isCircle
                                    ? "Circle · \(Int(zone.radius.rounded())) m radius"
                                    : "Drawn boundary · \(zone.points.count) corners"
                            ).note()
                        } else {
                            Text("Optional · You can do this in the lobby").note()
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.subheadline.bold())
                }
                .multilineTextAlignment(.leading)
                .padding(14).framed(18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("entry.zone")
            if plannedZone != nil {
                Text("Players will see the boundary when you create the room. Cancel to discard this plan.").note()
                Button("Remove zone", role: .destructive) { plannedZone = nil }
                    .font(.subheadline.bold()).frame(minHeight: 44)
                    .accessibilityIdentifier("entry.removeZone")
            }
        }
    }

    private var codeEntry: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Room code").font(.headline)
                Spacer()
                Button {
                    focus = nil
                    scanning = true
                } label: {
                    Label("Scan", systemImage: "qrcode.viewfinder")
                        .font(.headline).frame(minHeight: 44)
                }
                .accessibilityLabel("Scan an invite")
            }
            HStack {
                TextField("ABC234", text: $code)
                    .font(.system(.title, design: .monospaced, weight: .black))
                    .tracking(4)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Six-character room code")
                    .accessibilityIdentifier("entry.code")
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .focused($focus, equals: .code)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .onChange(of: code) { _, input in
                        if input.isEmpty { return }
                        invalidPaste = false
                        if let parsed = Invitation.pastedCode(input) {
                            code = parsed
                        } else if input.utf8.count <= 32 {
                            if input.allSatisfy(\.isASCII) { code = input.uppercased() }
                        } else {
                            code = ""
                            invalidPaste = true
                        }
                    }
                if !code.isEmpty {
                    Button {
                        code = ""
                        focus = .code
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                    }.accessibilityLabel("Clear room code")
                }
            }.padding(.horizontal, 16).frame(minHeight: 62).framed(15)
            if RoomCode.parse(code) != nil {
                Label("Six characters entered", systemImage: "checkmark.circle.fill")
                    .font(.footnote.bold()).foregroundStyle(Color.signal)
            } else if invalidPaste {
                Text("That invite didn’t match. Try entering the room code.").font(.footnote.bold()).foregroundStyle(
                    Color.warningInk)
            } else if code.count >= 6 || code.contains(where: { !RoomCode.alphabet.contains($0) }) {
                Text("Check the six characters. Codes don’t use 0, 1, I or O.").font(.footnote.bold())
                    .foregroundStyle(Color.warningInk)
            } else {
                Text("Type a code or paste your invitation.").note()
            }
        }
    }
}

struct Guide: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Headline("How to play")
                    item(
                        "1. Meet up",
                        "Find a safe public area together. Agree on a meeting point and avoid traffic, private property and unsafe hiding spots. This game can’t keep track of someone in an emergency."
                    )
                    item(
                        "2. Pick your teams",
                        "One friend hosts and shares a code. The host sets a zone and assigns roles. Get inside the zone, then ready up. The host starts the round."
                    )
                    item(
                        "3. Hide, then seek",
                        "Seekers wait while hiders get a head start. After that, everyone gets periodic distance clues. Seekers tap a hider’s name only after finding them in person. No physical contact is needed."
                    )
                    item(
                        "4. Beat the clock",
                        "Seekers win by finding every hider. If anyone stays hidden when time runs out, the hiders win. The host can swap teams for another round."
                    )
                    item(
                        "Practice on your phone",
                        "No GPS is needed. Try the demo catches or tap the map to move. Steer closer to a hider until the clue reads 20 m or less. As a hider, keep moving away from the seeker."
                    )
                    item(
                        "Series scores",
                        "A completed round gives every remaining player on the winning team a win. Finds and escapes count individually. Stopped rounds don’t count. Scores stay in this room."
                    )
                    Headline("Privacy & safety")
                    item(
                        "Protect the code",
                        "Only share with people you trust. Anyone with the code can try to join the lobby. Check the roster before playing. Another player can become host if the original host disconnects."
                    )
                    item(
                        "Location",
                        "The saved play zone is visible to everyone. During play, the host’s phone processes active players’ precise locations. Teammates see one another on the map. Opponents see approximate ranges. A found player stops sharing. Pause sharing in Game controls. Background sharing is optional. Map searches use Apple Maps."
                    )
                    item(
                        "Chat and reports",
                        "Chat passes through the host’s phone. Team posts appear only for that team. Block hides a player’s messages on your phone. Reports go to the room host, who can remove players. Leave if you feel uncomfortable."
                    )
                    item(
                        "On this phone",
                        "Your name and play preferences stay on this device. A recovery copy includes the room, play zone and recent chat, without live GPS fixes. Leave or forget the room to erase the copy. A device key in Keychain lets you reconnect."
                    )
                }
                .padding(22)
            }
            .background(Color.paper)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func item(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).foregroundStyle(Color.signal)
            Text(body).fixedSize(horizontal: false, vertical: true)
        }
    }
}
