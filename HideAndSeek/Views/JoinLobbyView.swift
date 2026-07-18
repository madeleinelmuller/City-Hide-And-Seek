import SwiftUI

/// The joining player's lobby. Game codes are resolved through Game Center,
/// so players can join over Wi-Fi or cellular from any distance.
struct JoinLobbyView: View {
  @ObservedObject var coordinator: AppCoordinator
  @ObservedObject var gameVM: GameViewModel

  @State private var manualCode = ""
  @State private var showScanner = false
  @State private var joinError: String?

  var body: some View {
    NavigationStack {
      Group {
        if coordinator.phase == .joiningLobby {
          connectingView
        } else {
          joinForm
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(.systemGroupedBackground))
      .navigationTitle("Join a Game")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { coordinator.leave() }
        }
      }
    }
  }

  private var joinForm: some View {
    List {
      Section {
        HStack(spacing: 12) {
          TextField("6-character code", text: $manualCode)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .textContentType(.oneTimeCode)
            .keyboardType(.asciiCapable)
            .submitLabel(.go)
            .font(.system(.body, design: .monospaced))
            .onSubmit(joinByCode)
            .onChange(of: manualCode) { _, newValue in
              let normalized = normalize(newValue)
              if manualCode != normalized {
                manualCode = normalized
              }
            }

          Button(action: joinByCode) {
            Image(systemName: "arrow.right.circle.fill")
              .font(.system(size: 28))
              .foregroundStyle(manualCode.count == 6 ? .blue : .secondary)
          }
          .disabled(manualCode.count != 6)
          .accessibilityLabel("Join game with this code")

          Button {
            showScanner = true
          } label: {
            Image(systemName: "qrcode.viewfinder")
              .font(.system(size: 24))
              .foregroundStyle(.blue)
          }
          .accessibilityLabel("Scan game QR code")
        }
      } header: {
        Text("Game Code")
      } footer: {
        Text(
          "Enter the code from the host. It works over Wi-Fi or cellular, even when players are far apart."
        )
      }

      Section {
        Label {
          VStack(alignment: .leading, spacing: 4) {
            Text("Connected with Game Center")
              .font(.headline)
            Text(
              "Game Center securely matches the code to the host and helps restore interrupted connections."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
          }
        } icon: {
          Image(systemName: "gamecontroller.fill")
            .foregroundStyle(.blue)
        }
        .padding(.vertical, 6)
      }
    }
    .sheet(isPresented: $showScanner) {
      QRCodeScannerView { code in
        manualCode = normalize(code)
        joinByCode()
      }
    }
    .alert(
      "Invalid Game Code",
      isPresented: Binding(
        get: { joinError != nil },
        set: { if !$0 { joinError = nil } }
      )
    ) {
      Button("OK", role: .cancel) { joinError = nil }
    } message: {
      Text(joinError ?? "Ask the host for the current six-character code.")
    }
  }

  private var connectingView: some View {
    VStack(spacing: 20) {
      ConnectionStatusBanner(
        state: gameVM.connectionState,
        status: gameVM.connectionStatus,
        queuedCount: gameVM.queuedReliableMessageCount,
        onRetry: gameVM.retryConnection
      )
      .padding(.horizontal, 16)
      .padding(.top, 12)

      if gameVM.game.players.count <= 1 {
        Spacer()
        ProgressView()
          .controlSize(.large)
        Text("Connecting through Game Center…")
          .font(.system(.headline, design: .rounded))
        Text("Finding the host and establishing a secure game session.")
          .font(.system(.subheadline, design: .rounded))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 40)
        Spacer()
      } else {
        VStack(spacing: 10) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 44))
            .foregroundStyle(.green)
          Text("Connected")
            .font(.system(.title2, design: .rounded, weight: .bold))
          Text("Waiting for the host to start the game.")
            .font(.system(.subheadline, design: .rounded))
            .foregroundStyle(.secondary)
        }
        .padding(.top, 24)

        ScrollView {
          rosterCard
            .padding(.horizontal, 16)
        }
      }

      cancelButton
        .padding(.bottom, 20)
    }
  }

  private var rosterCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Players", systemImage: "person.2.fill")
        .font(.system(.subheadline, design: .rounded, weight: .semibold))

      ForEach(gameVM.game.players) { player in
        HStack(spacing: 12) {
          PlayerBubbleView(player: player, size: 28, showName: false)
            .frame(width: 38, height: 38)
            .accessibilityHidden(true)
          HStack(spacing: 6) {
            Text(player.name)
              .font(.system(.subheadline, design: .rounded, weight: .medium))
            if player.isHost {
              Image(systemName: "crown.fill")
                .font(.caption2)
                .foregroundStyle(.yellow)
                .accessibilityLabel("Host")
            }
          }
          Spacer()
          Text(player.role.rawValue.capitalized)
            .font(.system(.caption, design: .rounded))
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 20)
        .fill(Color(.secondarySystemGroupedBackground))
    )
  }

  private var cancelButton: some View {
    Button(role: .destructive) {
      coordinator.leave()
    } label: {
      Text("Cancel Joining")
        .padding(.horizontal, 30)
        .padding(.vertical, 10)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
    .foregroundStyle(.red)
  }

  private func normalize(_ value: String) -> String {
    let asciiScalars = value.unicodeScalars.filter { scalar in
      let value = scalar.value
      return (value >= 48 && value <= 57) ||
        (value >= 65 && value <= 90) ||
        (value >= 97 && value <= 122)
    }
    let ascii = String(String.UnicodeScalarView(asciiScalars))
    return String(ascii.uppercased().prefix(6))
  }

  private func joinByCode() {
    let code = normalize(manualCode)
    guard code.count == 6 else {
      joinError = "Game codes contain six letters or numbers."
      return
    }
    manualCode = code
    coordinator.joinGame(code: code)
  }
}
