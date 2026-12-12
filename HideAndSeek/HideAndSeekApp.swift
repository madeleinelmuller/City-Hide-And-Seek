import SwiftUI
import UIKit

@main
struct HideAndSeekApp: App {
    @State private var game = Session()
    @Environment(\.scenePhase) private var scenePhase

    private var preventLock: Bool {
        scenePhase == .active && game.keepAwake && game.room?.active == true
            && game.player?.foundAt == nil && (game.room?.endsAt ?? .distantPast) > game.now
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color.paper.ignoresSafeArea()
                if let room = game.room, let player = game.player {
                    MatchView(game: game, room: room, player: player)
                } else if game.connecting {
                    Connecting(game: game)
                } else {
                    Home(game: game)
                }
            }
            .fontDesign(.rounded)
            .foregroundStyle(Color.typeInk)
            .tint(Color.signal)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { game.resume() }
            }
            .onChange(of: preventLock, initial: true) { _, enabled in
                UIApplication.shared.isIdleTimerDisabled = enabled
            }
            .alert(
                "Hide & Seek",
                isPresented: Binding(
                    get: { game.error != nil }, set: { if !$0 { game.error = nil } }
                )
            ) {
                Button("OK") { game.error = nil }
            } message: {
                Text(game.error ?? "")
            }
            .task(id: game.connecting || game.room != nil) {
                guard game.connecting || game.room != nil else { return }
                while !Task.isCancelled {
                    game.tick()
                    do { try await Task.sleep(for: .seconds(1)) } catch { break }
                }
            }
        }
    }
}

private struct Connecting: View {
    let game: Session
    @State private var hint = false

    var body: some View {
        VStack(spacing: 22) {
            ProgressView().controlSize(.large)
            Headline(game.connection)
            if hint {
                Text(
                    "Check that the host is still in the room, the code matches and everyone has the same app version."
                )
                .note()
            }
            Button("Cancel") { game.leave() }
                .buttonStyle(PlayButtonStyle(kind: .white))
        }
        .padding(24)
        .multilineTextAlignment(.center)
        .task {
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            hint = true
        }
    }
}
