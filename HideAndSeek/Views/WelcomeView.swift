import SwiftUI

struct WelcomeView: View {
  @ObservedObject var coordinator: AppCoordinator
  @State private var name: String = ""
  @State private var showNamePrompt = false
  @State private var showPrivacy = false
  @State private var showDiscardRecoveryConfirmation = false
  @State private var pendingAction: Action?

  private enum Action { case host, join }

  private var sanitizedName: String {
    PlayerName.sanitized(name, fallback: "")
  }

  var body: some View {
    ZStack {
      // Subtle system background — respects dark mode automatically.
      Color(.systemBackground).ignoresSafeArea()

      ScrollView {
        VStack(spacing: 36) {
          Spacer(minLength: 8)

          // Branding
          VStack(spacing: 18) {
            ZStack {
              // Concentric pulse rings, purely decorative.
              ForEach(0..<3) { i in
                Circle()
                  .stroke(Color.accentColor.opacity(0.25 - Double(i) * 0.07), lineWidth: 1.5)
                  .frame(width: 110 + CGFloat(i) * 36, height: 110 + CGFloat(i) * 36)
              }
              // Glass disc + icon.
              Circle()
                .fill(.clear)
                .frame(width: 100, height: 100)
                .glassEffect(.regular, in: .circle)
              Image(systemName: "eye.fill")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(.primary)
            }
            .accessibilityHidden(true)

            Text("Hide & Seek")
              .font(.system(size: 40, weight: .heavy, design: .rounded))
              .foregroundStyle(.primary)

            Text("Find your friends. Or stay hidden.")
              .font(.system(size: 15, weight: .medium, design: .rounded))
              .foregroundStyle(.secondary)
          }

          Spacer()

          // Name pill
          Button {
            name = coordinator.displayName
            showNamePrompt = true
          } label: {
            HStack(spacing: 8) {
              Image(systemName: "person.crop.circle")
                .font(.system(size: 16))
              Text(coordinator.displayName.isEmpty ? "Set your name" : coordinator.displayName)
                .font(.system(size: 15, weight: .medium, design: .rounded))
              Image(systemName: "pencil")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .glassEffect(.regular.interactive(), in: .capsule)
          }
          .accessibilityLabel(
            coordinator.displayName.isEmpty
              ? "Set your display name"
              : "Playing as \(coordinator.displayName)"
          )
          .accessibilityHint("Changes the name other players see")

          if let session = coordinator.recoverableSession {
            recoveryCard(session)
              .padding(.horizontal, 32)
          }

          // Action buttons — both liquid glass.
          VStack(spacing: 12) {
            actionButton(
              title: "Host a Game",
              icon: "crown.fill",
              accent: .blue
            ) {
              trigger(.host)
            }

            actionButton(
              title: "Join a Game",
              icon: "figure.run",
              accent: nil
            ) {
              trigger(.join)
            }
          }
          .padding(.horizontal, 32)

          Label(
            "Connects securely through Game Center over Wi-Fi or cellular.", systemImage: "network"
          )
          .font(.system(.caption, design: .rounded, weight: .medium))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 48)

          Button("Privacy & Safety") {
            showPrivacy = true
          }
          .font(.system(.caption, design: .rounded, weight: .semibold))
          .foregroundStyle(.secondary)

          Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .alert("What's your name?", isPresented: $showNamePrompt) {
      TextField("Name", text: $name)
        .textInputAutocapitalization(.words)
        .autocorrectionDisabled()
        .onSubmit(saveNameAndContinue)
      Button("Save") {
        saveNameAndContinue()
      }
      .disabled(sanitizedName.isEmpty)
      Button("Cancel", role: .cancel) {
        pendingAction = nil
      }
    } message: {
      Text("This is how other players will see you.")
    }
    .alert(
      "Game Update",
      isPresented: Binding(
        get: { coordinator.connectionError != nil },
        set: { if !$0 { coordinator.connectionError = nil } }
      )
    ) {
      Button("OK", role: .cancel) { coordinator.connectionError = nil }
    } message: {
      Text(coordinator.connectionError ?? "You left the game.")
    }
    .sheet(isPresented: $showPrivacy) {
      NavigationStack {
        PrivacySafetyView()
      }
    }
    .confirmationDialog(
      "Discard this recoverable game?",
      isPresented: $showDiscardRecoveryConfirmation,
      titleVisibility: .visible
    ) {
      Button("Keep Game", role: .cancel) {}
      Button("Discard Permanently", role: .destructive) {
        coordinator.discardRecoverableGame()
      }
    } message: {
      Text("You won't be able to restore its room, chat, locations, or pending final-result delivery on this device.")
    }
  }

  // MARK: - Helpers

  private func trigger(_ action: Action) {
    if coordinator.displayName.isEmpty {
      name = ""
      pendingAction = action
      showNamePrompt = true
      return
    }
    perform(action)
  }

  private func perform(_ action: Action) {
    switch action {
    case .host: coordinator.startHosting()
    case .join: coordinator.prepareToJoin()
    }
  }

  private func recoveryCard(_ session: RecoverableSession) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(recoveryTitle(for: session), systemImage: "arrow.clockwise.icloud.fill")
      .font(.system(.headline, design: .rounded))

      Text("Resume code \(session.game.shareCode) as \(session.currentPlayer.name).")
        .font(.system(.subheadline, design: .rounded))
        .foregroundStyle(.secondary)

      HStack(spacing: 10) {
        Button("Resume") {
          coordinator.resumeLastGame()
        }
        .buttonStyle(.borderedProminent)

        Button("Discard", role: .destructive) {
          showDiscardRecoveryConfirmation = true
        }
        .buttonStyle(.bordered)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 18))
    .accessibilityElement(children: .contain)
  }

  private func recoveryTitle(for session: RecoverableSession) -> String {
    switch session.game.state {
    case .lobby: return "Open lobby"
    case .playing: return "Game in progress"
    case .finished: return "Final result pending"
    }
  }

  private func saveNameAndContinue() {
    guard !sanitizedName.isEmpty else { return }
    coordinator.saveName(sanitizedName)
    if let action = pendingAction {
      pendingAction = nil
      perform(action)
    }
  }

  /// Both buttons use `.glassEffect(.regular.interactive())` so they feel
  /// native to iOS 26. The primary one gets a blue tint via `.tint(.blue)`.
  @ViewBuilder
  private func actionButton(
    title: String,
    icon: String,
    accent: Color?,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: icon)
          .font(.system(size: 18, weight: .semibold))
        Text(title)
          .font(.system(size: 17, weight: .semibold, design: .rounded))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 16)
      .foregroundStyle(accent ?? .primary)
      .glassEffect(
        accent != nil
          ? .regular.tint(accent ?? .clear).interactive()
          : .regular.interactive(),
        in: .capsule
      )
    }
  }
}

#Preview {
  WelcomeView(coordinator: AppCoordinator())
}

#Preview("Dark") {
  WelcomeView(coordinator: AppCoordinator())
    .preferredColorScheme(.dark)
}
