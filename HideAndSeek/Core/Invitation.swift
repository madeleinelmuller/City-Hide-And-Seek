import Foundation

/// An invitation is a room locator. Never start matchmaking as a side effect
/// of parsing a link, a QR code or pasted text.
struct Invitation: Equatable, Sendable {
    let code: String

    init?(_ input: String) {
        guard input.utf8.count <= 256 else { return nil }
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let code = RoomCode.parse(raw) {
            self.code = code
            return
        }
        let prefix = "cityhideandseek://join/"
        guard raw.prefix(prefix.count).lowercased() == prefix,
            let code = RoomCode.parse(String(raw.dropFirst(prefix.count))),
            raw.utf8.count == prefix.utf8.count + 6
        else { return nil }
        self.code = code
    }

    var link: String { "cityhideandseek://join/\(code)" }
    var message: String { "Join my Hide & Seek game with code \(code)\n\(link)" }

    /// Accept the app's own share message as well as a bare link or room code.
    static func pastedCode(_ input: String) -> String? {
        if let invitation = Invitation(input) { return invitation.code }
        guard input.utf8.count <= 256 else { return nil }
        let lines = input.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline)
        guard lines.count == 2, let invite = Invitation(String(lines[1])),
            lines[1] == invite.link, lines[0] == "Join my Hide & Seek game with code \(invite.code)"
        else { return nil }
        return invite.code
    }
}
