import Foundation

/// The minimum state needed to recover a room after iOS terminates the app or
/// the player relaunches following a connectivity failure. The file stays in
/// the app's protected container and is removed on an intentional leave/end.
struct RecoverableSession: Codable {
    let game: Game
    let currentPlayer: Player
    let messages: [Message]
    let savedAt: Date

    var isStillUseful: Bool {
        let now = Date()
        guard savedAt <= now.addingTimeInterval(5 * 60) else { return false }
        switch game.state {
        case .finished:
            guard game.needsTerminalRecovery(for: currentPlayer.id) else { return false }
            let finishedAt = game.endsAt ?? savedAt
            return finishedAt.addingTimeInterval(30 * 60) > now
        case .lobby:
            return now.timeIntervalSince(savedAt) < 6 * 60 * 60
        case .playing:
            if let endsAt = game.endsAt {
                return endsAt.addingTimeInterval(10 * 60) > now
            }
            guard let startedAt = game.startedAt else {
                return now.timeIntervalSince(savedAt) < 2 * 60 * 60
            }
            // Keep a short grace period so a player can recover immediately
            // after the nominal deadline and receive the authoritative result.
            return startedAt.addingTimeInterval(game.timeLimit + 10 * 60) > now
        }
    }
}

enum SessionRecoveryStore {
    private static let maximumMessages = 200
    private static let fileName = "active-game.json"

    static func load() -> RecoverableSession? {
        guard let data = try? Data(contentsOf: fileURL),
              let session = try? JSONDecoder().decode(RecoverableSession.self, from: data),
              session.isStillUseful else {
            clear()
            return nil
        }
        return session
    }

    static func save(game: Game, currentPlayer: Player, messages: [Message]) {
        if game.state == .finished,
           !game.needsTerminalRecovery(for: currentPlayer.id) {
            clear()
            return
        }

        let session = RecoverableSession(
            game: game,
            currentPlayer: currentPlayer,
            messages: Array(messages.suffix(maximumMessages)),
            savedAt: Date()
        )

        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            var protectedDirectory = directoryURL
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try protectedDirectory.setResourceValues(resourceValues)
            let data = try JSONEncoder().encode(session)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // Recovery is defensive; gameplay must never fail because a device
            // is temporarily unable to write its protected app container.
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    private static var directoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SessionRecovery", isDirectory: true)
    }

    private static var fileURL: URL {
        directoryURL.appendingPathComponent(fileName, isDirectory: false)
    }
}
