import Foundation

enum Archive {
    private static let folder = URL.applicationSupportDirectory.appending(path: "SessionRecovery")
    private static let url = folder.appending(path: "room-v2.plist")

    static func load() -> SavePoint? {
        // Retire the old GPS-bearing cache once it can no longer be resumed by v1.
        let legacy = folder.appending(path: "active-game.json")
        if let bytes = try? Data(contentsOf: legacy),
            let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
            let timestamp = json["savedAt"] as? Double,
            Date().timeIntervalSinceReferenceDate - timestamp > 6 * 3600
        {
            try? FileManager.default.removeItem(at: legacy)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let save = try? PropertyListDecoder().decode(SavePoint.self, from: data), save.usable(at: Date()) else {
            clear()
            return nil
        }
        return save
    }

    static func write(_ save: SavePoint) throws {
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let data = try PropertyListEncoder().encode(save)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func clear() { try? FileManager.default.removeItem(at: url) }
}
