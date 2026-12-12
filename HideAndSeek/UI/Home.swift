import SwiftUI

struct Home: View {
    let game: Session
    private enum Sheet: String, Identifiable {
        case profile, host, join, guide
        var id: String { rawValue }
    }

    @State private var sheet: Sheet?
    @State private var launch: Sheet?
    @State private var code = ""
    @State private var discard = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 78

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 20)
                    Text("HIDE & SEEK")
                        .font(.system(size: titleSize, weight: .black).width(.compressed).italic())
                        .tracking(-1.8)
                        .lineLimit(1)
                        .minimumScaleFactor(0.36)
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
                        Label("Try a practice round", systemImage: "gamecontroller.fill")
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .frame(minHeight: 48)
                    }
                    .foregroundStyle(Color.signal)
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
                EntryForm(name: game.name, join: selection == .join, editing: selection == .profile) { name, input in
                    game.name = name
                    code = input
                    launch = selection
                    sheet = nil
                }
            }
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
            Button {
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
        if launch == .host { game.start() }
        if launch == .join { game.start(code: code) }
    }
}

private struct EntryForm: View {
    @State var name: String
    let join: Bool
    let editing: Bool
    let submit: (String, String) -> Void
    @State private var code = ""
    @State private var scanning = false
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
                VStack(alignment: .leading, spacing: 14) {
                    Headline(editing ? "Your player name" : (join ? "Join a game" : "Host a game"))
                    Text("Friends in the room will see this name.").note()
                    TextField("Player name", text: $name)
                        .accessibilityIdentifier("entry.name")
                        .textContentType(.nickname)
                        .font(.title3.bold())
                        .focused($focus, equals: .name)
                        .onChange(of: name) { _, value in name = String(value.prefix(24)) }
                        .padding(16)
                        .framed(15)
                    if nickname.utf8.count > 96 { Text("Try a shorter name.").note() }
                    if join { codeEntry }
                    if !editing {
                        Label(
                            "Game Center connects your group over Wi-Fi or cellular. In a round, the host and teammates receive your precise location.",
                            systemImage: "location.shield.fill"
                        )
                        .note()
                        .padding(.vertical, 6)
                    }
                    Button(editing ? "Save name" : (join ? "Join room" : "Create room")) {
                        submit(nickname, RoomCode.parse(code) ?? "")
                    }
                    .buttonStyle(PlayButtonStyle())
                    .disabled(!valid)
                    .accessibilityIdentifier("entry.submit")
                }
                .padding(22)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.paper)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { focus = name.isEmpty || editing ? .name : (join ? .code : nil) }
        .sheet(isPresented: $scanning) { ScanSheet { code = $0 } }
    }

    private var codeEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Room code").font(.headline)
            HStack(spacing: 12) {
                TextField("6 digits or letters", text: $code)
                    .font(.system(.title3, design: .monospaced, weight: .black))
                    .minimumScaleFactor(0.64)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("entry.code")
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .focused($focus, equals: .code)
                    .onChange(of: code) { _, input in
                        code = String(input.filter { $0.isASCII && !$0.isWhitespace }.uppercased().prefix(6))
                    }
                    .padding(16)
                    .framed(15)
                Button {
                    focus = nil
                    scanning = true
                } label: {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.title.bold())
                        .frame(width: 58, height: 58)
                        .foregroundStyle(Color.ink)
                        .framed(15, fill: .volt)
                }
                .accessibilityLabel("Scan an invite")
            }
            if code.count == 6 && RoomCode.parse(code) == nil {
                Text("Check the code. Rooms don’t use 0, 1, I or O.").note()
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
                    Headline("Privacy & safety")
                    item(
                        "Protect the code",
                        "Only share with people you trust. Anyone with the code can try to join the lobby. Check the roster before playing. Another player can become host if the original host disconnects."
                    )
                    item(
                        "Location",
                        "The saved play zone is visible to everyone. During play, the host’s phone processes active players’ precise locations. Teammates see one another on the map. Opponents see approximate ranges. A found player stops sharing. Background sharing is optional. Leave the room to stop."
                    )
                    item(
                        "Chat and reports",
                        "Chat passes through the host’s phone. Team posts appear only for that team. Block hides a player’s messages on your phone. Reports go to the room host, who can remove players. Leave if you feel uncomfortable."
                    )
                    item(
                        "On this phone",
                        "Your name and sound preference stay on this device. A recovery copy includes the room, play zone and recent chat, without live GPS fixes. Leave or forget the room to erase the copy. A device key in Keychain lets you reconnect."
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
